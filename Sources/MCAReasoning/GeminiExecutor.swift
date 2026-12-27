import Foundation
import MCACore
import OSLog

/// Google Gemini, over the REST API directly.
///
/// Not via the Firebase AI Logic SDK, which is the current official Swift
/// route: that SDK is built for mobile clients, pulls in the whole Firebase
/// stack, and since July 2026 enforces App Check attestation — all of which is
/// wrong for a local desktop daemon. The wire protocol is plain REST + SSE, so
/// talking to it directly is both smaller and a better fit for the
/// `LanguageModelExecuting` shape.
public struct GeminiExecutor: LanguageModelExecuting {
    public let identifier: String
    public let capabilities: ModelCapabilities

    private let model: String
    private let apiKey: String
    private let baseURL: URL

    public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

    /// Named by what cannot think rather than by what can: the current names carry no
    /// version (`gemini-helium`), and a model missing from a list of those that can
    /// loses its level and runs at the API's default, which is "high".
    public static func supportsReasoning(model: String) -> Bool {
        let lower = model.lowercased()
        return lower.contains("thinking")
            || (lower.hasPrefix("gemini-") && !lower.hasPrefix("gemini-1.") && !lower.hasPrefix("gemini-2.0"))
    }

    public init(
        model: String,
        apiKey: String,
        baseURL: URL = GeminiExecutor.defaultBaseURL,
        capabilities: ModelCapabilities? = nil
    ) {
        self.model = model
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.identifier = "gemini/\(model)"
        if let capabilities {
            self.capabilities = capabilities
        } else {
            var caps: ModelCapabilities = [.toolCalling, .guidedGeneration, .vision, .streaming]
            if Self.supportsReasoning(model: model) {
                caps.insert(.reasoning)
            }
            self.capabilities = caps
        }
    }

    public func respond(
        to request: GenerationRequest,
        streamingInto channel: GenerationChannel
    ) async throws {
        guard !apiKey.isEmpty else {
            throw LanguageModelError.missingCredentials(provider: "gemini")
        }

        let urlRequest = try Self.streamingRequest(
            model: model, apiKey: apiKey, baseURL: baseURL, body: buildBody(request))

        channel.send(.metadata([
            "provider": "gemini",
            "modelID": model,
            "requestID": request.id.uuidString,
        ]))

        var finish: FinishReason = .stop
        var usage = TokenUsage()
        var sawToolCall = false

        for try await payload in try await HTTPStreaming.sseLines(for: urlRequest) {
            guard let json = parseJSONObject(payload) else { continue }

            for event in try Self.events(in: json) {
                switch event {
                case .usage(let latest): usage = latest
                case .finished(let reason): finish = reason
                case .toolCall:
                    sawToolCall = true
                    channel.send(event)
                default: channel.send(event)
                }
            }
        }

        channel.send(.usage(usage))
        channel.send(.finished(sawToolCall ? .toolCalls : finish))
    }

    static func streamingRequest(
        model: String, apiKey: String, baseURL: URL = defaultBaseURL, body: [String: Any]
    ) throws -> URLRequest {
        var request = URLRequest(
            url: baseURL.appending(path: "models/\(model):streamGenerateContent")
                .appending(queryItems: [URLQueryItem(name: "alt", value: "sse")]))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// What one chunk of a streamed answer says. `usage` counts the answer so far.
    static func events(in chunk: [String: Any]) throws -> [GenerationEvent] {
        // Once the stream has begun, the status can only come inside it.
        if let error = chunk.object("error") {
            let body = (try? JSONSerialization.data(withJSONObject: chunk)) ?? Data()
            throw LanguageModelError.http(status: error.int("code") ?? 500, body: String(decoding: body, as: UTF8.self))
        }
        var events: [GenerationEvent] = []
        if let metadata = chunk.object("usageMetadata") {
            events.append(.usage(TokenUsage(
                inputTokens: metadata.int("promptTokenCount") ?? 0,
                cachedInputTokens: metadata.int("cachedContentTokenCount") ?? 0,
                outputTokens: metadata.int("candidatesTokenCount") ?? 0,
                reasoningTokens: metadata.int("thoughtsTokenCount") ?? 0)))
        }
        // A refused question has no candidates at all.
        if chunk.object("promptFeedback")?.string("blockReason") != nil {
            events.append(.finished(.contentFilter))
        }
        guard let candidate = chunk.array("candidates")?.first else { return events }

        if let reason = candidate.string("finishReason") {
            let finish: FinishReason = switch reason {
            case "STOP": .stop
            case "MAX_TOKENS": .length
            case "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "RECITATION": .contentFilter
            // Mostly a call that is none: MALFORMED_FUNCTION_CALL, UNEXPECTED_TOOL_CALL.
            default: .error
            }
            events.append(.finished(finish))
        }

        for part in candidate.object("content")?.array("parts") ?? [] {
            // Gemini marks chain-of-thought parts with `thought: true`.
            // Routing them separately keeps reasoning out of the answer the
            // user sees and out of anything we persist as content.
            if let text = part.string("text") {
                events.append(part["thought"] as? Bool == true ? .reasoning(text) : .text(text))
            }
            if let call = part.object("functionCall"), let name = call.string("name") {
                let arguments = call["args"] ?? [String: Any]()
                let data = (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data("{}".utf8)
                // Carried, not dropped: sending this call back without its
                // signature is rejected outright by Gemini 3, so a question
                // that needs a tool fails on the round after the call.
                var state: [String: String] = [:]
                if let signature = part.string(thoughtSignatureKey), !signature.isEmpty {
                    state[thoughtSignatureKey] = signature
                }
                let id = call.string("id") ?? ""
                events.append(.toolCall(ToolCall(
                    id: id.isEmpty ? "\(name)-\(UUID().uuidString.prefix(8))" : id,
                    name: name,
                    arguments: data,
                    providerState: state)))
            }
        }
        return events
    }

    static let thoughtSignatureKey = "thoughtSignature"

    /// The value Google documents for replaying a call that Gemini did not
    /// produce — one run by the Anthropic or OpenAI fallback in an earlier
    /// round, or one whose signature was lost. Without it the whole turn is
    /// rejected with HTTP 400, which the router rightly does not retry.
    /// https://ai.google.dev/gemini-api/docs/generate-content/thought-signatures
    ///
    /// Not free: the model loses its prior reasoning for that step, so each use
    /// is logged — frequent ones mean the fallback chain is answering rounds
    /// that Gemini should have.
    static let unsignedCallSignature = "skip_thought_signature_validator"

    private static let log = Logger(subsystem: "com.buddypia.mca", category: "Gemini")

    // MARK: - Request encoding

    // Internal rather than private so the wire-format tests can assert on it
    // without a network round trip.
    func buildBody(_ request: GenerationRequest) -> [String: Any] {
        var body: [String: Any] = [:]
        var contents: [[String: Any]] = []
        var systemParts: [[String: Any]] = []

        for entry in request.transcript {
            switch entry {
            case .instructions(let text):
                systemParts.append(["text": text])

            case .prompt(let prompt):
                var parts: [[String: Any]] = []
                if !prompt.text.isEmpty { parts.append(["text": prompt.text]) }
                for image in prompt.images {
                    parts.append([
                        "inlineData": [
                            "mimeType": image.mimeType,
                            "data": image.data.base64EncodedString(),
                        ]
                    ])
                }
                contents.append(["role": "user", "parts": parts])

            case .response(let text):
                contents.append(["role": "model", "parts": [["text": text]]])

            case .toolCalls(let calls):
                let parts = calls.enumerated().map { index, call -> [String: Any] in
                    let arguments = (try? JSONSerialization.jsonObject(with: call.arguments))
                        ?? [String: Any]()
                    var part: [String: Any] = [
                        "functionCall": ["id": call.id, "name": call.name, "args": arguments]
                    ]
                    // Required by Gemini 3 whenever the call is replayed. It is
                    // a sibling of `functionCall` within the part, not a field
                    // inside it. Parallel calls carry it on the first part only,
                    // and only that part is validated. An empty string is
                    // rejected exactly like a missing one.
                    if let signature = call.providerState[Self.thoughtSignatureKey], !signature.isEmpty {
                        part[Self.thoughtSignatureKey] = signature
                    } else if index == 0 {
                        part[Self.thoughtSignatureKey] = Self.unsignedCallSignature
                        Self.log.notice(
                            "Replaying unsigned call \(call.name, privacy: .public) with the signature bypass")
                    }
                    return part
                }
                contents.append(["role": "model", "parts": parts])

            case .toolOutput(let output):
                let response: [String: Any] = [
                    "functionResponse": [
                        "id": output.callID,
                        "name": output.name,
                        "response": ["result": output.content],
                    ]
                ]
                // Parallel results go back as one turn (FC1, FC2 → FR1, FR2),
                // the shape Gemini documents for parallel calls.
                if var last = contents.last,
                   last["role"] as? String == "user",
                   var parts = last["parts"] as? [[String: Any]],
                   parts.allSatisfy({ $0["functionResponse"] != nil }) {
                    parts.append(response)
                    last["parts"] = parts
                    contents[contents.count - 1] = last
                } else {
                    contents.append(["role": "user", "parts": [response]])
                }

            case .reasoning:
                // Prior thinking is not replayed: providers regenerate it, and
                // sending it back inflates input tokens for no benefit.
                continue
            }
        }

        body["contents"] = contents
        if !systemParts.isEmpty {
            body["systemInstruction"] = ["parts": systemParts]
        }

        var generationConfig: [String: Any] = [:]
        if let temperature = request.options.temperature {
            generationConfig["temperature"] = temperature
        }
        if let maxTokens = request.options.maximumResponseTokens {
            generationConfig["maxOutputTokens"] = maxTokens
        }
        if capabilities.contains(.reasoning), let level = request.options.reasoningLevel {
            generationConfig["thinkingConfig"] = Self.thinkingConfig(level, model: model)
        }
        if let schema = request.options.responseSchema,
           let object = try? JSONSerialization.jsonObject(with: schema) {
            generationConfig["responseMimeType"] = "application/json"
            generationConfig["responseSchema"] = Self.sanitizeSchemaForGemini(object)
        }
        if !generationConfig.isEmpty {
            body["generationConfig"] = generationConfig
        }

        if !request.tools.isEmpty {
            body["tools"] = [[
                "functionDeclarations": request.tools.map { tool -> [String: Any] in
                    var declaration: [String: Any] = [
                        "name": tool.name,
                        "description": tool.description,
                    ]
                    if let parameters = try? JSONSerialization.jsonObject(with: tool.parameters) {
                        declaration["parameters"] = Self.sanitizeSchemaForGemini(parameters)
                    }
                    return declaration
                }
            ]]
        }

        return body
    }

    static func thinkingConfig(_ level: ReasoningLevel, model: String) -> [String: Any] {
        let lower = model.lowercased()
        if lower.contains("gemini-2.5") {
            // Gemini 2.5 takes a numeric `thinkingBudget`. Budget 0 disables thinking.
            let budget = switch level {
            case .minimal: 0
            case .low: 2048
            case .medium: 4096
            case .high: 8192
            }
            return ["thinkingBudget": budget]
        }
        // `minimal`, next to no thinking, is taken by these and answered with
        // HTTP 400 by the others, where `low` is the least there is.
        // https://aistudio.google.com/docs/thinking
        let takesMinimal = [
            "gemini-helium", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3-flash-preview",
        ].contains(where: lower.hasPrefix)
        return ["thinkingLevel": level == .minimal && !takesMinimal ? "low" : level.rawValue]
    }

    /// Sanitizes a JSON schema structure to conform to Gemini API's OpenAPI subset.
    /// Gemini's FunctionDeclaration parameters and responseSchema reject unsupported fields
    /// such as `additionalProperties`, `$schema`, `$ref`, `$id`, and `$defs` with HTTP 400.
    static func sanitizeSchemaForGemini(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, val) in dict {
                if key == "additionalProperties" || key == "$schema" || key == "$id" || key == "$ref" || key == "$defs" || key == "definitions" {
                    continue
                }
                result[key] = sanitizeSchemaForGemini(val)
            }
            return result
        } else if let array = value as? [Any] {
            return array.map { sanitizeSchemaForGemini($0) }
        }
        return value
    }
}
