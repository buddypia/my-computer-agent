import Foundation
import Testing
@testable import MCACore
@testable import MCAReasoning
@testable import MCASensing

/// A scripted browser: fixed outlines per "page", records every action, and
/// can be told to fail an action once (for the self-heal path).
actor FakeBrowserDriver: BrowserDriving {
    nonisolated let kind: BrowserDriverKind

    var outlines: [String]
    var refsPerOutline: [[String: BrowserElementRef]]
    var snapshotIndex = 0
    var performed: [BrowserAction] = []
    var failNextPerform: (any Error)?
    var url = "https://example.test/"
    var connectError: BrowserError?
    var pageTitle = "Fake"
    var titleDuringRead: String?
    var listedTabs: [BrowserTab]?
    var switchedTabIDs: [String] = []
    var navigatedURLs: [String] = []
    var openedTabURLs: [String] = []
    func setTabs(_ tabs: [BrowserTab]) { listedTabs = tabs }
    func scope(to window: PinnedWindow) async throws {}
    func changeTitleDuringRead(to title: String) { titleDuringRead = title }

    init(
        outlines: [String], refs: [[String: BrowserElementRef]], connectError: BrowserError? = nil,
        kind: BrowserDriverKind = .devtools
    ) {
        self.kind = kind
        self.outlines = outlines
        self.refsPerOutline = refs
        self.connectError = connectError
    }

    func setFailNextPerform(_ error: BrowserError) { failNextPerform = error }
    func setFailure(_ error: any Error) { failNextPerform = error }

    func connect() async throws { if let connectError { throw connectError } }
    func describeConnection() async -> String { "fake" }

    func snapshot(options: BrowserSnapshotOptions) async throws -> BrowserSnapshot {
        let observedTitle = pageTitle
        if let titleDuringRead { pageTitle = titleDuringRead }
        let index = min(snapshotIndex, outlines.count - 1)
        snapshotIndex += 1
        return BrowserSnapshot(driver: .devtools, url: url, title: observedTitle,
                               outline: AccessibilityOutline.trim(outlines[index], options: options),
                               refs: refsPerOutline[index])
    }

    func perform(_ action: BrowserAction, ref: BrowserElementRef?, target: BrowserElementRef?) async throws -> String {
        if let failNextPerform {
            self.failNextPerform = nil
            throw failNextPerform
        }
        performed.append(action)
        return "did \(action.method.rawValue) on \(ref?.id ?? "page") \(action.arguments)"
    }

    func navigate(to url: String, waitUntil: BrowserLoadState) async throws { navigatedURLs.append(url); self.url = url }
    func goBack() async throws -> Bool { false }
    func goForward() async throws -> Bool { false }
    func reload() async throws {}
    func wait(for condition: BrowserWaitCondition, timeout: TimeInterval) async throws {}
    func currentPage() async throws -> (url: String, title: String) { (url, pageTitle) }
    func pageText() async throws -> String {
        if let titleDuringRead { pageTitle = titleDuringRead }
        return "fake text"
    }
    func screenshotPNG() async throws -> Data { Data([0x89, 0x50]) }
    func tabs() async throws -> [BrowserTab] { listedTabs ?? [BrowserTab(id: "t1", url: url, title: "Fake", isActive: true)] }
    func openTab(url: String) async throws -> BrowserTab { openedTabURLs.append(url); return BrowserTab(id: "t2", url: url, title: "", isActive: true) }
    func switchTab(id: String) async throws { switchedTabIDs.append(id) }
    func closeTab(id: String) async throws {}
    func evaluate(_ expression: String) async throws -> String { "evaluated: \(expression)" }
}

private func ref(_ id: String, _ role: String, _ name: String) -> BrowserElementRef {
    BrowserElementRef(id: id, role: role, name: name, backendNodeID: Int(id.split(separator: "-").last!))
}

private let loginOutline = """
    [0-1] RootWebArea: Login
      [0-10] textbox: Email
      [0-11] textbox: Password
      [0-12] button: Sign in
      [0-13] combobox: Country
    """
private let loginRefs: [String: BrowserElementRef] = [
    "0-1": ref("0-1", "RootWebArea", "Login"),
    "0-10": ref("0-10", "textbox", "Email"),
    "0-11": ref("0-11", "textbox", "Password"),
    "0-12": ref("0-12", "button", "Sign in"),
    "0-13": ref("0-13", "combobox", "Country"),
]
private let openDropdownOutline = loginOutline + "\n    [0-20] option: Japan\n    [0-21] option: Korea"
private let openDropdownRefs = loginRefs.merging([
    "0-20": ref("0-20", "option", "Japan"),
    "0-21": ref("0-21", "option", "Korea"),
]) { $1 }

/// Canned model: answers by matching a substring of the user prompt.
private func cannedInference(_ answers: [(contains: String, reply: String)], record: CallRecorder? = nil) -> BrowserInference {
    BrowserInference { system, user, schema in
        record?.append(user)
        for answer in answers where user.contains(answer.contains) { return answer.reply }
        return #"{"action": null, "twoStep": false}"#
    }
}

final class CallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var prompts: [String] = []
    func append(_ prompt: String) { lock.lock(); prompts.append(prompt); lock.unlock() }
}

@Suite("Browser tools — definitions")
struct BrowserToolDefinitionTests {
    @Test("every tool has a name, description and an object schema")
    func definitions() throws {
        let session = BrowserSession(drivers: [], inference: nil)
        let tools = BrowserToolkit.tools(session: session)
        #expect(tools.count == 10)
        var names = Set<String>()
        for tool in tools {
            let definition = tool.definition
            #expect(definition.name.hasPrefix("browser_"))
            #expect(!definition.description.isEmpty)
            let schema = try JSONSerialization.jsonObject(with: definition.parameters) as? [String: Any]
            #expect(schema?["type"] as? String == "object")
            names.insert(definition.name)
        }
        #expect(names.isSuperset(of: ["browser_navigate", "browser_snapshot", "browser_element", "browser_act", "browser_observe", "browser_extract", "browser_read", "browser_tabs", "browser_wait", "browser_evaluate"]))
    }
}

@Suite("BrowserSession — refs and deterministic actions", ApprovedBrowserTestScope())
struct BrowserSessionTests {
    @Test("a ref from an older snapshot is rejected with a stale_ref error")
    func staleRef() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let session = BrowserSession(drivers: [driver], inference: nil)
        let element = BrowserElementTool(session: session)

        let before = try await element.invoke(arguments: Data(#"{"action":"click","ref":"0-12"}"#.utf8))
        #expect(before.hasPrefix("Error:"))
        #expect(before.contains("browser_snapshot"))

        _ = try await BrowserSnapshotTool(session: session).invoke(arguments: Data("{}".utf8))
        let after = try await element.invoke(arguments: Data(#"{"action":"click","ref":"[0-12]"}"#.utf8))
        #expect(after.contains("did click on 0-12"))
        let unknown = try await element.invoke(arguments: Data(#"{"action":"click","ref":"0-999"}"#.utf8))
        #expect(unknown.contains("Unknown ref '0-999'"))
    }

    @Test("snapshot output carries URL, title, and the outline")
    func snapshotFormat() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let session = BrowserSession(drivers: [driver], inference: nil)
        let text = try await BrowserSnapshotTool(session: session).invoke(arguments: Data(#"{"filter":"Sign in"}"#.utf8))
        #expect(text.hasPrefix("URL: https://example.test/"))
        #expect(text.contains("[0-12] button: Sign in"))
        #expect(!text.contains("[0-10] textbox: Email"))
    }

    @Test("variables are substituted into arguments, never into the ref")
    func variables() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let session = BrowserSession(drivers: [driver], inference: nil)
        _ = try await session.snapshot()
        let message = try await BrowserElementTool(session: session).invoke(arguments: Data(
            #"{"action":"fill","ref":"0-11","value":"%password%","variables":{"password":"hunter2"}}"#.utf8))
        #expect(message.contains("[\"hunter2\"]"))
        let performed = await driver.performed
        #expect(performed.last?.arguments == ["hunter2"])
    }

    @Test("Unverifiable keyboard focus is refused; element actions demand a ref")
    func refRequirement() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let session = BrowserSession(drivers: [driver], inference: nil)
        let tool = BrowserElementTool(session: session)
        let press = try await tool.invoke(arguments: Data(#"{"action":"press","value":"Enter"}"#.utf8))
        #expect(press.hasPrefix("Error:"))
        #expect(await driver.performed.isEmpty)
        let click = try await tool.invoke(arguments: Data(#"{"action":"click"}"#.utf8))
        #expect(click.hasPrefix("Error: 'ref' is required"))
    }

    @Test("the first driver that connects wins; failures are reported together")
    func driverSelection() async throws {
        let broken = FakeBrowserDriver(outlines: [""], refs: [[:]], connectError: .notConnected("no devtools"))
        let working = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let session = BrowserSession(drivers: [broken, working], inference: nil)
        let driver = try await session.driver()
        #expect(driver.kind == working.kind)

        let none = BrowserSession(drivers: [broken], inference: nil)
        let result = try await BrowserReadTool(session: none).invoke(arguments: Data(#"{"what":"url"}"#.utf8))
        #expect(result.contains("no devtools"))
    }

    @Test("natural-language tools explain themselves when no model is configured")
    func noModel() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let session = BrowserSession(drivers: [driver], inference: nil)
        let result = try await BrowserActTool(session: session).invoke(arguments: Data(#"{"instruction":"click sign in"}"#.utf8))
        #expect(result.contains("browser_element"))
    }
}

@Suite("BrowserSession — observe / act / extract pipeline", ApprovedBrowserTestScope())
struct BrowserActPipelineTests {
    @Test("act: model picks an element, the action runs by ref")
    func actHappyPath() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let inference = cannedInference([
            ("click the sign in button", #"{"action": {"elementId": "0-12", "description": "Sign in button", "method": "click", "arguments": []}, "twoStep": false}"#),
        ])
        let session = BrowserSession(drivers: [driver], inference: inference)
        let outcome = try await session.act(instruction: "click the sign in button")
        #expect(outcome.success)
        #expect(outcome.actions.map(\.elementID) == ["0-12"])
        #expect(await driver.performed.map(\.method) == [.click])
    }

    @Test("act: variables are named to the model but only substituted at execution")
    func actVariables() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let recorder = CallRecorder()
        let inference = cannedInference([
            ("type the password", #"{"action": {"elementId": "0-11", "description": "Password", "method": "fill", "arguments": ["%password%"]}, "twoStep": false}"#),
        ], record: recorder)
        let session = BrowserSession(drivers: [driver], inference: inference)
        let outcome = try await session.act(instruction: "type the password", variables: ["password": "s3cret"])
        #expect(outcome.success)
        #expect(await driver.performed.last?.arguments == ["s3cret"])
        #expect(recorder.prompts.first?.contains("%password%") == true)
        #expect(recorder.prompts.first?.contains("s3cret") == false)
    }

    @Test("act: a failing action triggers a re-snapshot and a second inference (self-heal)")
    func selfHeal() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline, loginOutline], refs: [loginRefs, loginRefs])
        await driver.setFailNextPerform(.elementNotInteractable("covered by overlay"))
        let recorder = CallRecorder()
        let inference = cannedInference([
            ("click the sign in button", #"{"action": {"elementId": "0-12", "description": "Sign in", "method": "click", "arguments": []}, "twoStep": false}"#),
            ("click Sign in", #"{"action": {"elementId": "0-12", "description": "Sign in", "method": "click", "arguments": []}, "twoStep": false}"#),
        ], record: recorder)
        let session = BrowserSession(drivers: [driver], inference: inference)
        let outcome = try await session.act(instruction: "click the sign in button")
        #expect(outcome.success)
        #expect(outcome.selfHealed)
        #expect(recorder.prompts.count == 2)
        #expect(await driver.performed.count == 1)
    }

    @Test("act: a failure that may already have reached the page is reported, not retried",
          arguments: [0, 1, 2])
    func noSelfHealAfterPossibleDelivery(_ variant: Int) async throws {
        let failures: [(any Error, String)] = [
            (BrowserError.deliveryUncertain("Sign in: the app did not respond in time"), "click"),
            (EventSynthesizer.SynthesizerError.partialInput(sent: 3, total: 6, reason: "Input target changed."), "click"),
            (EventSynthesizer.SynthesizerError.targetChanged, "dragAndDrop"),
        ]
        let (failure, method) = failures[variant]
        let driver = FakeBrowserDriver(outlines: [loginOutline, loginOutline], refs: [loginRefs, loginRefs])
        await driver.setFailure(failure)
        let recorder = CallRecorder()
        let args = method == "dragAndDrop" ? #"["0-13"]"# : "[]"
        let reply = #"{"action": {"elementId": "0-12", "description": "Sign in", "method": "\#(method)", "arguments": \#(args)}, "twoStep": false}"#
        let inference = cannedInference([("sign in", reply), ("Sign in", reply)], record: recorder)
        let session = BrowserSession(drivers: [driver], inference: inference)
        await #expect(throws: (any Error).self) {
            _ = try await session.act(instruction: "do sign in")
        }
        #expect(recorder.prompts.count == 1)
        #expect(await driver.performed.isEmpty)
    }

    @Test("act: twoStep shows the model only the diff and performs the second action")
    func twoStep() async throws {
        let driver = FakeBrowserDriver(
            outlines: [loginOutline, loginOutline, openDropdownOutline, openDropdownOutline],
            refs: [loginRefs, loginRefs, openDropdownRefs, openDropdownRefs])
        let recorder = CallRecorder()
        let inference = cannedInference([
            ("step 1 of 2", #"{"action": {"elementId": "0-20", "description": "Japan option", "method": "click", "arguments": []}, "twoStep": false}"#),
            ("select Japan", #"{"action": {"elementId": "0-13", "description": "Country dropdown", "method": "click", "arguments": []}, "twoStep": true}"#),
        ], record: recorder)
        let session = BrowserSession(drivers: [driver], inference: inference)
        let outcome = try await session.act(instruction: "select Japan from the country dropdown")
        #expect(outcome.success)
        #expect(outcome.actions.map(\.elementID) == ["0-13", "0-20"])
        // The second prompt must be the diff, not the whole page.
        let second = try #require(recorder.prompts.last)
        #expect(second.contains("[0-20] option: Japan"))
        #expect(!second.contains("[0-10] textbox: Email"))
    }

    @Test("act: no matching element is reported, not thrown")
    func noElement() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let session = BrowserSession(drivers: [driver], inference: cannedInference([]))
        let outcome = try await session.act(instruction: "click the unicorn")
        #expect(!outcome.success)
        #expect(outcome.message.contains("No element"))
    }

    @Test("observe: invented ids are filtered out; bare ids are assumed main-frame")
    func observe() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let inference = cannedInference([
            ("Accessibility Tree", #"{"elements": [{"elementId": "12", "description": "Sign in", "method": "click", "arguments": []}, {"elementId": "0-999", "description": "ghost", "method": "click", "arguments": []}]}"#),
        ])
        let session = BrowserSession(drivers: [driver], inference: inference)
        let elements = try await session.observe(instruction: "buttons")
        #expect(elements.map(\.elementID) == ["0-12"])
    }

    @Test("observe and act accept OCR fallback element IDs (ocr-1, [ocr-2])")
    func ocrFallbackElementIDs() async throws {
        let ocrOutline = """
            [ocr-1] text: "Search"
            [ocr-2] text: "Submit"
            """
        let ocrRefs: [String: BrowserElementRef] = [
            "ocr-1": BrowserElementRef(id: "ocr-1", role: "text", name: "Search", bounds: CGRect(x: 10, y: 10, width: 100, height: 24)),
            "ocr-2": BrowserElementRef(id: "ocr-2", role: "text", name: "Submit", bounds: CGRect(x: 120, y: 10, width: 80, height: 24)),
        ]
        let driver = FakeBrowserDriver(outlines: [ocrOutline, ocrOutline], refs: [ocrRefs, ocrRefs])
        let inference = cannedInference([
            ("instruction: Find buttons", #"{"elements": [{"elementId": "[ocr-2]", "description": "Submit button", "method": "click", "arguments": []}]}"#),
            ("Find the most relevant element to perform an action on given the following action: click Submit",
             #"{"action": {"elementId": "ocr-2", "description": "Submit", "method": "click", "arguments": []}, "twoStep": false}"#),
        ])
        let session = BrowserSession(drivers: [driver], inference: inference)
        let observed = try await session.observe(instruction: "Find buttons")
        #expect(observed.map(\.elementID) == ["ocr-2"])

        let outcome = try await session.act(instruction: "click Submit")
        #expect(outcome.success)
        #expect(await driver.performed == [BrowserAction(method: .click, elementID: "ocr-2", description: "Submit", arguments: [])])
    }

    @Test("extract: returns pretty JSON of the model's object")
    func extract() async throws {
        let driver = FakeBrowserDriver(outlines: [loginOutline], refs: [loginRefs])
        let inference = cannedInference([("Instruction: title", "```json\n{\"title\": \"Login\"}\n```")])
        let session = BrowserSession(drivers: [driver], inference: inference)
        let text = try await BrowserExtractTool(session: session).invoke(arguments: Data(#"{"instruction":"title"}"#.utf8))
        #expect(text.contains("\"title\" : \"Login\""))
    }
}

@Suite("BrowserInference parsing")
struct BrowserInferenceParsingTests {
    @Test("JSON is found inside prose and code fences")
    func parseObject() {
        #expect(BrowserInference.parseObject("Sure: {\"a\": 1}")?["a"] as? Int == 1)
        #expect(BrowserInference.parseObject("```json\n{\"a\": 2}\n```")?["a"] as? Int == 2)
        #expect(BrowserInference.parseObject("nothing here") == nil)
    }

    @Test("lenient method names map onto the enum")
    func lenientMethods() {
        #expect(BrowserActionMethod.lenient("double_click") == .doubleClick)
        #expect(BrowserActionMethod.lenient("scroll") == .scrollTo)
        #expect(BrowserActionMethod.lenient("selectOption") == .selectOptionFromDropdown)
        #expect(BrowserActionMethod.lenient("teleport") == nil)
    }

    @Test("ref normalisation accepts the spellings models produce")
    func normalizeRef() {
        #expect(BrowserSession.normalizeRef("@0-5") == "0-5")
        #expect(BrowserSession.normalizeRef("[0-5]") == "0-5")
        #expect(BrowserSession.normalizeRef("ref=0-5") == "0-5")
        #expect(BrowserSession.normalizeRef(" 0-5 ") == "0-5")
    }

    @Test("act and tool schemas use the Gemini-compatible subset (no $ref, no additionalProperties)")
    func schemaCompatibility() throws {
        var schemas = [
            BrowserInference.actSchema,
            BrowserInference.observationSchema,
            BrowserInference.freeformExtractSchema,
        ]
        let tools = BrowserToolkit.tools(session: BrowserSession(drivers: [], inference: nil))
        for tool in tools {
            schemas.append(tool.definition.parameters)
        }
        for schema in schemas {
            let text = String(decoding: schema, as: UTF8.self)
            #expect(!text.contains("$ref"))
            #expect(!text.contains("additionalProperties"))
            #expect(try JSONSerialization.jsonObject(with: schema) is [String: Any])
        }
    }
}

@Suite("BrowserInference System One cascade")
struct BrowserInferenceDecisionCascadeTests {
    private struct MockDecision: TypeSafeEvaluating {
        var handler: @Sendable (TypeSafeClient.EvaluationRequest) async throws -> TypeSafeClient.EvaluationResponse
        func evaluate(request: TypeSafeClient.EvaluationRequest) async throws -> TypeSafeClient.EvaluationResponse {
            try await handler(request)
        }
    }

    private func answer(
        element: String, elementConf: Float = 0.95,
        method: String, methodConf: Float = 0.95,
        twoStep: Float = 0.0,
        pressKey: String = "other_or_none", pressConf: Float = 0.90,
        textSpan: String? = nil, textSpanConf: Float = 0.90
    ) -> TypeSafeClient.EvaluationResponse {
        var answers: [String: TypeSafeClient.AnswerPayload] = [
            "element_id": .init(type: "choice", choice: element, confidence: elementConf),
            "method": .init(type: "choice", choice: method, confidence: methodConf),
            "two_step": .init(type: "noul", noul: twoStep),
            "press_key": .init(type: "choice", choice: pressKey, confidence: pressConf),
        ]
        if let textSpan {
            answers["text_span"] = .init(type: "choice", choice: textSpan, confidence: textSpanConf)
        }
        return .init(model: "gemini-decision-2", answers: answers)
    }

    @Test("resolves click, rightClick, press, scrollTo, fill, variable fill, and twoStep without calling LLM")
    func resolvesDirectly() async throws {
        let llmCalls = CallRecorder()
        let cases: [(instruction: String, response: TypeSafeClient.EvaluationResponse, expected: BrowserAction, twoStep: Bool)] = [
            ("Click Sign in",
             answer(element: "0-12", method: "click"),
             BrowserAction(method: .click, elementID: "0-12", description: "button: Sign in", arguments: []),
             false),
            ("Right click Sign in",
             answer(element: "0-12", method: "rightClick"),
             BrowserAction(method: .click, elementID: "0-12", description: "button: Sign in", arguments: ["right"]),
             false),
            ("Press Enter on Email",
             answer(element: "0-10", method: "press", pressKey: "Enter"),
             BrowserAction(method: .press, elementID: "0-10", description: "textbox: Email", arguments: ["Enter"]),
             false),
            ("Scroll halfway down",
             answer(element: "0-1", method: "scrollTo"),
             BrowserAction(method: .scrollTo, elementID: "0-1", description: "RootWebArea: Login", arguments: ["50%"]),
             false),
            ("Fill email with \"alice@example.com\"",
             answer(element: "0-10", method: "fill"),
             BrowserAction(method: .fill, elementID: "0-10", description: "textbox: Email", arguments: ["alice@example.com"]),
             false),
            ("Fill password with %password%",
             answer(element: "0-11", method: "fill"),
             BrowserAction(method: .fill, elementID: "0-11", description: "textbox: Password", arguments: ["%password%"]),
             false),
            ("Select Japan from Country dropdown",
             answer(element: "0-13", method: "click", twoStep: 0.85),
             BrowserAction(method: .click, elementID: "0-13", description: "combobox: Country", arguments: []),
             true),
        ]

        for testCase in cases {
            let inference = BrowserInference(decisionClient: MockDecision { _ in testCase.response }) { _, user, _ in
                llmCalls.append(user)
                return #"{"action": null, "twoStep": false}"#
            }
            let decision = try await inference.act(instruction: testCase.instruction, outline: loginOutline)
            #expect(decision.action == testCase.expected, "instruction: \(testCase.instruction)")
            #expect(decision.twoStep == testCase.twoStep, "twoStep for: \(testCase.instruction)")
        }
        #expect(llmCalls.prompts.isEmpty)
    }

    @Test("high-confidence none on a complete outline returns nil action without calling LLM")
    func confidentNone() async throws {
        let llmCalls = CallRecorder()
        let inference = BrowserInference(decisionClient: MockDecision { _ in
            answer(element: "none", elementConf: 0.92, method: "none", methodConf: 0.90)
        }) { _, user, _ in
            llmCalls.append(user)
            return #"{"action": null, "twoStep": false}"#
        }
        let decision = try await inference.act(instruction: "Click Checkout", outline: loginOutline)
        #expect(decision.action == nil)
        #expect(!decision.twoStep)
        #expect(llmCalls.prompts.isEmpty)
    }

    @Test("low confidence, dragAndDrop, missing fill text, and decision errors escalate to LLM")
    func escalatesToLLM() async throws {
        let reply = #"{"action":{"elementId":"0-12","description":"Sign in","method":"click","arguments":[]},"twoStep":false}"#
        let cases: [(instruction: String, client: MockDecision)] = [
            ("Click Sign in", MockDecision { _ in answer(element: "0-12", elementConf: 0.50, method: "click") }),
            ("Drag Email to Password", MockDecision { _ in answer(element: "0-10", method: "dragAndDrop") }),
            ("Fill Email", MockDecision { _ in answer(element: "0-10", method: "fill") }),
            ("Click Sign in", MockDecision { _ in throw LanguageModelError.transport("down") }),
            ("Click Checkout", MockDecision { _ in answer(element: "none", elementConf: 0.92, method: "none", methodConf: 0.50) }),
            ("Click Checkout", MockDecision { _ in answer(element: "0-12", elementConf: 0.95, method: "none", methodConf: 0.40) }),
            ("Click Sign in", MockDecision { _ in .init(model: "gemini-decision-2", answers: [
                "element_id": .init(type: "choice", choice: "0-12"),
                "method": .init(type: "choice", choice: "click", confidence: 0.95),
            ]) }),
        ]
        for testCase in cases {
            let llmCalls = CallRecorder()
            let inference = BrowserInference(decisionClient: testCase.client) { _, user, _ in
                llmCalls.append(user)
                return reply
            }
            let decision = try await inference.act(instruction: testCase.instruction, outline: loginOutline)
            #expect(decision.action?.elementID == "0-12", "instruction: \(testCase.instruction)")
            #expect(llmCalls.prompts.count == 1, "expected fallback LLM call for: \(testCase.instruction)")
        }

        // Truncated outline forces none to escalate to LLM.
        let truncatedCalls = CallRecorder()
        let truncatedOutline = loginOutline + "\n… 40 more lines omitted (use filter or max_depth to narrow)"
        let truncatedInference = BrowserInference(decisionClient: MockDecision { _ in
            answer(element: "none", elementConf: 0.99, method: "none", methodConf: 0.99)
        }) { _, user, _ in
            truncatedCalls.append(user)
            return reply
        }
        let truncatedDecision = try await truncatedInference.act(instruction: "Click Checkout", outline: truncatedOutline)
        #expect(truncatedDecision.action?.elementID == "0-12")
        #expect(truncatedCalls.prompts.count == 1)
    }

    @Test("guards twoStep, step 2 exclusion, mentionVariables spans, and scroll percent word boundaries")
    func cascadeEdgeCases() async throws {
        // Non-dropdown button suppresses high two_step probability.
        let buttonInference = BrowserInference(decisionClient: MockDecision { _ in
            answer(element: "0-12", method: "click", twoStep: 0.90)
        }) { _, _, _ in
            Issue.record("Unexpected LLM fallback")
            return #"{"action": null, "twoStep": false}"#
        }
        let buttonDecision = try await buttonInference.act(instruction: "Click Sign in", outline: loginOutline)
        #expect(buttonDecision.action?.elementID == "0-12")
        #expect(!buttonDecision.twoStep)

        // Step 2 excludes previous.elementID from element_id criteria and selects 0-20.
        final class RequestBox: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var last: TypeSafeClient.EvaluationRequest?
            func set(_ req: TypeSafeClient.EvaluationRequest) { lock.withLock { last = req } }
            var value: TypeSafeClient.EvaluationRequest? { lock.withLock { last } }
        }
        let box = RequestBox()
        let step2Outline = """
            [0-13] combobox: Country
            [0-20] option: Japan
            """
        let step2Inference = BrowserInference(decisionClient: MockDecision { req in
            box.set(req)
            return answer(element: "0-20", method: "click")
        }) { _, _, _ in
            Issue.record("Unexpected LLM fallback")
            return #"{"action": null, "twoStep": false}"#
        }
        let previous = BrowserAction(method: .click, elementID: "0-13", description: "combobox: Country", arguments: [])
        let step2Decision = try await step2Inference.act(
            instruction: "Select Japan from Country dropdown",
            outline: step2Outline,
            secondStepAfter: previous,
            originalInstruction: "Select Japan from Country dropdown")
        #expect(step2Decision.action?.elementID == "0-20")
        let elementCriteria = try #require(box.value?.questions["element_id"]?.criteria)
        #expect(elementCriteria["0-13"] == nil)
        #expect(elementCriteria["0-20"] != nil)

        // mentionVariables note does not pollute extractTextSpans with %variableNameHere%.
        let instructed = BrowserSession.mentionVariables(["password": "secret"], in: "Fill password with %password%")
        let spans = BrowserInference.extractTextSpans(from: instructed)
        #expect(spans == ["%password%"])
        #expect(!spans.contains("%variableNameHere%"))

        // extractScrollPercent avoids substring false positives and accepts word-boundary keywords.
        #expect(BrowserInference.extractScrollPercent(from: "Click send") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "Open desktop settings") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "Click stop") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "Review on behalf of team") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "View pending items") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to top") == "0%")
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to the end") == "100%")
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to bottom") == "100%")
        #expect(BrowserInference.extractScrollPercent(from: "Scroll halfway") == "50%")
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to 0.25") == "25%")
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to 80%") == "80%")
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to 1000%") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to 1000% or 50%") == "50%")
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to 250%") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to -50%") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "Scroll to 12.5%") == nil)
        #expect(BrowserInference.extractScrollPercent(from: "一番下までスクロール") == "100%")
        #expect(BrowserInference.extractScrollPercent(from: "一番上までスクロール") == "0%")
        #expect(BrowserInference.extractScrollPercent(from: "半分までスクロール") == "50%")
    }

    @Test("multi-span text_span, >48 candidates, step-2 empty/dropdown guards, and CancellationError")
    func cascadeAdditionalGuards() async throws {
        let fallbackReply = #"{"action":{"elementId":"0-12","description":"Sign in","method":"click","arguments":[]},"twoStep":false}"#

        // Multi-span text_span selects span_1 directly when confident; escalates when low confidence or none.
        let multiSpanCalls = CallRecorder()
        let multiSpanInference = BrowserInference(decisionClient: MockDecision { _ in
            answer(element: "0-10", method: "fill", textSpan: "span_1", textSpanConf: 0.90)
        }) { _, user, _ in
            multiSpanCalls.append(user)
            return fallbackReply
        }
        let multiDecision = try await multiSpanInference.act(
            instruction: #"Fill "Email" with "alice@example.com""#,
            outline: loginOutline)
        #expect(multiDecision.action?.method == .fill)
        #expect(multiDecision.action?.arguments == ["alice@example.com"])
        #expect(multiSpanCalls.prompts.isEmpty)

        for (spanChoice, conf) in [("span_1", Float(0.50)), ("none", Float(0.95))] {
            let calls = CallRecorder()
            let inf = BrowserInference(decisionClient: MockDecision { _ in
                answer(element: "0-10", method: "fill", textSpan: spanChoice, textSpanConf: conf)
            }) { _, user, _ in
                calls.append(user)
                return fallbackReply
            }
            let decided = try await inf.act(instruction: #"Fill "Email" with "alice@example.com""#, outline: loginOutline)
            #expect(decided.action?.elementID == "0-12")
            #expect(calls.prompts.count == 1)
        }

        // >48 candidates sets isComplete = false so high-confidence none escalates to LLM.
        let bigOutline = (0..<52).map { "[0-\($0)] button: Action \($0)" }.joined(separator: "\n")
        let bigCalls = CallRecorder()
        let bigInference = BrowserInference(decisionClient: MockDecision { _ in
            answer(element: "none", elementConf: 0.99, method: "none", methodConf: 0.99)
        }) { _, user, _ in
            bigCalls.append(user)
            return fallbackReply
        }
        let bigDecision = try await bigInference.act(instruction: "Click Missing", outline: bigOutline)
        #expect(bigDecision.action?.elementID == "0-12")
        #expect(bigCalls.prompts.count == 1)

        // Step 2 with only previous.elementID leaves filtered empty and escalates without calling decisionClient.
        let decisionCalls = CallRecorder()
        let emptyStep2Calls = CallRecorder()
        let previous = BrowserAction(method: .click, elementID: "0-13", description: "combobox: Country")
        let emptyStep2Inference = BrowserInference(decisionClient: MockDecision { _ in
            decisionCalls.append("called")
            return answer(element: "0-13", method: "click")
        }) { _, user, _ in
            emptyStep2Calls.append(user)
            return fallbackReply
        }
        let emptyStep2Decision = try await emptyStep2Inference.act(
            instruction: "Select Japan",
            outline: "[0-13] combobox: Country",
            secondStepAfter: previous,
            originalInstruction: "Select Japan")
        #expect(emptyStep2Decision.action?.elementID == "0-12")
        #expect(decisionCalls.prompts.isEmpty)
        #expect(emptyStep2Calls.prompts.count == 1)

        // Step 2 rejects selectOptionFromDropdown (omitted from step-2 methodCriteria) and escalates.
        let dropdownStep2Calls = CallRecorder()
        let dropdownStep2Inference = BrowserInference(decisionClient: MockDecision { _ in
            answer(element: "0-20", method: "selectOptionFromDropdown")
        }) { _, user, _ in
            dropdownStep2Calls.append(user)
            return fallbackReply
        }
        let dropdownStep2Decision = try await dropdownStep2Inference.act(
            instruction: #"Select "Japan""#,
            outline: "[0-13] combobox: Country\n[0-20] option: Japan",
            secondStepAfter: previous,
            originalInstruction: #"Select "Japan""#)
        #expect(dropdownStep2Decision.action?.elementID == "0-12")
        #expect(dropdownStep2Calls.prompts.count == 1)

        // CancellationError from decisionClient is rethrown without calling LLM.
        let cancelCalls = CallRecorder()
        let cancelInference = BrowserInference(decisionClient: MockDecision { _ in
            throw CancellationError()
        }) { _, user, _ in
            cancelCalls.append(user)
            return fallbackReply
        }
        await #expect(throws: CancellationError.self) {
            _ = try await cancelInference.act(instruction: "Click Sign in", outline: loginOutline)
        }
        #expect(cancelCalls.prompts.isEmpty)
    }

    @Test("BrowserToolkit.makeSession excludes GeminiDecisionClient when non-Gemini is primary")
    func makeSessionDecisionClientProviderGate() async {
        let gemini = GeminiDecisionClient(apiKey: "g")
        let credentials = CredentialStore(
            overrides: ["gemini": "g", "openai-compatible": "o"],
            environment: [:],
            secrets: SecretStore(namespace: "com.buddypia.mca.tests.never-written"))
        let settings = BrowserAutomationSettings()
        let nonGeminiRouter = ModelRouter(
            policy: RoutingPolicy(
                routes: [settings.inferenceTask: ModelRef(provider: "openai-compatible", model: "gpt-test")],
                fallbacks: [settings.inferenceTask: [ModelRef(provider: "gemini", model: "gemini-helium")]]
            ),
            credentials: credentials)
        let nonGeminiSession = BrowserToolkit.makeSession(
            router: nonGeminiRouter,
            settings: settings,
            privacy: AgentConfiguration(),
            decisionClient: gemini)
        #expect(await nonGeminiSession.inference?.decisionClient == nil)

        let geminiRouter = ModelRouter(
            policy: RoutingPolicy(
                routes: [settings.inferenceTask: ModelRef(provider: "gemini", model: "gemini-helium")]
            ),
            credentials: credentials)
        let geminiSession = BrowserToolkit.makeSession(
            router: geminiRouter,
            settings: settings,
            privacy: AgentConfiguration(),
            decisionClient: gemini)
        #expect(await geminiSession.inference?.decisionClient is GeminiDecisionClient)
    }
}
