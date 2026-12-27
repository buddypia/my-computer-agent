import Foundation
import MCACore
import Testing
@testable import MCAReasoning

/// A socket whose far end is the test.
private final class FakeTransport: SocketTransport, @unchecked Sendable {
    struct Closed: Error {}

    private let lock = NSLock()
    private var inbox: [Result<Data, any Error>] = []
    private var reader: CheckedContinuation<Data, any Error>?
    private var sentTexts: [String] = []
    private var sendWaiters: [(count: Int, resume: CheckedContinuation<Void, Never>)] = []
    private(set) var isClosed = false
    /// Answers each request as it arrives.
    var onSend: (@Sendable (FakeTransport, [String: Any]) -> Void)?
    var sendError: (any Error)?

    func send(_ text: String) async throws {
        if let sendError { throw sendError }
        let due = lock.withLock {
            sentTexts.append(text)
            let due = sendWaiters.filter { $0.count <= sentTexts.count }
            sendWaiters.removeAll { $0.count <= sentTexts.count }
            return due
        }
        due.forEach { $0.resume.resume() }
        onSend?(self, Self.object(text))
    }

    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if inbox.isEmpty {
                if isClosed {
                    lock.unlock()
                    continuation.resume(throwing: Closed())
                } else {
                    reader = continuation
                    lock.unlock()
                }
            } else {
                let next = inbox.removeFirst()
                lock.unlock()
                continuation.resume(with: next)
            }
        }
    }

    func close() {
        let waiting = lock.withLock {
            isClosed = true
            defer { reader = nil }
            return reader
        }
        waiting?.resume(throwing: Closed())
    }

    func deliver(_ result: Result<Data, any Error>) {
        lock.lock()
        if let waiting = reader {
            reader = nil
            lock.unlock()
            waiting.resume(with: result)
        } else {
            inbox.append(result)
            lock.unlock()
        }
    }

    func push(_ type: String, lane: String?, _ fields: [String: Any] = [:]) {
        var event = fields
        event["type"] = type
        if let lane { event["stream_id"] = lane }
        deliver(.success(try! JSONSerialization.data(withJSONObject: event)))
    }

    /// A whole answer: created, one piece of text, completed.
    func answer(_ text: String, lane: String, id: String = "r") {
        push("response.created", lane: lane, ["response": ["id": id]])
        push("response.output_text.delta", lane: lane, ["delta": text])
        push("response.completed", lane: lane, ["response": ["id": id]])
    }

    func fail(lane: String?, code: String) {
        push("error", lane: lane, ["error": ["code": code, "message": code]])
    }

    var requests: [[String: Any]] { lock.withLock { sentTexts }.map(Self.object) }

    func request(_ number: Int) async -> [String: Any] {
        await withCheckedContinuation { continuation in
            lock.lock()
            if sentTexts.count >= number {
                lock.unlock()
                continuation.resume()
            } else {
                sendWaiters.append((number, continuation))
                lock.unlock()
            }
        }
        return requests[number - 1]
    }

    private static func object(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
    }
}

/// Every connection the socket opens, each scripted by its number.
private final class Server: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [FakeTransport] = []
    private let script: @Sendable (Int, FakeTransport) -> Void

    init(_ script: @escaping @Sendable (Int, FakeTransport) -> Void = { _, _ in }) { self.script = script }

    var connections: [FakeTransport] { lock.withLock { opened } }

    func socket(
        key: String? = "test-key", patience: Duration = .seconds(600), maximumAge: Duration = .seconds(3000)
    ) -> OpenAIResponsesSocket {
        OpenAIResponsesSocket(key: { key }, patience: patience, maximumAge: maximumAge) { _ in
            let transport = FakeTransport()
            let number = self.lock.withLock {
                self.opened.append(transport)
                return self.opened.count
            }
            self.script(number, transport)
            return transport
        }
    }
}

private func lane(_ request: [String: Any]) -> String { request["stream_id"] as? String ?? "" }

private func request(_ texts: [String], effort: OperatorEffort = .quick) -> OperatorRequest {
    OperatorRequest(effort: effort, instructions: "i", tools: [], items: texts.map { .user($0, picture: nil) })
}

private func collect(_ socket: OpenAIResponsesSocket, _ request: OperatorRequest) async throws -> String {
    var text = ""
    for try await event in socket.respond(to: request) {
        if case .text(let delta) = event { text += delta }
    }
    return text
}

/// Answers every request that is meant to generate, and every head start.
private func echo(_ transport: FakeTransport) {
    transport.onSend = { transport, body in
        if body["generate"] as? Bool == false {
            transport.push("response.created", lane: lane(body), ["response": ["id": "warm"]])
            transport.push("response.completed", lane: lane(body))
        } else {
            transport.answer("ok", lane: lane(body))
        }
    }
}

@Suite struct OpenAIResponsesSocketTests {
    @Test func oneConnectionAndOneLaneServeStepAfterStep() async throws {
        let server = Server { echo($1) }
        let socket = server.socket()
        #expect(try await collect(socket, request(["a"])) == "ok")
        #expect(try await collect(socket, request(["a", "b"], effort: .careful)) == "ok")
        let sent = server.connections.flatMap(\.requests)
        #expect(server.connections.count == 1)
        #expect(sent.map(lane) == ["lane-0", "lane-0"])
        #expect(sent.map { $0["model"] as? String } == ["gpt-6-luna", "gpt-6.1-terra"])
        #expect(sent.allSatisfy { $0["store"] as? Bool == false })
        await socket.close()
    }

    @Test func theHeadStartIsContinuedWithOnlyWhatIsNew() async throws {
        let server = Server { echo($1) }
        let socket = server.socket()
        await socket.prepare(request(["screen"]))
        #expect(try await collect(socket, request(["screen", "words"])) == "ok")
        let sent = server.connections[0].requests
        #expect(sent[0]["generate"] as? Bool == false)
        #expect(sent[1]["previous_response_id"] as? String == "warm")
        #expect(sent[1]["generate"] == nil)
        #expect((sent[1]["input"] as? [Any])?.count == 1)
        #expect(lane(sent[1]) == lane(sent[0]))
        // Used once.
        _ = try await collect(socket, request(["screen", "words", "more"]))
        #expect(server.connections[0].requests[2]["previous_response_id"] == nil)
        await socket.close()
    }

    @Test(arguments: [request(["other", "words"]), request(["screen"]), request(["screen", "words"], effort: .careful)])
    func aHeadStartThatDoesNotFitIsDiscarded(next: OperatorRequest) async throws {
        let server = Server { echo($1) }
        let socket = server.socket()
        await socket.prepare(request(["screen"]))
        #expect(try await collect(socket, next) == "ok")
        let sent = server.connections[0].requests
        #expect(sent[1]["previous_response_id"] == nil)
        #expect((sent[1]["input"] as? [Any])?.count == next.items.count)
        await socket.close()
    }

    @Test func aHeadStartThatFailedCostsOnlyItself() async throws {
        let server = Server { _, transport in
            transport.onSend = { transport, body in
                if body["generate"] as? Bool == false {
                    transport.fail(lane: lane(body), code: "invalid_request_error")
                } else {
                    transport.answer("ok", lane: lane(body))
                }
            }
        }
        let socket = server.socket()
        await socket.prepare(request(["screen"]))
        #expect(try await collect(socket, request(["screen", "words"])) == "ok")
        #expect(server.connections[0].requests.last?["previous_response_id"] == nil)
        await socket.close()
    }

    @Test func aForgottenHeadStartIsSentAgainInFull() async throws {
        let server = Server { _, transport in
            transport.onSend = { transport, body in
                if body["generate"] as? Bool == false {
                    transport.push("response.created", lane: lane(body), ["response": ["id": "warm"]])
                    transport.push("response.completed", lane: lane(body))
                } else if body["previous_response_id"] != nil {
                    transport.fail(lane: lane(body), code: "previous_response_not_found")
                } else {
                    transport.answer("ok", lane: lane(body))
                }
            }
        }
        let socket = server.socket()
        await socket.prepare(request(["screen"]))
        #expect(try await collect(socket, request(["screen", "words"])) == "ok")
        let last = try #require(server.connections[0].requests.last)
        #expect((last["input"] as? [Any])?.count == 2)
        await socket.close()
    }

    /// The API cannot be told to stop: the abandoned answer is left on its lane.
    @Test func anAbandonedAnswerDoesNotLeakIntoTheNextOne() async throws {
        let server = Server()
        let socket = server.socket()
        let first = Task { try await collect(socket, request(["a"])) }
        while server.connections.isEmpty { await Task.yield() }
        let transport = server.connections[0]
        let abandoned = lane(await transport.request(1))
        first.cancel()
        _ = await first.result
        let second = Task { try await collect(socket, request(["b"])) }
        let current = lane(await transport.request(2))
        #expect(current != abandoned)
        transport.answer("stale", lane: abandoned)
        transport.answer("fresh", lane: current)
        #expect(try await second.value == "fresh")
        // Quiet now, so it is used again.
        let third = Task { try await collect(socket, request(["c"])) }
        let reused = lane(await transport.request(3))
        #expect([abandoned, current].contains(reused))
        transport.answer("third", lane: reused)
        #expect(try await third.value == "third")
        await socket.close()
    }

    @Test(arguments: ["server_error", "rate_limit_exceeded", "websocket_connection_limit_reached"])
    func aPassingFailureIsRetriedOnce(code: String) async throws {
        let server = Server { number, transport in
            transport.onSend = { transport, body in
                if number == 1, transport.requests.count == 1 {
                    transport.fail(lane: lane(body), code: code)
                } else {
                    transport.answer("ok", lane: lane(body))
                }
            }
        }
        let socket = server.socket()
        #expect(try await collect(socket, request(["a"])) == "ok")
        #expect(server.connections.flatMap(\.requests).count == 2)
        // A connection that is used up is replaced; otherwise it is kept.
        #expect(server.connections.count == (code.hasPrefix("websocket") ? 2 : 1))
        await socket.close()
    }

    @Test func aSecondFailureIsReported() async {
        let server = Server { _, transport in
            transport.onSend = { $0.fail(lane: lane($1), code: "server_error") }
        }
        let socket = server.socket()
        await #expect(throws: OperatorFailure.other("server_error")) { _ = try await collect(socket, request(["a"])) }
        #expect(server.connections.flatMap(\.requests).count == 2)
        await socket.close()
    }

    @Test func nothingIsRetriedOnceSomethingWasSaid() async {
        let server = Server { _, transport in
            transport.onSend = { transport, body in
                transport.push("response.output_text.delta", lane: lane(body), ["delta": "Half"])
                transport.fail(lane: lane(body), code: "server_error")
            }
        }
        let socket = server.socket()
        var heard = ""
        await #expect(throws: OperatorFailure.other("server_error")) {
            for try await event in socket.respond(to: request(["a"])) {
                if case .text(let delta) = event { heard += delta }
            }
        }
        #expect(heard == "Half")
        #expect(server.connections.flatMap(\.requests).count == 1)
        await socket.close()
    }

    @Test func withoutAKeyNothingIsOpened() async {
        let server = Server()
        for key in [nil, ""] as [String?] {
            await #expect(throws: OperatorFailure.noKey) { _ = try await collect(server.socket(key: key), request(["a"])) }
        }
        #expect(server.connections.isEmpty)
    }

    @Test(arguments: [401, 403])
    func aRefusedKeyIsABadKey(status: Int) async {
        let server = Server { $1.sendError = WebSocketTransport.Refused(status: status) }
        let socket = server.socket()
        await #expect(throws: OperatorFailure.badKey) { _ = try await collect(socket, request(["a"])) }
        #expect(server.connections.count == 1)
    }

    @Test(arguments: [String?.some("lane-0"), nil])
    func noCreditIsSaidAsSuch(where errorLane: String?) async {
        let server = Server { _, transport in
            transport.onSend = { transport, _ in transport.fail(lane: errorLane, code: "insufficient_quota") }
        }
        let socket = server.socket()
        await #expect(throws: OperatorFailure.outOfCredit) { _ = try await collect(socket, request(["a"])) }
        #expect(server.connections.flatMap(\.requests).count == 1)
        await socket.close()
    }

    @Test func aDroppedConnectionIsReopenedOnceThenReportedOffline() async {
        let server = Server { _, transport in
            transport.onSend = { transport, _ in transport.deliver(.failure(URLError(.networkConnectionLost))) }
        }
        let socket = server.socket()
        await #expect { _ = try await collect(socket, request(["a"])) } throws: { error in
            if case OperatorFailure.offline = error { true } else { false }
        }
        #expect(server.connections.count == 2)
        let closed = server.connections.map { $0.isClosed }
        #expect(closed == [true, true])
    }

    @Test func silenceIsGivenUpOn() async {
        let server = Server()
        let socket = server.socket(patience: .milliseconds(40))
        await #expect(throws: OperatorFailure.offline("No answer from OpenAI.")) {
            _ = try await collect(socket, request(["a"]))
        }
        #expect(server.connections.count == 2)
    }

    @Test func aConnectionWithoutAFreeLaneIsReplaced() async throws {
        let server = Server()
        let socket = server.socket()
        var lanes: Set<String> = []
        for number in 1...31 {
            let answer = Task { try await collect(socket, request(["a"])) }
            while server.connections.isEmpty { await Task.yield() }
            if number <= 30 {
                lanes.insert(lane(await server.connections[0].request(number)))
            } else {
                while server.connections.count < 2 { await Task.yield() }
                _ = await server.connections[1].request(1)
            }
            answer.cancel()
            _ = await answer.result
        }
        #expect(lanes.count == 30)
        #expect(server.connections.count == 2)
        await socket.close()
    }

    @Test func anOldConnectionIsReplaced() async throws {
        let server = Server { echo($1) }
        let socket = server.socket(maximumAge: .zero)
        _ = try await collect(socket, request(["a"]))
        _ = try await collect(socket, request(["b"]))
        #expect(server.connections.count == 2)
        await socket.close()
    }

    /// OpenAI offers web search only on a connection whose first response asked for it.
    @Test func searchHasAConnectionOfItsOwnAndLeavesTheHeadStartAlone() async throws {
        let server = Server { echo($1) }
        let socket = server.socket()
        await socket.prepare(request(["screen"]))
        #expect(try await socket.search("what") == "ok")
        #expect(try await socket.search("who") == "ok")
        #expect(try await collect(socket, request(["screen", "words"])) == "ok")
        #expect(server.connections.count == 2)
        let firstTools = server.connections[1].requests.map { ($0["tools"] as? [[String: Any]])?.first?["type"] as? String }
        #expect(firstTools == ["web_search", "web_search"])
        #expect(server.connections[0].requests.last?["previous_response_id"] as? String == "warm")
        await socket.close()
        let closed = server.connections.map { $0.isClosed }
        #expect(closed == [true, true])
    }
}
