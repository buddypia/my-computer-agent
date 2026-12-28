import Foundation
import MCACore
import OSLog

/// The three model calls made against a page outline: `observe` (find candidate
/// elements), `act` (choose one element and one method), `extract` (pull
/// structured data). Each returns parsed, validated output; the tools decide
/// what to do with it.
///
/// The model is reached through a closure rather than `ModelRouter` directly
/// so tests can substitute canned JSON.
public struct BrowserInference: Sendable {
    /// Runs one structured generation. `schema` is a JSON Schema the response
    /// must satisfy; providers that support guided generation enforce it,
    /// others get it in the prompt and are parsed leniently.
    public typealias Generate = @Sendable (_ system: String, _ user: String, _ schema: Data) async throws -> String

    private let log = Logger(subsystem: "com.buddypia.mca", category: "BrowserInference")
    private let generate: Generate
    let decisionClient: (any TypeSafeEvaluating)?
    /// Extra instructions from the user's configuration, appended as
    /// "Custom Instructions Provided by the User".
    public var userInstructions: String

    public init(
        userInstructions: String = "",
        decisionClient: (any TypeSafeEvaluating)? = nil,
        generate: @escaping Generate
    ) {
        self.userInstructions = userInstructions
        self.decisionClient = decisionClient
        self.generate = generate
    }

    /// Wires the inference to the app's router at the `.answer` tier, which
    /// is the cheapest tier that reliably follows a schema.
    public init(
        router: ModelRouter,
        task: AgentTask = .answer,
        userInstructions: String = "",
        decisionClient: (any TypeSafeEvaluating)? = nil
    ) {
        self.init(userInstructions: userInstructions, decisionClient: decisionClient) { system, user, schema in
            let response = try await router.run(
                task: task,
                transcript: [.instructions(system), .prompt(Prompt(text: user))],
                temperature: 0,
                responseSchema: schema)
            return response.text
        }
    }

    // MARK: - Results

    public struct ObservedElement: Sendable, Equatable {
        public var elementID: String
        public var description: String
        public var method: BrowserActionMethod
        public var arguments: [String]

        public var action: BrowserAction {
            BrowserAction(method: method, elementID: elementID, description: description, arguments: arguments)
        }
    }

    public struct ActDecision: Sendable, Equatable {
        /// Nil when the model found nothing matching — never a guess.
        public var action: BrowserAction?
        /// The model believes a second step is needed (a custom dropdown that
        /// must be opened before an option can be chosen).
        public var twoStep: Bool
    }

    // MARK: - observe

    public static let defaultObserveInstruction =
        "Find elements that can be used for any future actions in the page. These may be navigation links, related pages, section/subsection links, buttons, or other interactive elements. Be comprehensive: if there are multiple elements that may be relevant for future actions, return all of them."

    public func observe(instruction: String?, outline: String) async throws -> [ObservedElement] {
        let system = Self.observeSystemPrompt(userInstructions: userInstructions)
        let user = "instruction: \(instruction ?? Self.defaultObserveInstruction)\nAccessibility Tree: \n\(outline)\n"
        let raw = try await generate(system, user, Self.observationSchema)
        guard let json = Self.parseObject(raw) else {
            throw BrowserError.protocolError("observe returned no JSON object")
        }
        let elements = (json["elements"] as? [[String: Any]]) ?? []
        return elements.compactMap(Self.element(from:))
    }

    // MARK: - act

    public func act(instruction: String, outline: String, secondStepAfter previous: BrowserAction? = nil, originalInstruction: String? = nil) async throws -> ActDecision {
        if let decisionClient,
           let decided = try await decideActWithSystemOne(
               client: decisionClient,
               instruction: instruction,
               outline: outline,
               secondStepAfter: previous,
               originalInstruction: originalInstruction
           ) {
            return decided
        }
        let system = Self.actSystemPrompt(userInstructions: userInstructions)
        let prompt: String
        if let previous {
            prompt = Self.stepTwoPrompt(original: originalInstruction ?? instruction, previous: previous)
        } else {
            prompt = Self.actPrompt(instruction)
        }
        let user = "instruction: \(prompt)\nAccessibility Tree: \n\(outline)\n"
        let raw = try await generate(system, user, Self.actSchema)
        guard let json = Self.parseObject(raw) else {
            throw BrowserError.protocolError("act returned no JSON object")
        }
        let twoStep = (json["twoStep"] as? Bool) ?? false
        guard let actionJSON = json["action"] as? [String: Any], let element = Self.element(from: actionJSON) else {
            return ActDecision(action: nil, twoStep: false)
        }
        return ActDecision(action: element.action, twoStep: twoStep)
    }

    // MARK: - System One act cascade

    private func decideActWithSystemOne(
        client: any TypeSafeEvaluating,
        instruction: String,
        outline: String,
        secondStepAfter previous: BrowserAction?,
        originalInstruction: String?
    ) async throws -> ActDecision? {
        let elements = Self.parseOutlineElements(outline)
        guard !elements.isEmpty else { return nil }

        let candidateElements: [(id: String, summary: String)]
        if let previous {
            let filtered = elements.filter { $0.id != previous.elementID }
            guard !filtered.isEmpty else { return nil }
            candidateElements = filtered
        } else {
            candidateElements = elements
        }

        let effectiveInstruction = originalInstruction ?? instruction
        let selection = Self.selectDecisionCandidates(from: candidateElements, instruction: effectiveInstruction, limit: 48)
        let candidates = selection.candidates
        let outlineTruncated = outline.contains("more lines omitted")
        let isComplete = selection.isComplete && !outlineTruncated

        var elementCriteria: [String: String] = [:]
        for item in candidates {
            elementCriteria[item.id] = item.summary
        }
        elementCriteria["none"] = "No element in the list matches the instruction."

        var methodCriteria: [String: String] = [
            "click": "Standard left click on a button, link, checkbox, tab, or menu item.",
            "doubleClick": "Double click an element.",
            "rightClick": "Right click (context menu) on an element.",
            "middleClick": "Middle click (open in new tab) on an element.",
            "fill": "Clear an input field and enter text into it.",
            "type": "Append/type text into an input field.",
            "press": "Press a keyboard key (Enter, Tab, Escape, Space, arrow keys, etc.).",
            "scrollTo": "Scroll an element or page to a percentage or position.",
            "nextChunk": "Scroll forward/down one viewport.",
            "prevChunk": "Scroll backward/up one viewport.",
            "hover": "Hover the pointer over an element.",
            "dragAndDrop": "Drag one element onto another target element.",
            "none": "No matching action exists for the instruction on this page.",
        ]
        if previous == nil {
            methodCriteria["selectOptionFromDropdown"] = "Select an option from a native <select> dropdown element."
        }

        let textSpans = Self.extractTextSpans(from: effectiveInstruction)
        let stepDescription: String
        if let previous {
            stepDescription = "step_2_after_\(previous.method.rawValue)(\(previous.description))"
        } else {
            stepDescription = "step_1"
        }

        var stateDict: [String: AnyCodableValue] = [
            "instruction": .string(effectiveInstruction),
            "step": .string(stepDescription),
            "elements": .array(candidates.map {
                .dictionary(["id": .string($0.id), "summary": .string($0.summary)])
            }),
        ]
        let trimmedUserInstructions = userInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUserInstructions.isEmpty {
            stateDict["user_instructions"] = .string(trimmedUserInstructions)
        }

        let elementQuestionInstructions: String
        if let previous {
            elementQuestionInstructions = "Which newly revealed element (not the previously clicked element \(previous.elementID)) in elements best completes step 2 of the instruction? Choose none if no element matches."
        } else {
            elementQuestionInstructions = "Which element in elements best matches the instruction for this step? Choose none if no element matches."
        }

        var questions: [String: TypeSafeClient.QuestionPayload] = [
            "element_id": TypeSafeClient.QuestionPayload(
                type: "choice",
                instructions: elementQuestionInstructions,
                criteria: elementCriteria
            ),
            "method": TypeSafeClient.QuestionPayload(
                type: "choice",
                instructions: "Which browser action method should be performed on the chosen element for this instruction?",
                criteria: methodCriteria
            ),
            "press_key": TypeSafeClient.QuestionPayload(
                type: "choice",
                instructions: "If method is press, which key should be pressed?",
                criteria: [
                    "Enter": "Enter / Return key",
                    "Tab": "Tab key",
                    "Escape": "Escape key",
                    "Space": "Spacebar",
                    "Backspace": "Backspace / Delete key",
                    "ArrowDown": "Down arrow key",
                    "ArrowUp": "Up arrow key",
                    "ArrowLeft": "Left arrow key",
                    "ArrowRight": "Right arrow key",
                    "other_or_none": "A different key or not a key press",
                ]
            ),
        ]
        if previous == nil {
            questions["two_step"] = TypeSafeClient.QuestionPayload(
                type: "noul",
                instructions: "Does this instruction target a custom non-<select> dropdown that must be clicked first to expand its options before a second step selects the option?"
            )
        }
        if textSpans.count > 1 {
            var spanCriteria: [String: String] = [:]
            for (index, span) in textSpans.enumerated() {
                spanCriteria["span_\(index)"] = span
            }
            spanCriteria["none"] = "No text span applies"
            questions["text_span"] = TypeSafeClient.QuestionPayload(
                type: "choice",
                instructions: "If method is fill, type, or selectOptionFromDropdown, which text span from the instruction is the value to enter or select?",
                criteria: spanCriteria
            )
        }

        let request = TypeSafeClient.EvaluationRequest(
            state: .dictionary(stateDict),
            questions: questions
        )

        let response: TypeSafeClient.EvaluationResponse
        do {
            response = try await client.evaluate(request: request)
        } catch {
            if error is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            log.debug("Decision browser act unavailable (\(error.localizedDescription, privacy: .public)); falling back to LLM.")
            return nil
        }

        guard let elementAnswer = response.answers["element_id"],
              let elementChoice = elementAnswer.choice,
              let elementConf = elementAnswer.confidence,
              let methodAnswer = response.answers["method"],
              let methodChoice = methodAnswer.choice,
              let methodConf = methodAnswer.confidence else {
            return nil
        }

        if elementChoice == "none" || methodChoice == "none" {
            let elementOK = elementChoice != "none" || elementConf >= 0.85
            let methodOK = methodChoice != "none" || methodConf >= 0.85
            if isComplete && elementOK && methodOK {
                return ActDecision(action: nil, twoStep: false)
            }
            return nil
        }

        guard elementConf >= 0.78, methodConf >= 0.78,
              methodCriteria[methodChoice] != nil,
              let selectedElement = candidates.first(where: { $0.id == elementChoice }) else {
            return nil
        }

        let resolvedMethod: BrowserActionMethod
        let arguments: [String]
        switch methodChoice {
        case "click":
            resolvedMethod = .click; arguments = []
        case "rightClick":
            resolvedMethod = .click; arguments = ["right"]
        case "middleClick":
            resolvedMethod = .click; arguments = ["middle"]
        case "doubleClick":
            resolvedMethod = .doubleClick; arguments = []
        case "hover":
            resolvedMethod = .hover; arguments = []
        case "nextChunk":
            resolvedMethod = .nextChunk; arguments = []
        case "prevChunk":
            resolvedMethod = .prevChunk; arguments = []
        case "press":
            let key = response.answers["press_key"]?.choice ?? "other_or_none"
            let keyConf = response.answers["press_key"]?.confidence ?? 0
            guard key != "other_or_none", keyConf >= 0.70 else { return nil }
            resolvedMethod = .press; arguments = [key]
        case "scrollTo":
            guard let pct = Self.extractScrollPercent(from: effectiveInstruction) else { return nil }
            resolvedMethod = .scrollTo; arguments = [pct]
        case "fill", "type", "selectOptionFromDropdown":
            guard let baseMethod = BrowserActionMethod(rawValue: methodChoice) else { return nil }
            if textSpans.count == 1 {
                arguments = [textSpans[0]]
            } else if textSpans.count > 1 {
                let spanChoice = response.answers["text_span"]?.choice ?? "none"
                let spanConf = response.answers["text_span"]?.confidence ?? 0
                guard spanConf >= 0.75,
                      spanChoice.hasPrefix("span_"),
                      let idx = Int(spanChoice.dropFirst("span_".count)),
                      textSpans.indices.contains(idx) else {
                    return nil
                }
                arguments = [textSpans[idx]]
            } else {
                return nil
            }
            resolvedMethod = baseMethod
        case "dragAndDrop":
            return nil
        default:
            return nil
        }

        let twoStep = (previous == nil)
            && (resolvedMethod == .click)
            && Self.isDropdownCandidate(instruction: effectiveInstruction, elementSummary: selectedElement.summary)
            && ((response.answers["two_step"]?.noul ?? 0) >= 0.65)
        return ActDecision(
            action: BrowserAction(
                method: resolvedMethod,
                elementID: selectedElement.id,
                description: selectedElement.summary,
                arguments: arguments
            ),
            twoStep: twoStep
        )
    }

    static func parseOutlineElements(_ outline: String) -> [(id: String, summary: String)] {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*\[((?:\d+|ocr)-\d+)\]\s*(.+)$"#) else {
            return []
        }
        var seen = Set<String>()
        var result: [(id: String, summary: String)] = []
        for rawLine in outline.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let idRange = Range(match.range(at: 1), in: line),
                  let summaryRange = Range(match.range(at: 2), in: line) else { continue }
            let id = String(line[idRange])
            guard seen.insert(id).inserted else { continue }
            let summary = String(line[summaryRange]).trimmingCharacters(in: .whitespaces)
            guard !summary.isEmpty else { continue }
            result.append((id: id, summary: summary))
        }
        return result
    }

    static func selectDecisionCandidates(
        from elements: [(id: String, summary: String)],
        instruction: String,
        limit: Int = 48
    ) -> (candidates: [(id: String, summary: String)], isComplete: Bool) {
        if elements.count <= limit {
            return (elements, true)
        }
        let tokens = Set(
            instruction.lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
                .filter { $0.count >= 2 }
        )
        let interactiveRoles = [
            "button", "link", "textbox", "searchbox", "combobox", "checkbox",
            "radio", "menuitem", "tab", "option", "select", "switch", "slider",
        ]
        var tokenMatches: [(id: String, summary: String)] = []
        var interactive: [(id: String, summary: String)] = []
        var rest: [(id: String, summary: String)] = []
        for element in elements {
            let lower = element.summary.lowercased()
            let hasToken = tokens.contains(where: { lower.contains($0) })
            let isInteractive = interactiveRoles.contains(where: {
                lower.hasPrefix("\($0):") || lower.hasPrefix("\($0) ") || lower == $0
            })
            if hasToken {
                tokenMatches.append(element)
            } else if isInteractive {
                interactive.append(element)
            } else {
                rest.append(element)
            }
        }
        return (Array((tokenMatches + interactive + rest).prefix(limit)), false)
    }

    static func isDropdownCandidate(instruction: String, elementSummary: String) -> Bool {
        let lowerInstruction = instruction.lowercased()
        if ["dropdown", "drop-down", "ドロップダウン", "드롭다운"].contains(where: { lowerInstruction.contains($0) }) {
            return true
        }
        let lowerSummary = elementSummary.lowercased()
        let dropdownRolePrefixes = [
            "combobox:", "combobox ", "listbox:", "listbox ", "menu:", "menu ",
            "menubutton:", "menubutton ", "popupbutton:", "popupbutton ", "select:", "select ",
        ]
        if dropdownRolePrefixes.contains(where: { lowerSummary.hasPrefix($0) }) {
            return true
        }
        return lowerSummary.contains("dropdown") || lowerSummary.contains("haspopup")
    }

    private static let mentionVariablesMarker = "\nThe user has provided the following variables to be used in the action: "

    static func extractTextSpans(from instruction: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let body: String
        let variableList: String?
        if let markerRange = instruction.range(of: mentionVariablesMarker) {
            body = String(instruction[..<markerRange.lowerBound])
            let remainder = instruction[markerRange.upperBound...]
            if let end = remainder.firstIndex(where: { $0 == "." || $0 == "\n" }) {
                variableList = String(remainder[..<end])
            } else {
                variableList = String(remainder)
            }
        } else {
            body = instruction
            variableList = nil
        }

        if let regex = try? NSRegularExpression(pattern: #"%[A-Za-z0-9_]+%"#) {
            for source in [body, variableList].compactMap({ $0 }) {
                let range = NSRange(source.startIndex..., in: source)
                for match in regex.matches(in: source, range: range) {
                    if let tokenRange = Range(match.range, in: source) {
                        let token = String(source[tokenRange])
                        if seen.insert(token).inserted { result.append(token) }
                    }
                }
            }
        }
        for span in TypeSafeDecisionEngine.extractCandidateTextSpans(from: body) {
            if seen.insert(span).inserted { result.append(span) }
        }
        return result
    }

    static func extractScrollPercent(from instruction: String) -> String? {
        if let regex = try? NSRegularExpression(pattern: #"(?<![\d.-])(\d+)\s*%"#) {
            let range = NSRange(instruction.startIndex..., in: instruction)
            for match in regex.matches(in: instruction, range: range) {
                guard let pctRange = Range(match.range(at: 1), in: instruction),
                      let pct = Int(instruction[pctRange]), (0...100).contains(pct) else {
                    continue
                }
                return "\(pct)%"
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"(?<![\d.])(0\.\d+|1\.0+)(?![\d.])"#),
           let match = regex.firstMatch(in: instruction, range: NSRange(instruction.startIndex..., in: instruction)),
           let decRange = Range(match.range(at: 1), in: instruction),
           let value = Double(instruction[decRange]), (0.0...1.0).contains(value) {
            return "\(Int((value * 100).rounded()))%"
        }
        let lower = instruction.lowercased()
        if lower.range(of: #"\b(halfway|half)\b"#, options: .regularExpression) != nil || instruction.contains("半分") {
            return "50%"
        }
        if lower.range(of: #"\b(bottom|end)\b"#, options: .regularExpression) != nil || instruction.contains("一番下") {
            return "100%"
        }
        if lower.range(of: #"\btop\b"#, options: .regularExpression) != nil || instruction.contains("一番上") {
            return "0%"
        }
        return nil
    }

    // MARK: - extract

    /// Extracts data matching `schema` (a JSON Schema object) from the outline.
    /// Returns the raw JSON text of the object the model produced.
    public func extract(instruction: String, outline: String, schema: Data?) async throws -> String {
        let system = Self.extractSystemPrompt(userInstructions: userInstructions)
        let user = "Instruction: \(instruction)\nDOM: \(outline)"
        let effectiveSchema = schema ?? Self.freeformExtractSchema
        let raw = try await generate(system, user, effectiveSchema)
        guard let json = Self.parseObject(raw) else {
            throw BrowserError.protocolError("extract returned no JSON object")
        }
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Prompts

    static func userInstructionsBlock(_ instructions: String) -> String {
        guard !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        return """


            # Custom Instructions Provided by the User

            Please keep the user's instructions in mind when performing actions. If the user's instructions are not relevant to the current task, ignore them.

            User Instructions:
            \(instructions)
            """
    }

    static func observeSystemPrompt(userInstructions: String) -> String {
        let actions = BrowserActionMethod.supportedNames.joined(separator: ", ")
        let base = """
            You are helping the user automate the browser by finding elements based on what the user wants to observe in the page.

            You will be given:
            1. a instruction of elements to observe
            2. a hierarchical accessibility tree showing the semantic structure of the page. The tree is a hybrid of the DOM and the accessibility tree.

            Return an array of elements that match the instruction if they exist, otherwise return an empty array.
            When returning elements, include the appropriate method from the supported actions list.

            Supported actions: \(actions). When choosing non-left click actions, provide right or middle as the argument.

            Each element in the accessibility tree has an ID in square brackets, like [0-18372] or [ocr-1]. Always copy the complete ID exactly as shown inside the brackets into elementId, including the prefix and hyphen. For example, if the tree shows [0-18372], return elementId "0-18372"; never return only "18372".

            Respond with only the JSON object described by the schema.
            """
        return base + userInstructionsBlock(userInstructions)
    }

    static func actSystemPrompt(userInstructions: String) -> String {
        let base = """
            You are helping the user automate the browser by finding elements based on what action the user wants to take on the page

            You will be given:
            1. a user defined instruction about what action to take
            2. a hierarchical accessibility tree showing the semantic structure of the page. The tree is a hybrid of the DOM and the accessibility tree.

            Return the element that matches the instruction if it exists. If no element on the page matches the instruction, set `action` to null. Do not fabricate or guess an element — empty strings or placeholder values for elementId/description/method are not acceptable.

            Each element in the accessibility tree has an ID in square brackets, like [0-18372] or [ocr-1]. Always copy the complete ID exactly as shown inside the brackets into elementId, including the prefix and hyphen.

            Respond with only the JSON object described by the schema.
            """
        return base + userInstructionsBlock(userInstructions)
    }

    static func actPrompt(_ action: String) -> String {
        let actions = BrowserActionMethod.supportedNames.joined(separator: ", ")
        return """
            Find the most relevant element to perform an action on given the following action: \(action).
            IF AND ONLY IF the action EXPLICITLY includes the word 'dropdown' and implies choosing/selecting an option from a dropdown, ignore the 'General Instructions' section, and follow the 'Dropdown Specific Instructions' section carefully.

            General Instructions:
              Provide an action for this element such as \(actions). Remember that to users, buttons and links look the same in most cases.
              When choosing non-left click actions, provide right or middle as the argument
              If the action is completely unrelated to a potential action to be taken on the page, or no matching element exists, set `action` to null. Do not fabricate or guess an element.
              ONLY return one action. If multiple actions are relevant, return the most relevant one.
              If the user is asking to scroll to a position on the page, e.g., 'halfway' or 0.75, etc, you must return the argument formatted as the correct percentage, e.g., '50%' or '75%', etc.
              If the user is asking to scroll to the next chunk/previous chunk, choose the nextChunk/prevChunk method. No arguments are required here.
              If the action implies a key press, e.g., 'press enter', 'press a', 'press space', etc., always choose the press method with the appropriate key as argument — e.g. 'a', 'Enter', 'Space'. Do not choose a click action on an on-screen keyboard. Capitalize the first character like 'Enter', 'Tab', 'Escape' only for special keys.
              For typing into a field, prefer the fill method with the text as the single argument; it clears the field first.

            Dropdown Specific Instructions:
              For interacting with dropdowns, there are two specific cases that you need to handle.

              CASE 1: the element is a 'select' element.
                - choose the selectOptionFromDropdown method,
                - set the argument to the exact text of the option that should be selected,
                - set twoStep to false.
              CASE 2: the element is NOT a 'select' element:
                - do not attempt to directly choose the element from the dropdown. You will need to click to expand the dropdown first. You will achieve this by following these instructions:
                  - choose the node that most closely corresponds to the given instruction EVEN if it is a 'StaticText' element, or otherwise does not appear to be interactable.
                  - choose the 'click' method
                  - set twoStep to true.
            """
    }

    static func stepTwoPrompt(original: String, previous: BrowserAction) -> String {
        let actions = BrowserActionMethod.supportedNames.filter { $0 != BrowserActionMethod.selectOptionFromDropdown.rawValue }.joined(separator: ", ")
        let previousText = "method: \(previous.method.rawValue), description: \(previous.description), arguments: \(previous.arguments.joined(separator: ", "))"
        return """
            The original user action was: \(original).
            You have just taken the following action which completed step 1 of 2: \(previousText).

            Now, you must find the most relevant element to perform an action on in order to complete step 2 of 2.

            General Instructions:
            Provide an action for this element such as \(actions). Remember that to users, buttons and links look the same in most cases.
            If the action is completely unrelated to a potential action to be taken on the page, or no matching element exists, set `action` to null. Do not fabricate or guess an element.
            ONLY return one action. If multiple actions are relevant, return the most relevant one.
            If the user is asking to scroll to a position on the page, e.g., 'halfway' or 0.75, etc, you must return the argument formatted as the correct percentage, e.g., '50%' or '75%', etc.
            If the user is asking to scroll to the next chunk/previous chunk, choose the nextChunk/prevChunk method. No arguments are required here.
            If the action implies a key press, e.g., 'press enter', 'press a', 'press space', etc., always choose the press method with the appropriate key as argument — e.g. 'a', 'Enter', 'Space'. Do not choose a click action on an on-screen keyboard. Capitalize the first character like 'Enter', 'Tab', 'Escape' only for special keys.
            """
    }

    static func extractSystemPrompt(userInstructions: String) -> String {
        let base = """
            You are extracting content on behalf of a user. When the user asks for a 'list' or for 'all' of something, extract every matching item on the page, not a sample.

            You will be given:
            1. An instruction
            2. A list of DOM elements to extract from.

            Print the exact text from the DOM elements with all symbols, characters, and endlines as is. Print null or an empty string if no new information is found.

            If a user is attempting to extract links or URLs, use the URL shown for the link element when present; do not invent URLs.

            Respond with only the JSON object described by the schema.
            """
        return base + userInstructionsBlock(userInstructions)
    }

    // MARK: - Schemas

    /// Kept to the subset Gemini's `responseSchema` accepts: no `pattern`,
    /// `additionalProperties`, `$ref` or `const`.
    static let observationSchema = Data("""
        {
          "type": "object",
          "properties": {
            "elements": {
              "type": "array",
              "items": {
                "type": "object",
                "properties": {
                  "elementId": {"type": "string", "description": "The complete frame ordinal and backend node ID copied from the accessibility tree, without square brackets, e.g. 0-18372."},
                  "description": {"type": "string", "description": "A description of the accessible element and its purpose."},
                  "method": {"type": "string", "enum": \(methodEnumJSON), "description": "The supported browser interaction method for this element."},
                  "arguments": {"type": "array", "items": {"type": "string"}, "description": "The arguments to pass to the selected interaction method."}
                },
                "required": ["elementId", "description", "method", "arguments"]
              }
            }
          },
          "required": ["elements"]
        }
        """.utf8)

    static let actSchema = Data("""
        {
          "type": "object",
          "properties": {
            "action": {
              "type": "object",
              "nullable": true,
              "description": "The element to act on, or null when no matching element exists.",
              "properties": {
                "elementId": {"type": "string", "description": "The complete frame ordinal and backend node ID copied from the accessibility tree, without square brackets, e.g. 0-18372."},
                "description": {"type": "string", "description": "A description of the element and its purpose."},
                "method": {"type": "string", "enum": \(methodEnumJSON), "description": "The supported browser interaction method to execute."},
                "arguments": {"type": "array", "items": {"type": "string"}, "description": "The arguments to pass to the selected interaction method."}
              },
              "required": ["elementId", "description", "method", "arguments"]
            },
            "twoStep": {"type": "boolean", "description": "Whether the selected interaction requires a second action to finish the request."}
          },
          "required": ["action", "twoStep"]
        }
        """.utf8)

    static let freeformExtractSchema = Data("""
        {
          "type": "object",
          "properties": {
            "data": {"type": "string", "description": "The extracted content, as text or a JSON-formatted string when it is a list or a record."}
          },
          "required": ["data"]
        }
        """.utf8)

    static var methodEnumJSON: String {
        "[" + BrowserActionMethod.supportedNames.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
    }

    // MARK: - Parsing

    static func element(from json: [String: Any]) -> ObservedElement? {
        guard var elementID = json["elementId"] as? String ?? (json["elementId"] as? Int).map(String.init) else { return nil }
        elementID = elementID.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        // A bare backend id is the one mistake the prompt warns about; assume
        // the main frame rather than dropping the element.
        if !elementID.contains("-"), Int(elementID) != nil { elementID = "0-\(elementID)" }
        guard elementID.range(of: #"^(?:\d+|ocr)-\d+$"#, options: .regularExpression) != nil else { return nil }
        guard let methodName = json["method"] as? String,
              let method = BrowserActionMethod(rawValue: methodName) ?? BrowserActionMethod.lenient(methodName)
        else { return nil }
        let arguments = (json["arguments"] as? [Any])?.map { "\($0)" } ?? []
        return ObservedElement(
            elementID: elementID,
            description: (json["description"] as? String) ?? "",
            method: method,
            arguments: arguments)
    }

    /// Finds the outermost JSON object in a response that may be wrapped in
    /// prose or a code fence.
    static func parseObject(_ text: String) -> [String: Any]? {
        var candidate = text
        if let fence = candidate.range(of: "```") {
            candidate = String(candidate[fence.upperBound...])
            if candidate.hasPrefix("json") { candidate = String(candidate.dropFirst(4)) }
            if let end = candidate.range(of: "```") { candidate = String(candidate[..<end.lowerBound]) }
        }
        guard let start = candidate.firstIndex(of: "{"), let end = candidate.lastIndex(of: "}"), start < end else { return nil }
        let slice = String(candidate[start...end])
        guard let data = slice.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }
}

extension BrowserActionMethod {
    /// Accepts the spellings models drift to (`double_click`, `scroll`).
    static func lenient(_ name: String) -> BrowserActionMethod? {
        let key = name.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
        switch key {
        case "click", "leftclick": return .click
        case "doubleclick", "dblclick": return .doubleClick
        case "fill", "setvalue", "input": return .fill
        case "type", "typetext": return .type
        case "press", "presskey", "key": return .press
        case "scroll", "scrollto": return .scrollTo
        case "nextchunk", "scrolldown": return .nextChunk
        case "prevchunk", "previouschunk", "scrollup": return .prevChunk
        case "select", "selectoption", "selectoptionfromdropdown": return .selectOptionFromDropdown
        case "hover", "mouseover": return .hover
        case "draganddrop", "drag": return .dragAndDrop
        default: return nil
        }
    }
}
