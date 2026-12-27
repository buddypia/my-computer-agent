import Foundation
import MCACore
import OSLog

/// Gemini as the operator, one streamed request per answer.
///
/// Its own request rather than ``GeminiExecutor``'s: the screen after an input goes inside the
/// function response it is the result of, an answer that has to be a call is asked for as one,
/// and a call goes back under the id Gemini gave it.
/// https://aistudio.google.com/docs/function-calling
///
/// The conversation is sent in full each time. Google keeps the unchanged beginning of it cached
/// by itself, which is why nothing in the body before `contents` depends on the moment.
public struct GeminiOperatorModel: OperatorModel {
    typealias Lines = @Sendable (URLRequest) async throws -> AsyncThrowingStream<String, any Error>

    /// Gemini names points in thousandths of the picture, whatever its size.
    public var coordinates: OperatorCoordinateSpace { .normalized1000 }

    private static let log = Logger(subsystem: "com.buddypia.mca", category: "OperatorGemini")

    private let model: String
    private let key: @Sendable () -> String?
    /// Before a refused request is sent once more.
    private let pause: Duration
    private let lines: Lines
    private let connect: @Sendable (URLRequest) async -> Void

    public init(model: String = RoutingPolicy.currentGeminiModel, key: @escaping @Sendable () -> String?) {
        self.init(
            model: model, key: key, pause: .seconds(1), lines: HTTPStreaming.sseLines,
            connect: { _ = try? await HTTPStreaming.session.data(for: $0) })
    }

    init(
        model: String = RoutingPolicy.currentGeminiModel, key: @escaping @Sendable () -> String?, pause: Duration,
        lines: @escaping Lines, connect: @escaping @Sendable (URLRequest) async -> Void = { _ in }
    ) {
        self.model = model
        self.key = key
        self.pause = pause
        self.lines = lines
        self.connect = connect
    }

    // MARK: - OperatorModel

    /// Opens the connection while the user is still talking. That is all that can be done early,
    /// and it is worth it: a request took 2.8-4.6 s on a new connection and 0.4-2.4 s on an open one.
    public func prepare(_ request: OperatorRequest) async {
        guard let key = key(), !key.isEmpty else { return }
        var request = URLRequest(url: GeminiExecutor.defaultBaseURL.appending(path: "models/\(model)"))
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        Task { [connect, request] in await connect(request) }
    }

    public func respond(to request: OperatorRequest) -> AsyncThrowingStream<OperatorModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(Self.body(request, model: model)) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Fails when Gemini answered without looking anything up: what it says then is only its own
    /// knowledge, whatever sources it claims.
    public func search(_ query: String) async throws -> String {
        var body = Self.body(
            OperatorRequest(effort: .careful, instructions: OperatorPrompt.search, tools: [], items: [.user(query, picture: nil)]),
            model: model)
        body["tools"] = [["google_search": [String: Any]()]]
        var text = "", sources: [String] = []
        try await run(body, onChunk: { chunk in
            for source in Self.sources(in: chunk) where !sources.contains(source) { sources.append(source) }
        }) { event in
            if case .text(let delta) = event { text += delta }
        }
        guard !sources.isEmpty else { throw OperatorFailure.other("Nothing was found on the web.") }
        let missing = sources.prefix(3).filter { !text.localizedCaseInsensitiveContains($0) }
        return missing.isEmpty ? text : "\(text.trimmingCharacters(in: .whitespacesAndNewlines))\nSource: \(missing.joined(separator: ", "))"
    }

    public func close() async {}

    // MARK: - One answer

    private func run(
        _ body: [String: Any], onChunk: ([String: Any]) -> Void = { _ in }, emit: (OperatorModelEvent) -> Void
    ) async throws {
        guard let key = key(), !key.isEmpty else { throw OperatorFailure.noKey }
        let request = try GeminiExecutor.streamingRequest(model: model, apiKey: key, body: body)
        var isLastTry = false
        while true {
            var hasAnswered = false
            // Nothing said about the end means the answer was cut off before it.
            var finish: FinishReason?
            var usage: TokenUsage?
            do {
                for try await line in try await lines(request) {
                    guard let chunk = parseJSONObject(line) else { continue }
                    onChunk(chunk)
                    for event in try GeminiExecutor.events(in: chunk) {
                        switch event {
                        case .text(let delta) where !delta.isEmpty:
                            hasAnswered = true
                            emit(.text(delta))
                        case .toolCall(let call):
                            hasAnswered = true
                            emit(.toolCall(call))
                        case .usage(let latest): usage = latest
                        case .finished(let reason): finish = reason
                        case .text, .reasoning, .metadata: break
                        }
                    }
                }
                try Task.checkCancellation()
                if let usage { emit(.usage(usage)) }
                if finish == .contentFilter { throw OperatorFailure.other("Gemini declined to answer this.") }
                // An empty answer would pass for "done".
                if finish == .stop, hasAnswered { return }
                guard !isLastTry, !hasAnswered else {
                    throw OperatorFailure.other(hasAnswered ? "Gemini's answer broke off." : "Gemini gave an answer that cannot be used.")
                }
                Self.log.warning("Retrying after an unusable answer: \(finish?.rawValue ?? "no end", privacy: .public)")
            } catch let error as LanguageModelError {
                try Task.checkCancellation()
                // Once part of an answer is out, a second one would contradict it.
                guard !isLastTry, !hasAnswered, Self.isPassing(error) else { throw OperatorFailure(error) }
                Self.log.warning("Retrying after: \(error.description, privacy: .public)")
                try await Task.sleep(for: pause)
            }
            isLastTry = true
        }
    }

    /// Busy, not refused. A connection that fails has been tried again already by the time it gets here.
    private static func isPassing(_ error: LanguageModelError) -> Bool {
        guard case .http(let status, _) = error else { return false }
        return [408, 429, 500, 502, 503, 504].contains(status)
    }

    /// The sites an answer rests on, by the name Google gives them: mostly the domain. The
    /// addresses that come with them are redirects of Google's own, which tell the user nothing.
    private static func sources(in chunk: [String: Any]) -> [String] {
        let grounding = chunk.array("candidates")?.first?.object("groundingMetadata")
        return (grounding?.array("groundingChunks") ?? []).compactMap { $0.object("web")?.string("title") }.filter { !$0.isEmpty }
    }

    // MARK: - Wire format

    static func body(_ request: OperatorRequest, model: String) -> [String: Any] {
        var body: [String: Any] = [
            "systemInstruction": ["parts": [["text": request.instructions]]],
            "contents": contents(OperatorItem.keepingNewestPictures(request.items)),
        ]
        if GeminiExecutor.supportsReasoning(model: model) {
            // Google's advice for operating a screen is a low level; left out, it would be "high".
            body["generationConfig"] = [
                "thinkingConfig": GeminiExecutor.thinkingConfig(request.effort == .quick ? .minimal : .low, model: model),
            ]
        }
        if !request.tools.isEmpty {
            body["tools"] = [["functionDeclarations": request.tools.map(encode)]]
            if request.mustCallTool { body["toolConfig"] = ["functionCallingConfig": ["mode": "ANY"]] }
        }
        return body
    }

    /// `parametersJsonSchema` takes the schema as it is. `parameters` is a dialect without
    /// `additionalProperties` or a choice of types.
    private static func encode(_ tool: ToolDefinition) -> [String: Any] {
        ["name": tool.name, "description": tool.description,
         "parametersJsonSchema": (try? JSONSerialization.jsonObject(with: tool.parameters)) ?? [String: Any]()]
    }

    private static func contents(_ items: [OperatorItem]) -> [[String: Any]] {
        var contents: [[String: Any]] = []
        for item in items {
            let (role, parts) = encode(item)
            // What the model said and the call it made with it were one turn.
            if role == "model", contents.last?.string("role") == role, let said = contents.last?.array("parts") {
                contents[contents.count - 1]["parts"] = said + parts
            } else {
                contents.append(["role": role, "parts": parts])
            }
        }
        return contents
    }

    private static func encode(_ item: OperatorItem) -> (role: String, parts: [[String: Any]]) {
        switch item {
        case .user(let text, let picture):
            return ("user", [["text": text]] + (picture.map { [encode($0)] } ?? []))
        case .assistant(let text):
            return ("model", [["text": text]])
        case .toolCall(let call):
            let arguments = (try? JSONSerialization.jsonObject(with: call.arguments)) ?? [String: Any]()
            let key = GeminiExecutor.thoughtSignatureKey
            return ("model", [[
                "functionCall": ["id": call.id, "name": call.name, "args": arguments],
                key: call.providerState[key] ?? GeminiExecutor.unsignedCallSignature,
            ]])
        case .toolResult(let id, let name, let text, let picture):
            var response: [String: Any] = ["id": id, "name": name, "response": ["result": text]]
            if let picture { response["parts"] = [encode(picture)] }
            return ("user", [["functionResponse": response]])
        }
    }

    /// The finest resolution, which is what Google advises for a screen: small text and buttons.
    private static func encode(_ picture: Data) -> [String: Any] {
        ["inlineData": ["mimeType": "image/jpeg", "data": picture.base64EncodedString()],
         "mediaResolution": ["level": "MEDIA_RESOLUTION_ULTRA_HIGH"]]
    }
}
