import Foundation
import MCACore
import os
import Testing

@testable import MCAReasoning

/// Google's end of the line: answers each request with the next script, and keeps the requests.
private final class FakeGemini: Sendable {
    enum Reply: Sendable {
        case chunks([String])
        case refusal(Int, String = "")
        case broken(after: [String], LanguageModelError)
    }

    private let state: OSAllocatedUnfairLock<(replies: [Reply], bodies: [Data], keys: [String?])>

    init(_ replies: Reply...) { state = .init(initialState: (replies, [], [])) }

    var bodies: [[String: Any]] {
        state.withLock { $0.bodies }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    var keys: [String?] { state.withLock { $0.keys } }

    func model(_ name: String = "gemini-helium", key: String? = "k") -> GeminiOperatorModel {
        GeminiOperatorModel(model: name, key: { key }, pause: .zero, lines: { request in
            let reply = self.state.withLock { state in
                state.bodies.append(request.httpBody ?? Data())
                state.keys.append(request.value(forHTTPHeaderField: "x-goog-api-key"))
                return state.replies.isEmpty ? Reply.chunks([]) : state.replies.removeFirst()
            }
            let (chunks, error): ([String], LanguageModelError?) = switch reply {
            case .chunks(let chunks): (chunks, nil)
            case .broken(let chunks, let error): (chunks, error)
            case .refusal(let status, let body): throw LanguageModelError.http(status: status, body: body)
            }
            return AsyncThrowingStream { continuation in
                chunks.forEach { continuation.yield($0) }
                continuation.finish(throwing: error)
            }
        })
    }
}

private func text(_ text: String, finish: String? = nil) -> String {
    #"{"candidates":[{"content":{"role":"model","parts":[{"text":"\#(text)"}]}\#(finish.map { #","finishReason":"\#($0)""# } ?? "")}]}"#
}

private func finished(_ reason: String) -> String { #"{"candidates":[{"finishReason":"\#(reason)"}]}"# }

@Suite("Gemini as the operator")
struct GeminiOperatorModelTests {
    private let click = ToolDefinition(
        name: "click", description: "Clicks.",
        parameters: Data(#"{"type":"object","properties":{"who":{"type":["string","null"]}},"additionalProperties":false}"#.utf8))

    private func request(
        _ items: [OperatorItem] = [.user("hi", picture: nil)], effort: OperatorEffort = .careful, tools: [ToolDefinition] = [],
        mustCallTool: Bool = false
    ) -> OperatorRequest {
        OperatorRequest(effort: effort, instructions: "Be brief.", tools: tools, mustCallTool: mustCallTool, items: items)
    }

    private func answer(_ model: GeminiOperatorModel, _ request: OperatorRequest) async throws -> [OperatorModelEvent] {
        var events: [OperatorModelEvent] = []
        for try await event in model.respond(to: request) { events.append(event) }
        return events
    }

    private func level(_ body: [String: Any]) -> String? {
        body.object("generationConfig")?.object("thinkingConfig")?.string("thinkingLevel")
    }

    // MARK: - What is sent

    /// A picture next to the function response rather than in it makes the answers worse, says Google.
    @Test func putsTheScreenInsideTheResultOfTheCall() throws {
        let call = ToolCall(id: "c1", name: "click", arguments: Data(#"{"who":"me"}"#.utf8), providerState: ["thoughtSignature": "sig"])
        let body = GeminiOperatorModel.body(request([
            .user("[current screen]", picture: Data([1])), .user("press it", picture: nil), .assistant("Pressing."), .toolCall(call),
            .toolResult(callID: "c1", name: "click", text: "Clicked.", picture: Data([2])),
        ]), model: "gemini-helium")

        let contents = try #require(body.array("contents"))
        #expect(contents.map { $0.string("role") } == ["user", "user", "model", "user"])
        // The older screen is only mentioned.
        #expect(contents[0].array("parts")?.count == 1)

        let said = try #require(contents[2].array("parts"))
        #expect(said.count == 2)
        #expect(said[0].string("text") == "Pressing.")
        #expect(said[1].string("thoughtSignature") == "sig")
        #expect(said[1].object("functionCall")?.string("id") == "c1")
        #expect(said[1].object("functionCall")?.object("args")?.string("who") == "me")

        let results = try #require(contents[3].array("parts"))
        #expect(results.count == 1)
        let result = try #require(results[0].object("functionResponse"))
        #expect(result.string("id") == "c1")
        #expect(result.string("name") == "click")
        #expect(result.object("response")?.string("result") == "Clicked.")
        let picture = try #require(result.array("parts")?.first)
        #expect(picture.object("inlineData")?.string("mimeType") == "image/jpeg")
        #expect(picture.object("inlineData")?.string("data") == Data([2]).base64EncodedString())
        #expect(picture.object("mediaResolution")?.string("level") == "MEDIA_RESOLUTION_ULTRA_HIGH")
    }

    /// Without one the whole request is refused.
    @Test func aCallWithoutASignatureGetsTheOneThatIsNotChecked() throws {
        let body = GeminiOperatorModel.body(
            request([.user("a", picture: nil), .toolCall(ToolCall(id: "1", name: "click", arguments: Data("{}".utf8)))]), model: "gemini-helium")
        #expect(body.array("contents")?.last?.array("parts")?.first?.string("thoughtSignature") == GeminiExecutor.unsignedCallSignature)
    }

    @Test func thinksAsLittleAsTheAnswerIsWorth() {
        #expect(level(GeminiOperatorModel.body(request(effort: .quick), model: "gemini-helium")) == "minimal")
        #expect(level(GeminiOperatorModel.body(request(effort: .careful), model: "gemini-helium")) == "low")
        // This one answers "minimal" with an error.
        #expect(level(GeminiOperatorModel.body(request(effort: .quick), model: "gemini-4-neon")) == "low")
    }

    @Test func asksForACallWhenOnlyACallWillDo() throws {
        let free = GeminiOperatorModel.body(request(tools: [click]), model: "gemini-helium")
        #expect(free["toolConfig"] == nil)
        let forced = GeminiOperatorModel.body(request(tools: [click], mustCallTool: true), model: "gemini-helium")
        #expect(forced.object("toolConfig")?.object("functionCallingConfig")?.string("mode") == "ANY")
        // `parameters` would refuse both the choice of types and `additionalProperties`.
        let declaration = try #require(forced.array("tools")?.first?.array("functionDeclarations")?.first)
        #expect(declaration["parameters"] == nil)
        let schema = try #require(declaration.object("parametersJsonSchema"))
        #expect(schema["additionalProperties"] as? Bool == false)
        #expect(schema.object("properties")?.object("who")?["type"] as? [String] == ["string", "null"])
    }

    // MARK: - What comes back

    @Test func passesOnTextTheCallAndWhatItCost() async throws {
        let gemini = FakeGemini(.chunks([
            text("Press"), text("ing."),
            #"{"candidates":[{"content":{"parts":[{"text":"hm","thought":true},{"functionCall":{"id":"c9","name":"click","args":{"who":"me"}},"thoughtSignature":"s"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":10,"cachedContentTokenCount":4,"candidatesTokenCount":3,"thoughtsTokenCount":2}}"#,
        ]))
        let events = try await answer(gemini.model(), request())
        #expect(events == [
            .text("Press"), .text("ing."),
            .toolCall(ToolCall(id: "c9", name: "click", arguments: Data(#"{"who":"me"}"#.utf8), providerState: ["thoughtSignature": "s"])),
            .usage(TokenUsage(inputTokens: 10, cachedInputTokens: 4, outputTokens: 3, reasoningTokens: 2)),
        ])
        #expect(gemini.keys == ["k"])
    }

    @Test(arguments: [429, 500, 503]) func triesOnceMoreWhenItIsBusy(status: Int) async throws {
        let gemini = FakeGemini(.refusal(status), .chunks([text("yes", finish: "STOP")]))
        #expect(try await answer(gemini.model(), request()) == [.text("yes")])
        #expect(gemini.bodies.count == 2)
    }

    @Test func givesUpAfterTheSecondRefusal() async throws {
        let gemini = FakeGemini(.refusal(503), .refusal(503, #"{"error":{"message":"The model is overloaded."}}"#), .chunks([text("late")]))
        await #expect(throws: OperatorFailure.other("The model is overloaded. (HTTP 503)")) { try await answer(gemini.model(), request()) }
        #expect(gemini.bodies.count == 2)
    }

    /// Trying again cannot help, and what the user is told depends on which it is.
    @Test func saysWhatIsWrongWithTheAccountAtOnce() async throws {
        for (reply, failure): (FakeGemini.Reply, OperatorFailure) in [
            (.refusal(402, #"{"error":{"message":"Your prepayment credits are depleted."}}"#), .outOfCredit),
            (.refusal(400, #"{"error":{"details":[{"reason":"API_KEY_INVALID"}]}}"#), .badKey), (.refusal(403), .badKey),
            (.refusal(400, #"{"error":{"message":"Bad request."}}"#), .other("Bad request. (HTTP 400)")),
        ] {
            let gemini = FakeGemini(reply, .chunks([text("no")]))
            await #expect(throws: failure) { try await answer(gemini.model(), request()) }
            #expect(gemini.bodies.count == 1)
        }
        let gemini = FakeGemini()
        await #expect(throws: OperatorFailure.noKey) { try await answer(gemini.model(key: nil), request()) }
        #expect(gemini.bodies.isEmpty)
    }

    /// The beginning of an answer that is already on the screen cannot be taken back.
    @Test func doesNotStartOverOnceItHasSpoken() async throws {
        // Each of these but the first would be tried again, had nothing been said.
        for reply: FakeGemini.Reply in [
            .broken(after: [text("One")], .transport("lost")),
            .broken(after: [text("One")], .http(status: 503, body: "")),
            .chunks([text("One"), #"{"error":{"code":503,"message":"Overloaded."}}"#]),
            .chunks([text("One"), finished("MALFORMED_FUNCTION_CALL")]),
            .chunks([text("One")]),
        ] {
            let gemini = FakeGemini(reply, .chunks([text("Two", finish: "STOP")]))
            var heard: [OperatorModelEvent] = []
            await #expect(throws: OperatorFailure.self) {
                for try await event in gemini.model().respond(to: request()) { heard.append(event) }
            }
            #expect(heard == [.text("One")])
            #expect(gemini.bodies.count == 1)
        }
    }

    /// Half an answer must not pass for a whole one.
    @Test(arguments: ["MAX_TOKENS", "OTHER", "TOO_MANY_TOOL_CALLS", "SOMETHING_NEW"])
    func anAnswerThatWasCutOffIsAFailure(reason: String) async throws {
        let gemini = FakeGemini(.chunks([text("One and", finish: reason)]))
        await #expect(throws: OperatorFailure.other("Gemini's answer broke off.")) { try await answer(gemini.model(), request()) }
    }

    /// Otherwise the operator takes the silence for "done".
    @Test func silenceIsNotAnAnswer() async throws {
        for silence in [[finished("MALFORMED_FUNCTION_CALL")], [finished("STOP")], [], [#"{"error":{"code":503,"message":"Overloaded."}}"#]] {
            let recovering = FakeGemini(.chunks(silence), .chunks([text("ok", finish: "STOP")]))
            #expect(try await answer(recovering.model(), request()) == [.text("ok")])
            let broken = FakeGemini(.chunks(silence), .chunks(silence), .chunks([text("late", finish: "STOP")]))
            await #expect(throws: OperatorFailure.self) { try await answer(broken.model(), request()) }
            #expect(broken.bodies.count == 2)
        }
        for refused in [finished("SAFETY"), #"{"promptFeedback":{"blockReason":"SAFETY"}}"#] {
            let gemini = FakeGemini(.chunks([refused]))
            await #expect(throws: OperatorFailure.other("Gemini declined to answer this.")) { try await answer(gemini.model(), request()) }
            #expect(gemini.bodies.count == 1)
        }
    }

    // MARK: - The web

    private func grounded(_ sites: String...) -> String {
        let chunks = sites.map { #"{"web":{"uri":"https://example.com/redirect","title":"\#($0)"}}"# }.joined(separator: ",")
        return #"{"candidates":[{"groundingMetadata":{"groundingChunks":[\#(chunks)]},"finishReason":"STOP"}]}"#
    }

    @Test func aSearchNamesTheSitesItRestsOn() async throws {
        let gemini = FakeGemini(.chunks([text("It is a pattern."), grounded("a.example", "b.example", "a.example")]))
        #expect(try await gemini.model().search("circuit breaker") == "It is a pattern.\nSource: a.example, b.example")
        #expect(gemini.bodies.first?.array("tools")?.first?.object("google_search") != nil)

        let named = FakeGemini(.chunks([text("It is a pattern (a.example)."), grounded("a.example")]))
        #expect(try await named.model().search("circuit breaker") == "It is a pattern (a.example).")
    }

    /// The model can name a source without having looked at one.
    @Test func anAnswerFromMemoryIsNotASearch() async throws {
        let gemini = FakeGemini(.chunks([text("It is a pattern. Source: Wikipedia", finish: "STOP")]))
        await #expect(throws: OperatorFailure.other("Nothing was found on the web.")) { try await gemini.model().search("circuit breaker") }
    }

    // MARK: - Beforehand

    @Test func opensTheConnectionAndAsksForNothing() async throws {
        let (opened, continuation) = AsyncStream<URLRequest>.makeStream()
        let model = GeminiOperatorModel(
            model: "gemini-helium", key: { "k" }, pause: .zero, lines: { _ in fatalError("Nothing is asked yet") },
            connect: { continuation.yield($0) })
        await model.prepare(request([.user("[current screen]", picture: Data([1]))]))
        var requests = opened.makeAsyncIterator()
        let request = try #require(await requests.next())
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.url?.path().hasSuffix("/models/gemini-helium") == true)
    }
}
