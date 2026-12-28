import CoreGraphics
import Foundation
import MCACore
@testable import MCAReasoning
import Testing

private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URLRequest] = []
    func append(_ item: URLRequest) { lock.withLock { items.append(item) } }
    var all: [URLRequest] { lock.withLock { items } }
}

private func http(_ status: Int, _ body: String) -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: GeminiDecisionClient.endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

private func request(images: [String]? = nil) -> TypeSafeClient.EvaluationRequest {
    .init(
        state: .dictionary(["user_goal": .string("保存を押して")]),
        questions: ["action_type": .init(type: "choice", instructions: "Which?", criteria: ["click": "Click", "none": "Nothing"])],
        images: images)
}

/// What the API sent on 2026-12-28, with the numbers shortened. It names no model.
private let answer = #"""
{"answers":{"action_type":{"type":"choice","choice":"click","confidence":0.93,"probabilities":{"click":0.93,"none":0.07}},
"is_completed":{"type":"noul","noul":0.004,"confidence":0.996}},
"usage":{"total_tokens":72,"total_input_tokens":72,"input_tokens_by_modality":[{"modality":"text","tokens":72}],"total_output_tokens":0}}
"""#

@Suite("Gemini Decisions client")
struct GeminiDecisionClientTests {
    private let empty = SecretStore(namespace: "com.buddypia.mca.tests.never-written")

    @Test("posts the state as JSON text to gemini-decision-2 and reads the answers")
    func postsAndReads() async throws {
        let sent = Sent()
        let client = GeminiDecisionClient(apiKey: "k") { sent.append($0); return http(200, answer) }
        let response = try await client.evaluate(request: request())
        #expect(response.model == "gemini-decision-2")
        #expect(response.answers["action_type"]?.choice == "click")
        #expect(response.answers["action_type"]?.confidence == 0.93)
        #expect(response.answers["is_completed"]?.noul == 0.004)
        #expect(response.usage?.inputTokens == 72)

        let r = try #require(sent.all.first)
        #expect(r.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/decisions")
        #expect(r.value(forHTTPHeaderField: "x-goog-api-key") == "k")
        let body = try #require(JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any])
        // The engine asks for Jev by name; that name must not reach Google.
        #expect(body["model"] as? String == "gemini-decision-2")
        #expect(Set(body.keys) == ["model", "input", "questions"])
        #expect(body["input"] as? [[String: String]] == [["type": "text", "text": #"{"user_goal":"保存を押して"}"#]])
        let question = try #require((body["questions"] as? [String: [String: Any]])?["action_type"])
        #expect(question["criteria"] as? [String: String] == ["click": "Click", "none": "Nothing"])
    }

    @Test("a screenshot goes in as an image block, without the data URL around it")
    func sendsScreenshot() throws {
        let data = try GeminiDecisionClient.body(for: request(images: ["data:image/jpeg;base64,AAAA", "not a data URL"]))
        let input = try #require((JSONSerialization.jsonObject(with: data) as? [String: Any])?["input"] as? [[String: String]])
        #expect(input.count == 2)
        #expect(input.first == ["type": "image", "mime_type": "image/jpeg", "data": "AAAA"])
        #expect(input.last?["type"] == "text")
    }

    @Test("a refusal carries Google's message; an unreadable answer and a missing key are errors")
    func failures() async {
        func error(_ client: GeminiDecisionClient) async -> String {
            do { _ = try await client.evaluate(request: request()); return "no error" } catch { return error.localizedDescription }
        }
        let refused = await error(.init(apiKey: "k") { _ in http(400, #"{"error":{"code":"safety","message":"Blocked."}}"#) })
        #expect(refused == "Gemini Decisions returned HTTP 400: Blocked.")
        let odd = await error(.init(apiKey: "k") { _ in http(200, #"{"answers":[]}"#) })
        #expect(odd.contains("could not be read"))

        let sent = Sent()
        let keyless = await error(.init(apiKey: "") { sent.append($0); return http(200, answer) })
        #expect(keyless.contains("No Gemini API key"))
        #expect(sent.all.isEmpty)
    }

    @Test("a refused call leaves the engine on its own rules")
    func engineFallsBack() async throws {
        let engine = TypeSafeDecisionEngine(client: GeminiDecisionClient(apiKey: "k") { _ in http(429, "{}") })
        let button = UIElementCandidate(
            id: "elem_1", role: "AXButton", label: "Save", value: nil,
            bounds: CGRect(x: 10, y: 10, width: 80, height: 30), isActionable: true)
        let decision = try await engine.decideNextAction(goal: "Click Save", candidates: [button])
        #expect(decision.targetElementId == "elem_1")
        #expect(decision.reasoning?.contains("offline fallback") == true)
    }

    @Test("a Gemini key decides before a TypeSafe one, and MCA_SYSTEM_ONE still picks either")
    func backendOrder() {
        let both = ["GEMINI_API_KEY": "g", "TYPESAFE_API_KEY": "t"]
        #expect(SystemOneBackend.resolve(environment: both, secrets: empty) is GeminiDecisionClient)
        #expect(SystemOneBackend.resolve(environment: ["TYPESAFE_API_KEY": "t"], secrets: empty) is TypeSafeClient)
        #expect(SystemOneBackend.resolve(
            environment: both.merging(["MCA_SYSTEM_ONE": "typesafe"]) { $1 }, secrets: empty) is TypeSafeClient)
        for name in ["gemini", "gemini-decision-2"] {
            #expect(SystemOneBackend.resolve(environment: ["MCA_SYSTEM_ONE": name], secrets: empty) is GeminiDecisionClient)
        }
        // A local model the user pointed the app at keeps the decisions on this Mac.
        #expect(SystemOneBackend.resolve(
            environment: both.merging(["MCA_EMBEDDING_GEMMA_URL": "http://127.0.0.1:8765/v1/evaluate"]) { $1 },
            secrets: empty) is EmbeddingGemmaClient)
    }

    @Test("liveDecisionClient and geminiDecisionClient honor keys and MCA_SYSTEM_ONE=offline")
    func decisionClientHelpers() {
        #expect(SystemOneBackend.liveDecisionClient(environment: ["GEMINI_API_KEY": "g"], secrets: empty) is GeminiDecisionClient)
        #expect(SystemOneBackend.liveDecisionClient(environment: ["TYPESAFE_API_KEY": "t"], secrets: empty) is TypeSafeClient)
        #expect(SystemOneBackend.liveDecisionClient(
            environment: ["MCA_EMBEDDING_GEMMA_URL": "http://127.0.0.1:8765/v1/evaluate"], secrets: empty) is EmbeddingGemmaClient)
        #expect(SystemOneBackend.liveDecisionClient(
            environment: ["MCA_SYSTEM_ONE": "local"], secrets: empty) is EmbeddingGemmaClient)
        #expect(SystemOneBackend.liveDecisionClient(environment: [:], secrets: empty) == nil)
        #expect(SystemOneBackend.liveDecisionClient(
            environment: ["MCA_SYSTEM_ONE": "gemini"], secrets: empty) == nil)
        #expect(SystemOneBackend.liveDecisionClient(
            environment: ["MCA_SYSTEM_ONE": "typesafe"], secrets: empty) == nil)
        #expect(SystemOneBackend.liveDecisionClient(
            environment: ["GEMINI_API_KEY": "g", "MCA_SYSTEM_ONE": "offline"], secrets: empty) == nil)
        // Unknown MCA_SYSTEM_ONE values fail closed across resolve, liveDecisionClient, and geminiDecisionClient.
        #expect(SystemOneBackend.resolve(
            environment: ["GEMINI_API_KEY": "g", "MCA_SYSTEM_ONE": "foo"], secrets: empty) is SystemOneBackend.Offline)
        #expect(SystemOneBackend.liveDecisionClient(
            environment: ["GEMINI_API_KEY": "g", "MCA_SYSTEM_ONE": "foo"], secrets: empty) == nil)
        #expect(SystemOneBackend.geminiDecisionClient(
            apiKey: "g", environment: ["MCA_SYSTEM_ONE": "foo"]) == nil)

        #expect(SystemOneBackend.geminiDecisionClient(apiKey: "g", environment: [:]) is GeminiDecisionClient)
        #expect(SystemOneBackend.geminiDecisionClient(
            apiKey: "g", environment: ["MCA_SYSTEM_ONE": "gemini-decision-2"]) is GeminiDecisionClient)
        #expect(SystemOneBackend.geminiDecisionClient(apiKey: nil, environment: [:]) == nil)
        #expect(SystemOneBackend.geminiDecisionClient(apiKey: "", environment: [:]) == nil)
        #expect(SystemOneBackend.geminiDecisionClient(apiKey: "g", environment: ["MCA_SYSTEM_ONE": "offline"]) == nil)
        #expect(SystemOneBackend.geminiDecisionClient(apiKey: "g", environment: ["MCA_SYSTEM_ONE": "typesafe"]) == nil)
        #expect(SystemOneBackend.geminiDecisionClient(apiKey: "g", environment: ["MCA_SYSTEM_ONE": "local"]) == nil)
        #expect(SystemOneBackend.geminiDecisionClient(
            apiKey: "g",
            environment: ["MCA_EMBEDDING_GEMMA_URL": "http://127.0.0.1:8765/v1/evaluate"]) == nil)
        // Empty/whitespace MCA_EMBEDDING_GEMMA_URL is treated as unset everywhere and does not shadow EG2_URL.
        #expect(!EmbeddingGemmaClient(environment: ["MCA_EMBEDDING_GEMMA_URL": ""]).isConfigured)
        #expect(EmbeddingGemmaClient(environment: [
            "MCA_EMBEDDING_GEMMA_URL": "   ",
            "EG2_URL": "http://127.0.0.1:41234",
        ]).endpoint == URL(string: "http://127.0.0.1:41234/v1/evaluate"))
        #expect(EmbeddingGemmaClient(environment: ["MCA_SYSTEM_ONE": " embeddinggemma "]).isConfigured)
        #expect(SystemOneBackend.geminiDecisionClient(
            apiKey: "g",
            environment: ["MCA_EMBEDDING_GEMMA_URL": ""]) is GeminiDecisionClient)
        #expect(SystemOneBackend.geminiDecisionClient(
            apiKey: "g",
            environment: [
                "MCA_EMBEDDING_GEMMA_URL": "http://127.0.0.1:8765/v1/evaluate",
                "MCA_SYSTEM_ONE": "gemini",
            ]) is GeminiDecisionClient)
    }
}
