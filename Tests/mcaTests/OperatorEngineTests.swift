import Foundation
import MCACore
import MCAReasoning
import Testing

@testable import mca

@MainActor
@Suite("Which model operates")
struct OperatorEngineTests {
    private func engine(keys: [String], vision: [ModelRef]? = nil) -> OperatorEngine? {
        var policy = RoutingPolicy.default
        if let vision {
            policy.routes[.vision] = vision[0]
            policy.fallbacks[.vision] = Array(vision.dropFirst())
        }
        // The keychain belongs to the whole machine, and so would the result.
        let credentials = CredentialStore(
            overrides: Dictionary(uniqueKeysWithValues: keys.map { ($0, "key") }), environment: [:],
            secrets: SecretStore(namespace: "com.buddypia.mca.tests.never-written"))
        return OperatorEngine.available(from: ModelRouter(policy: policy, credentials: credentials), credentials: credentials)
    }

    @Test func geminiGoesFirst() {
        let engine = engine(keys: ["gemini", "anthropic", "openai-compatible"])
        #expect(engine?.model is GeminiOperatorModel)
        #expect(engine?.provider == "Google Gemini")
        #expect(engine?.billing?.host() == "aistudio.google.com")
    }

    /// Claude comes before it on the route, and has no client made for this.
    @Test func openAIStandsIn() {
        let engine = engine(keys: ["anthropic", "openai-compatible"])
        #expect(engine?.model is OpenAIResponsesSocket)
        #expect(engine?.provider == "OpenAI")
    }

    @Test func anyOtherModelThatSeesIsBetterThanNone() {
        #expect(engine(keys: ["anthropic"])?.provider == "Anthropic")
        #expect(engine(keys: []) == nil)
    }

    /// Somebody with both keys chooses in the configuration.
    @Test func theRouteDecides() {
        let engine = engine(keys: ["gemini", "openai-compatible"], vision: [
            ModelRef(provider: "openai-compatible", model: "gpt-6-sol"), ModelRef(provider: "gemini", model: "gemini-helium"),
        ])
        #expect(engine?.model is OpenAIResponsesSocket)
    }

    /// Its client speaks to Gemini 3 and later. The model still operates, the general way.
    @Test func anOldGeminiGoesTheGeneralWay() {
        // Not to OpenAI, which is further down the route.
        let engine = engine(keys: ["gemini", "openai-compatible"], vision: [
            ModelRef(provider: "gemini", model: "gemini-2.5-flash-lite"), ModelRef(provider: "openai-compatible", model: "gpt-6-sol"),
        ])
        #expect(engine?.model is RoutedOperatorModel)
        #expect(engine?.provider == "Google Gemini")
    }

    @Test func aKeyForTheCommandLineSaysWhoseItIs() {
        #expect(OperatorEngine.forCommand(key: "sk-ant-test") == nil)
        #expect(OperatorEngine.forCommand(key: "sk-test")?.model is OpenAIResponsesSocket)
        #expect(OperatorEngine.forCommand(key: "AIzaTest")?.model is GeminiOperatorModel)
    }

    @Test func attachesDecisionClientOnlyForGemini() {
        #expect(engine(keys: ["gemini"])?.decisionClient is GeminiDecisionClient)
        #expect(engine(keys: ["openai-compatible"])?.decisionClient == nil)
        #expect(engine(keys: ["anthropic"])?.decisionClient == nil)
        #expect(engine(keys: ["gemini", "openai-compatible"], vision: [
            ModelRef(provider: "openai-compatible", model: "gpt-6-sol"),
            ModelRef(provider: "gemini", model: "gemini-helium"),
        ])?.decisionClient == nil)
        #expect(engine(keys: ["gemini"], vision: [
            ModelRef(provider: "gemini", model: "gemini-2.5-flash-lite"),
        ])?.decisionClient is GeminiDecisionClient)
        #expect(SystemOneBackend.geminiDecisionClient(apiKey: "key", environment: ["MCA_SYSTEM_ONE": "offline"]) == nil)
    }
}
