import Foundation
import Testing
@testable import MCAReasoning

@Suite struct ServerEventTests {
    private func decode(_ json: String) -> (lane: String?, decoded: ServerEvent.Decoded) {
        ServerEvent.decode(Data(json.utf8))
    }

    @Test func theEventsAnAnswerIsMadeOf() {
        let created = decode(#"{"type":"response.created","stream_id":"lane-1","response":{"id":"r1"}}"#)
        #expect(created.lane == "lane-1")
        #expect(created.decoded == .event(.created(id: "r1")))
        #expect(decode(#"{"type":"response.output_text.delta","delta":"Hi"}"#).decoded == .event(.text("Hi")))
        #expect(decode(#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c","name":"wait","arguments":"{\"seconds\":1}"}}"#).decoded
            == .event(.toolCall(ToolCall(id: "c", name: "wait", arguments: Data(#"{"seconds":1}"#.utf8)))))
    }

    @Test(arguments: ["response.completed", "response.incomplete"])
    func bothEndingsCarryTheUsage(type: String) {
        let json = """
            {"type":"\(type)","response":{"usage":{"input_tokens":10,"input_tokens_details":{"cached_tokens":4},
            "output_tokens":3,"output_tokens_details":{"reasoning_tokens":1}}}}
            """
        #expect(decode(json).decoded == .event(.completed(
            TokenUsage(inputTokens: 10, cachedInputTokens: 4, outputTokens: 3, reasoningTokens: 1))))
    }

    @Test func errorsInBothShapes() {
        #expect(decode(#"{"type":"error","error":{"code":"insufficient_quota","message":"m"}}"#).decoded
            == .error(ServerError(code: "insufficient_quota", message: "m")))
        #expect(decode(#"{"type":"response.failed","response":{"error":{"code":"server_error","message":"m"}}}"#).decoded
            == .error(ServerError(code: "server_error", message: "m")))
    }

    @Test(arguments: [
        "nonsense", "[]", "{}", #"{"type":"response.in_progress"}"#, #"{"type":"response.created"}"#,
        #"{"type":"response.output_item.done","item":{"type":"message"}}"#,
    ])
    func everythingElseIsIgnored(json: String) {
        #expect(decode(json).decoded == .irrelevant)
    }
}
