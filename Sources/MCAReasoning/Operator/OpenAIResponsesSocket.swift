import Foundation
import MCACore
import OSLog

/// A text socket, so the protocol above it can be tested without a network.
protocol SocketTransport: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> Data
    func close()
}

/// OpenAI's Responses API over one WebSocket.
///
/// One open connection instead of a request per step is most of what makes the
/// operator quick: a step on the same model took 0.9 s this way and 4.6 s over HTTP.
///
/// Each response runs on a *lane* (`stream_id`), and lanes are independent. That is
/// what interrupting relies on: the API cannot reliably cancel or redirect a response in
/// progress, so an abandoned one is left to finish on its lane, unread, while the
/// next request starts on another.
///
/// Nothing is stored with the provider (`store: false`), and the conversation is
/// sent in full each time.
public actor OpenAIResponsesSocket: OperatorModel {
    public struct Models: Sendable, Equatable {
        public var quick: String
        public var careful: String

        public init(quick: String = "gpt-6-luna", careful: String = "gpt-6.1-terra") {
            self.quick = quick
            self.careful = careful
        }

        func name(for effort: OperatorEffort) -> String { effort == .quick ? quick : careful }
    }

    public nonisolated var coordinates: OperatorCoordinateSpace { .pixels }

    typealias Connect = @Sendable (_ key: String) -> any SocketTransport

    private static let log = Logger(subsystem: "com.buddypia.mca", category: "OperatorSocket")
    /// The API allows 32 lanes and 60 minutes per connection.
    private static let maximumLanes = 30

    private let models: Models
    private let key: @Sendable () -> String?
    private let connect: Connect
    /// Silence for this long means the answer is not coming.
    private let patience: Duration
    private let maximumAge: Duration
    private var connection: Connection?
    private var warm: Warm?
    /// Web search is only offered on a connection whose first response asked for it, so it
    /// has one of its own.
    private var searching: OpenAIResponsesSocket?

    public init(models: Models = Models(), key: @escaping @Sendable () -> String?) {
        self.init(models: models, key: key, patience: .seconds(20)) { WebSocketTransport(key: $0) }
    }

    init(
        models: Models = Models(), key: @escaping @Sendable () -> String?, patience: Duration,
        maximumAge: Duration = .seconds(50 * 60), connect: @escaping Connect
    ) {
        self.models = models
        self.key = key
        self.patience = patience
        self.maximumAge = maximumAge
        self.connect = connect
    }

    // MARK: - OperatorModel

    public func prepare(_ request: OperatorRequest) async {
        discardWarm()
        do {
            let connection = try open()
            let lane = connection.takeLane()
            let events = try await send(
                body(request, items: OperatorItem.keepingNewestPictures(request.items), previous: nil, generate: false),
                on: lane, of: connection, holding: true)
            // Another one may have been handed over while this one was being sent.
            discardWarm()
            warm = Warm(request: request, lane: lane, connection: connection, response: Task {
                for try await event in events {
                    if case .created(let id) = event { return id }
                }
                return nil
            })
        } catch {
            Self.log.info("Preparing failed: \(String(describing: error), privacy: .public)")
        }
    }

    public nonisolated func respond(to request: OperatorRequest) -> AsyncThrowingStream<OperatorModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func search(_ query: String) async throws -> String {
        let request = OperatorRequest(
            instructions: """
                Answer from the web in at most three short sentences, in the language of the question. \
                Say what is established and what is not. Plain text, no Markdown.
                """,
            tools: [], items: [.user(query, picture: nil)])
        let socket = searching ?? OpenAIResponsesSocket(
            models: models, key: key, patience: patience, maximumAge: maximumAge, connect: connect)
        searching = socket
        return try await socket.answer(request, extraTools: [["type": "web_search", "search_context_size": "low"]])
    }

    private func answer(_ request: OperatorRequest, extraTools: [[String: Any]]) async throws -> String {
        var text = ""
        try await run(request, extraTools: extraTools) { event in
            if case .text(let delta) = event { text += delta }
        }
        return text
    }

    public func close() async {
        warm = nil
        drop(connection, because: nil)
        await searching?.close()
        searching = nil
    }

    // MARK: - One response

    private func run(
        _ request: OperatorRequest, extraTools: [[String: Any]] = [], emit: (OperatorModelEvent) -> Void
    ) async throws {
        var retried = false
        while true {
            var hasAnswered = false
            do {
                for try await event in try await start(request, extraTools: extraTools, usingWarm: !retried) {
                    switch event {
                    case .created: continue
                    case .text(let delta): emit(.text(delta))
                    case .toolCall(let call): emit(.toolCall(call))
                    case .completed(let usage): emit(.usage(usage))
                    }
                    hasAnswered = true
                }
                try Task.checkCancellation()
                return
            } catch let error as ServerError {
                // Once part of an answer is out, a second one would contradict it.
                guard !retried, !hasAnswered, error.isWorthRetrying else { throw error.failure }
                Self.log.warning("Retrying after \(error.code, privacy: .public)")
                if error.isAboutConnection { drop(connection, because: error) }
                if error.code == "rate_limit_exceeded" { try await Task.sleep(for: .milliseconds(1500)) }
                retried = true
            }
        }
    }

    private func start(
        _ request: OperatorRequest, extraTools: [[String: Any]], usingWarm: Bool
    ) async throws -> AsyncThrowingStream<ServerEvent, any Error> {
        let connection = try open()
        if usingWarm, extraTools.isEmpty, let warm = takeWarm(for: request, on: connection) {
            if let id = try? await warm.response.value {
                let rest = Array(request.items.dropFirst(warm.request.items.count))
                return try await send(
                    body(request, items: rest, previous: id, generate: true), on: warm.lane, of: connection)
            }
            connection.release(warm.lane)
        }
        try Task.checkCancellation()
        let items = OperatorItem.keepingNewestPictures(request.items)
        return try await send(
            body(request, items: items, previous: nil, generate: true, extraTools: extraTools),
            on: connection.takeLane(), of: connection)
    }

    /// - Parameter holding: keep the lane for a follow-up once this response is complete.
    private func send(
        _ body: [String: Any], on lane: String, of connection: Connection, holding: Bool = false
    ) async throws -> AsyncThrowingStream<ServerEvent, any Error> {
        var body = body
        body["stream_id"] = lane
        let text = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        let events = connection.expect(on: lane)
        if !holding { connection.release(lane) }
        do {
            try await connection.transport.send(text)
        } catch {
            let failure = ServerError.disconnected(error)
            drop(connection, because: failure)
            throw failure
        }
        watch(lane, of: connection)
        return events
    }

    /// Gives up on a lane that has gone quiet.
    private func watch(_ lane: String, of connection: Connection) {
        Task { [patience] in
            var seen = connection.activity(on: lane)
            while (try? await Task.sleep(for: patience)) != nil {
                guard let now = connection.activity(on: lane) else { return }
                if now == seen {
                    drop(connection, because: ServerError(code: "no_answer", message: "No answer from OpenAI."))
                    return
                }
                seen = now
            }
        }
    }

    // MARK: - Head start

    /// What was handed over while the user was talking.
    private struct Warm {
        var request: OperatorRequest
        var lane: String
        var connection: Connection
        var response: Task<String?, any Error>
    }

    /// The head start, if it is the beginning of `request`. Used once: a lane only
    /// remembers its latest response.
    private func takeWarm(for request: OperatorRequest, on connection: Connection) -> Warm? {
        guard let warm, warm.connection === connection, warm.request.effort == request.effort,
              warm.request.instructions == request.instructions, warm.request.tools == request.tools,
              request.items.count > warm.request.items.count,
              request.items.starts(with: warm.request.items) else {
            discardWarm()
            return nil
        }
        self.warm = nil
        return warm
    }

    private func discardWarm() {
        if let warm { warm.connection.release(warm.lane) }
        warm = nil
    }

    // MARK: - Connection

    private func open() throws -> Connection {
        if let connection {
            if connection.isUsable(maximumAge: maximumAge) { return connection }
            // Left to finish what it is doing; nothing new goes to it.
            self.connection = nil
            warm = nil
            Task {
                try? await Task.sleep(for: .seconds(60))
                drop(connection, because: nil)
            }
        }
        guard let key = key(), !key.isEmpty else { throw OperatorFailure.noKey }
        let connection = Connection(transport: connect(key), maximumLanes: Self.maximumLanes)
        self.connection = connection
        Task {
            do {
                while true {
                    if let error = connection.deliver(try await connection.transport.receive()) {
                        return drop(connection, because: error)
                    }
                }
            } catch {
                drop(connection, because: .disconnected(error))
            }
        }
        return connection
    }

    private func drop(_ dropped: Connection?, because error: ServerError?) {
        guard let dropped else { return }
        dropped.fail(error ?? ServerError(code: "closed", message: "The connection was closed."))
        dropped.transport.close()
        if connection === dropped { connection = nil }
        if warm?.connection === dropped { warm = nil }
    }

    // MARK: - Wire format

    private func body(
        _ request: OperatorRequest, items: [OperatorItem], previous: String?, generate: Bool,
        extraTools: [[String: Any]] = []
    ) -> [String: Any] {
        var body: [String: Any] = [
            "type": "response.create", "model": models.name(for: request.effort), "store": false,
            "instructions": request.instructions, "input": items.map(Self.encode),
            "tools": request.tools.map(Self.encode) + extraTools, "tool_choice": request.mustCallTool ? "required" : "auto",
            "parallel_tool_calls": false, "reasoning": ["effort": "none"],
        ]
        if let previous { body["previous_response_id"] = previous }
        if !generate { body["generate"] = false }
        return body
    }

    private static func encode(_ tool: ToolDefinition) -> [String: Any] {
        ["type": "function", "name": tool.name, "description": tool.description, "strict": true,
         "parameters": (try? JSONSerialization.jsonObject(with: tool.parameters)) ?? [String: Any]()]
    }

    private static func encode(_ item: OperatorItem) -> [String: Any] {
        func parts(_ text: String, _ picture: Data?) -> [[String: Any]] {
            var parts: [[String: Any]] = [["type": "input_text", "text": text]]
            if let picture {
                parts.append(["type": "input_image", "detail": "original",
                              "image_url": "data:image/jpeg;base64,\(picture.base64EncodedString())"])
            }
            return parts
        }
        return switch item {
        case .user(let text, let picture): ["role": "user", "content": parts(text, picture)]
        case .assistant(let text): ["role": "assistant", "content": [["type": "output_text", "text": text]]]
        case .toolCall(let call):
            ["type": "function_call", "call_id": call.id, "name": call.name,
             "arguments": String(decoding: call.arguments, as: UTF8.self)]
        case .toolResult(let id, _, let text, let picture):
            ["type": "function_call_output", "call_id": id, "output": parts(text, picture)]
        }
    }
}

// MARK: - Server events

/// What the operator needs out of the API's event stream.
enum ServerEvent: Sendable, Equatable {
    case created(id: String)
    case text(String)
    case toolCall(ToolCall)
    case completed(TokenUsage)

    enum Decoded: Equatable {
        case event(ServerEvent)
        case error(ServerError)
        case irrelevant
    }

    static func decode(_ message: Data) -> (lane: String?, decoded: Decoded) {
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any],
              let type = object["type"] as? String else { return (nil, .irrelevant) }
        let response = object["response"] as? [String: Any]
        let decoded: Decoded = switch type {
        case "response.created":
            (response?["id"] as? String).map { .event(.created(id: $0)) } ?? .irrelevant
        case "response.output_text.delta":
            (object["delta"] as? String).map { .event(.text($0)) } ?? .irrelevant
        case "response.output_item.done": toolCall(object["item"] as? [String: Any])
        case "response.completed", "response.incomplete": .event(.completed(usage(response)))
        case "response.failed", "error":
            .error(ServerError((object["error"] ?? response?["error"]) as? [String: Any], message: object["message"] as? String))
        default: .irrelevant
        }
        return (object["stream_id"] as? String, decoded)
    }

    private static func toolCall(_ item: [String: Any]?) -> Decoded {
        guard let item, item["type"] as? String == "function_call",
              let id = item["call_id"] as? String, let name = item["name"] as? String else { return .irrelevant }
        let arguments = Data((item["arguments"] as? String ?? "{}").utf8)
        return .event(.toolCall(ToolCall(id: id, name: name, arguments: arguments)))
    }

    private static func usage(_ response: [String: Any]?) -> TokenUsage {
        let usage = response?["usage"] as? [String: Any]
        func count(_ key: String, in object: [String: Any]?) -> Int { (object?[key] as? NSNumber)?.intValue ?? 0 }
        return TokenUsage(
            inputTokens: count("input_tokens", in: usage),
            cachedInputTokens: count("cached_tokens", in: usage?["input_tokens_details"] as? [String: Any]),
            outputTokens: count("output_tokens", in: usage),
            reasoningTokens: count("reasoning_tokens", in: usage?["output_tokens_details"] as? [String: Any]))
    }
}

struct ServerError: Error, Sendable, Equatable {
    var code: String
    var message: String

    init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    init(_ error: [String: Any]?, message: String?) {
        code = error?["code"] as? String ?? error?["type"] as? String ?? "unknown"
        self.message = error?["message"] as? String ?? message ?? "OpenAI reported an error."
    }

    static func disconnected(_ error: any Error) -> ServerError {
        if let refused = error as? WebSocketTransport.Refused {
            return ServerError(code: "http_\(refused.status)", message: refused.localizedDescription)
        }
        return ServerError(code: "disconnected", message: error.localizedDescription)
    }

    /// The socket itself is used up, though it is still open.
    var isAboutConnection: Bool {
        ["websocket_connection_limit_reached", "websocket_stream_limit_reached", "invalid_stream_id"].contains(code)
    }

    var isWorthRetrying: Bool {
        isAboutConnection || [
            "disconnected", "no_answer", "previous_response_not_found", "rate_limit_exceeded",
            "server_error", "internal_error", "overloaded_error", "http_500", "http_502", "http_503", "http_504",
        ].contains(code)
    }

    var failure: OperatorFailure {
        switch code {
        case "http_401", "http_403", "invalid_api_key", "invalid_request_api_key": .badKey
        case "insufficient_quota", "billing_hard_limit_reached", "billing_not_active": .outOfCredit
        case "disconnected", "no_answer", "closed": .offline(message)
        default: .other(message)
        }
    }
}

// MARK: - Lanes

/// One socket and who is waiting for what on it.
///
/// Events on a lane arrive in the order its requests were sent, so the answers go to
/// the oldest waiting request until its last event.
private final class Connection: @unchecked Sendable {
    private struct Lane {
        var waiting: [AsyncThrowingStream<ServerEvent, any Error>.Continuation] = []
        var activity = 0
        /// Held for a follow-up on the same lane.
        var isHeld = true
    }

    let transport: any SocketTransport
    private let maximumLanes: Int
    private let openedAt = ContinuousClock.now
    private let lock = NSLock()
    private var lanes: [String: Lane] = [:]
    private var closed = false

    init(transport: any SocketTransport, maximumLanes: Int) {
        self.transport = transport
        self.maximumLanes = maximumLanes
    }

    func isUsable(maximumAge: Duration) -> Bool {
        lock.withLock { !closed && ContinuousClock.now - openedAt < maximumAge && (lanes.count < maximumLanes || idleLane != nil) }
    }

    private var idleLane: String? { lanes.first { $0.value.waiting.isEmpty && !$0.value.isHeld }?.key }

    /// A lane nobody is using. ``isUsable(maximumAge:)`` has just said there is one.
    func takeLane() -> String {
        lock.withLock {
            let name = idleLane ?? "lane-\(lanes.count)"
            lanes[name, default: Lane()].isHeld = true
            return name
        }
    }

    /// The lane may be used by someone else once it is quiet.
    func release(_ name: String) {
        lock.withLock { lanes[name]?.isHeld = false }
    }

    func expect(on name: String) -> AsyncThrowingStream<ServerEvent, any Error> {
        AsyncThrowingStream { continuation in
            lock.withLock {
                guard !closed else {
                    continuation.finish(throwing: ServerError(code: "disconnected", message: "The connection was closed."))
                    return
                }
                lanes[name, default: Lane()].waiting.append(continuation)
            }
        }
    }

    /// Changes whenever something arrives on the lane; `nil` when nobody is waiting on it.
    func activity(on name: String) -> Int? {
        lock.withLock { lanes[name].flatMap { $0.waiting.isEmpty ? nil : $0.activity } }
    }

    /// - Returns: an error about the connection itself rather than about one lane.
    func deliver(_ message: Data) -> ServerError? {
        let (name, decoded) = ServerEvent.decode(message)
        guard let name else {
            if case .error(let error) = decoded { return error }
            return nil
        }
        lock.withLock {
            guard var lane = lanes[name] else { return }
            lane.activity += 1
            defer { lanes[name] = lane }
            guard let first = lane.waiting.first else { return }
            func finish(_ error: ServerError?) {
                lane.waiting.removeFirst()
                if let error { first.finish(throwing: error) } else { first.finish() }
            }
            switch decoded {
            case .irrelevant: break
            case .error(let error): finish(error)
            case .event(let event):
                first.yield(event)
                if case .completed = event { finish(nil) }
            }
        }
        return nil
    }

    func fail(_ error: ServerError) {
        let waiting = lock.withLock {
            closed = true
            defer { lanes = [:] }
            return lanes.values.flatMap(\.waiting)
        }
        waiting.forEach { $0.finish(throwing: error) }
    }
}

// MARK: - URLSession

/// The real socket.
final class WebSocketTransport: SocketTransport {
    /// The server answered the handshake with an ordinary HTTP status.
    struct Refused: LocalizedError {
        var status: Int
        var errorDescription: String? { "OpenAI refused the connection (HTTP \(status))." }
    }

    private static let endpoint = URL(string: "wss://api.openai.com/v1/responses")!
    /// `timeoutIntervalForRequest` also ends a socket that is merely idle, and between
    /// two instructions this one is idle for as long as the user thinks.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3600
        return URLSession(configuration: configuration)
    }()

    private let task: URLSessionWebSocketTask
    private let keepAlive: Task<Void, Never>

    init(key: String) {
        var request = URLRequest(url: Self.endpoint)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let task = Self.session.webSocketTask(with: request)
        task.maximumMessageSize = 16 << 20
        task.resume()
        self.task = task
        keepAlive = Task {
            while (try? await Task.sleep(for: .seconds(25))) != nil { task.sendPing { _ in } }
        }
    }

    func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw refusal ?? error }
    }

    func receive() async throws -> Data {
        do {
            return switch try await task.receive() {
            case .string(let text): Data(text.utf8)
            case .data(let data): data
            @unknown default: Data()
            }
        } catch { throw refusal ?? error }
    }

    func close() {
        keepAlive.cancel()
        task.cancel(with: .goingAway, reason: nil)
    }

    private var refusal: Refused? {
        guard let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 else { return nil }
        return Refused(status: status)
    }
}
