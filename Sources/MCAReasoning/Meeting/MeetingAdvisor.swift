import Foundation
import MCACore

public struct MeetingProfile: Sendable, Equatable, Codable {
    public var name = ""
    /// Role, field, what the meeting is about: free text.
    public var about = ""
    public var knownTerms: [String] = []
    public init() {}
}

public struct MeetingNotes: Sendable, Equatable, Codable {
    public struct Task: Sendable, Equatable, Codable {
        public var what: String
        public var who: String?
        public var due: String?

        public init(what: String, who: String? = nil, due: String? = nil) {
            self.what = what
            self.who = who
            self.due = due
        }
    }

    public var summary = ""
    public var decisions: [String] = []
    public var tasks: [Task] = []
    public var openQuestions: [String] = []
    public init() {}
}

public struct MeetingTerm: Sendable, Equatable {
    public var term: String
    public var explanation: String

    public init(term: String, explanation: String) {
        self.term = term
        self.explanation = explanation
    }
}

/// Turns what has been said into what to say, what a word means and what was decided.
public actor MeetingAdvisor {
    public enum Request: Sendable, Equatable {
        /// Asked for: always says something useful.
        case reply
        /// Automatic: finishes without text when nothing is needed.
        case replyIfNeeded
        /// The card's text, and how to change it.
        case revise(String, Revision)
        /// "What have I missed": a few lines.
        case catchUp
        /// 2-3 questions the user could ask right now.
        case nextQuestions
        public enum Revision: Sendable, Equatable { case shorter, different, deeper }
    }

    public struct ReplyGate: Sendable, Equatable {
        public var shouldReply: Bool
        public var refersToScreen: Bool

        public init(shouldReply: Bool, refersToScreen: Bool) {
            self.shouldReply = shouldReply
            self.refersToScreen = refersToScreen
        }
    }

    private let model: any OperatorModel
    private let profile: MeetingProfile
    private let language: Language
    private let isInPerson: Bool
    private let decisionClient: (any TypeSafeEvaluating)?

    /// - Parameter isInPerson: everybody is heard through one microphone, so nobody's lines can be told from the user's.
    public init(
        model: any OperatorModel,
        profile: MeetingProfile,
        language: Language,
        isInPerson: Bool = false,
        decisionClient: (any TypeSafeEvaluating)? = nil
    ) {
        self.model = model
        self.profile = profile
        self.language = language
        self.isInPerson = isInPerson
        self.decisionClient = decisionClient
    }

    /// Uses the System One decision client to check whether an automatic reply is warranted
    /// and whether the latest question refers to something on the shared screen.
    public func evaluateReplyNeed(
        transcript: MeetingTranscript,
        notes: MeetingNotes,
        now: Date
    ) async throws -> ReplyGate? {
        guard let decisionClient else { return nil }
        let talk = transcript.tail(seconds: 120, characters: 3500, now: now)
        guard !talk.isEmpty else { return ReplyGate(shouldReply: false, refersToScreen: false) }
        let request = TypeSafeClient.EvaluationRequest(
            state: .dictionary([
                "profile": .string(background),
                "notes": .string(Self.render(notes)),
                "transcript": .string(talk),
                "is_in_person": .bool(isInPerson),
            ]),
            questions: [
                "needs_reply": TypeSafeClient.QuestionPayload(
                    type: "noul",
                    instructions: "Based on profile, notes, and transcript, did 'them' ask the user (or the user's side) for an answer, opinion, confirmation, or action that the user has not answered yet? Answer yes for rising-intonation questions even without '?', polite requests expecting a response, and cases where the user only stalled ('えーと', 'um'). Answer no for questions to another named person, others talking among themselves, explanations, announcements, greetings, acknowledgements, rhetorical questions, or questions the user already answered."
                ),
                "refers_to_screen": TypeSafeClient.QuestionPayload(
                    type: "noul",
                    instructions: "Does the latest question or request in transcript refer to something visible on the shared screen (a slide, chart, table, document, error, or 'this/here/that') so that a screenshot is needed to answer it accurately?"
                ),
            ]
        )
        let response: TypeSafeClient.EvaluationResponse
        do {
            response = try await decisionClient.evaluate(request: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
        guard let needsReply = response.answers["needs_reply"]?.noul,
              needsReply.isFinite,
              let refers = response.answers["refers_to_screen"]?.noul,
              refers.isFinite else {
            return nil
        }
        return ReplyGate(shouldReply: needsReply >= 0.45, refersToScreen: refers >= 0.55)
    }

    /// Opens the connection, so that the first question does not have to wait for it.
    public func getReady() async {
        await model.prepare(OperatorRequest(
            instructions: MeetingPrompt.card(language), tools: [], items: [.user("The meeting is about to begin.", picture: nil)]))
    }

    /// The card's text so far, each element the whole text. Cancelling the consumer cancels the request.
    public nonisolated func advise(
        _ request: Request, transcript: MeetingTranscript, notes: MeetingNotes, picture: Data?, now: Date,
        skipDecisionGate: Bool = false
    ) -> AsyncThrowingStream<String, any Error> {
        let (task, seconds, characters): (String, TimeInterval, Int) = switch request {
        case .reply: (MeetingPrompt.reply, 120, 3500)
        case .replyIfNeeded: (MeetingPrompt.replyIfNeeded, 120, 3500)
        case .revise(let card, let revision): (MeetingPrompt.revise(card, revision), 180, 5000)
        case .catchUp: (MeetingPrompt.catchUp(language), 600, 8000)
        case .nextQuestions: (MeetingPrompt.nextQuestions(language), 300, 5000)
        }
        var tongue = ""
        switch request {
        case .reply, .replyIfNeeded, .revise:
            if let spoken = Self.spokenByThem(in: transcript) { tongue = MeetingPrompt.spoken(spoken, readBy: language) }
        case .catchUp, .nextQuestions: break
        }
        let material = [
            background, Self.block("notes", Self.render(notes)),
            Self.block("transcript", transcript.tail(seconds: seconds, characters: characters, now: now)), task, tongue,
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let effort: OperatorEffort = if case .revise(_, .deeper) = request { .careful } else { .quick }
        let response = OperatorRequest(
            effort: effort,
            instructions: MeetingPrompt.card(language), tools: [], items: [.user(material, picture: picture)])
        return AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    if case .replyIfNeeded = request, !skipDecisionGate, self.decisionClient != nil {
                        let gate = try await self.evaluateReplyNeed(transcript: transcript, notes: notes, now: now)
                        try Task.checkCancellation()
                        if let gate, !gate.shouldReply {
                            continuation.finish()
                            return
                        }
                    }
                    _ = try await stream(response) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// The one term in the recent talk this user most likely does not know, explained; nil if none.
    public func unfamiliarTerm(in transcript: MeetingTranscript, excluding: Set<String>, now: Date) async throws -> MeetingTerm? {
        let talk = transcript.tail(seconds: 60, characters: 2000, now: now)
        guard !talk.isEmpty else { return nil }
        let excluded = excluding.union(profile.knownTerms)
        if let decisionClient {
            let gateRequest = TypeSafeClient.EvaluationRequest(
                state: .dictionary([
                    "profile": .string(background),
                    "excluded": .string(excluded.sorted().joined(separator: ", ")),
                    "transcript": .string(talk),
                ]),
                questions: [
                    "has_unfamiliar_term": TypeSafeClient.QuestionPayload(
                        type: "noul",
                        instructions: "Does transcript contain a specific technical term, abbreviation, or domain jargon that this user (given profile) most likely does not know, and that is NOT in excluded, NOT a person's name, and NOT ordinary office vocabulary (such as deadline, migration, production, progress, or risk)?"
                    ),
                ]
            )
            do {
                let gateResponse = try await decisionClient.evaluate(request: gateRequest)
                if let prob = gateResponse.answers["has_unfamiliar_term"]?.noul, prob.isFinite, prob < 0.55 {
                    return nil
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
        }
        let material = [
            background, Self.block("excluded", excluded.sorted().joined(separator: ", ")),
            Self.block("transcript", talk),
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        struct Answer: Decodable { var term: String; var explanation: String }
        let answer: Answer = try await structured(
            OperatorRequest(
                instructions: MeetingPrompt.unfamiliarTerm(language), tools: [Self.termTool], mustCallTool: true,
                items: [.user(material, picture: nil)]))
        let term = answer.term.trimmingCharacters(in: .whitespacesAndNewlines)
        func folded(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping.lowercased() }
        guard !term.isEmpty, !answer.explanation.isEmpty, !excluded.map(folded).contains(folded(term)) else { return nil }
        return MeetingTerm(term: term, explanation: answer.explanation)
    }

    /// Explains a term, or with nil the hardest one just used. Streams a first answer from the model's own knowledge
    /// marked as unchecked, then replaces it with one that rests on a web search and names its source. If the search
    /// fails the first one stays.
    public nonisolated func explain(
        _ term: String?, transcript: MeetingTranscript, now: Date
    ) -> AsyncThrowingStream<String, any Error> {
        let material = [
            background, Self.block("transcript", transcript.tail(seconds: 120, characters: 2500, now: now)),
            term.map { "Explain this term: \($0)" } ?? "Explain the hardest term used just now.",
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let request = OperatorRequest(
            instructions: MeetingPrompt.explain(language), tools: [], items: [.user(material, picture: nil)])
        let nothing = language.choose(
            "No unfamiliar term in the recent talk.", "直近の会話に、説明が必要そうな用語はありません。", "최근 대화에 설명할 만한 용어가 없습니다.")
        return AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    let first = try await stream(request) { continuation.yield(unchecked($0)) }
                    if first.isEmpty {
                        continuation.yield(nothing)
                    } else {
                        let checked = await check(String(first.prefix { !$0.isNewline }))
                        if !Task.isCancelled, let checked { continuation.yield(checked) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// The same definition after a look at the web, with its source, or nil when none was found.
    ///
    /// Only the definition goes there, never the talk. It says which sense of the word is meant: asked for a bare
    /// "サーキットブレーカー", the search explains the stock market's.
    public nonisolated func check(_ definition: String) async -> String? {
        (try? await model.search(MeetingPrompt.search(definition, language))).flatMap(Self.sourced)
    }

    /// An explanation nobody has checked yet says so.
    public nonisolated func unchecked(_ explanation: String) -> String {
        let note = language.choose("(From the AI's own knowledge, unchecked)", "（AIの知識・未確認）", "(AI 지식 · 미확인)")
        return "\(explanation)\n\(note)"
    }

    public func updated(_ notes: MeetingNotes, with lines: [MeetingLine]) async throws -> MeetingNotes {
        guard !lines.isEmpty else { return notes }
        return try await record(notes, Self.render(lines), effort: .quick)
    }

    /// At the end: one careful pass over the whole transcript (in pieces if it is long).
    public func minutes(of transcript: MeetingTranscript, notes: MeetingNotes) async throws -> MeetingNotes {
        var result = notes
        var piece: [MeetingLine] = []
        var size = 0
        for line in transcript.lines {
            if size + line.text.count > Self.pieceSize, !piece.isEmpty {
                result = try await record(result, Self.render(piece), effort: .careful)
                piece = []
                size = 0
            }
            piece.append(line)
            size += line.text.count
        }
        return piece.isEmpty ? result : try await record(result, Self.render(piece), effort: .careful)
    }

    static let pieceSize = 12_000

    // MARK: - Asking

    /// Streams the text, keeping the "nothing needed" marker and any beginning of it to itself.
    private nonisolated func stream(_ request: OperatorRequest, emit: (String) -> Void) async throws -> String {
        var received = ""
        var shown = ""
        for try await event in model.respond(to: request) {
            guard case .text(let delta) = event else { continue }
            received += delta
            let visible = Self.visible(received, isComplete: false)
            if visible != shown, !visible.isEmpty {
                shown = visible
                emit(shown)
            }
        }
        try Task.checkCancellation()
        let visible = Self.visible(received, isComplete: true)
        if visible != shown, !visible.isEmpty { emit(visible) }
        return visible
    }

    static func visible(_ received: String, isComplete: Bool) -> String {
        var text = Substring(received)
        if let marker = text.range(of: MeetingPrompt.skip, options: .caseInsensitive) {
            text = text[..<marker.lowerBound]
        } else if !isComplete {
            // The end might be the marker arriving.
            for length in stride(from: MeetingPrompt.skip.count - 1, to: 0, by: -1)
            where text.suffix(length).uppercased() == MeetingPrompt.skip.prefix(length) {
                text = text.dropLast(length)
                break
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Quotes around the marker, or the marker without its brackets.
        let bare = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*「」()。."))
        if bare.isEmpty || bare == "SKIP" || (!isComplete && "SKIP".hasPrefix(bare)) { return "" }
        return trimmed
    }

    private func structured<Answer: Decodable>(_ request: OperatorRequest) async throws -> Answer {
        for try await event in model.respond(to: request) {
            if case .toolCall(let call) = event { return try JSONDecoder().decode(Answer.self, from: call.arguments) }
        }
        try Task.checkCancellation()
        throw OperatorFailure.other("The model did not give a structured answer.")
    }

    private func record(_ notes: MeetingNotes, _ talk: String, effort: OperatorEffort) async throws -> MeetingNotes {
        let material = [background, Self.block("notes", Self.render(notes)), Self.block("transcript", talk)]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        var result: MeetingNotes = try await structured(
            OperatorRequest(
                effort: effort, instructions: MeetingPrompt.notes(language), tools: [Self.notesTool], mustCallTool: true,
                items: [.user(material, picture: nil)]))
        result.tasks = result.tasks.map {
            MeetingNotes.Task(what: $0.what, who: $0.who?.isEmpty == false ? $0.who : nil, due: $0.due?.isEmpty == false ? $0.due : nil)
        }
        return result
    }

    // MARK: - Material

    /// By the script of their latest sentence: Japanese full of English terms still has kana.
    static func spokenByThem(in transcript: MeetingTranscript) -> Language? {
        guard let text = transcript.lines.last(where: { $0.speaker == .them })?.text else { return nil }
        if text.range(of: #"[\p{Hiragana}\p{Katakana}\p{Han}]"#, options: .regularExpression) != nil { return .japanese }
        if text.range(of: #"\p{Hangul}"#, options: .regularExpression) != nil { return .korean }
        return text.range(of: "[A-Za-z]", options: .regularExpression) != nil ? .english : nil
    }

    private nonisolated var background: String {
        let rows = [
            profile.name.isEmpty ? "" : "The user's name: \(profile.name)",
            profile.about,
            profile.knownTerms.isEmpty ? "" : "Terms they know: \(profile.knownTerms.joined(separator: ", "))",
        ]
        return [
            Self.block("profile", rows.filter { !$0.isEmpty }.joined(separator: "\n")),
            isInPerson ? MeetingPrompt.inPerson : "",
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func block(_ tag: String, _ content: String) -> String {
        content.isEmpty ? "" : "<\(tag)>\n\(content)\n</\(tag)>"
    }

    private static func render(_ lines: [MeetingLine]) -> String {
        lines.map { "[\($0.speaker.rawValue)] \($0.text)" }.joined(separator: "\n")
    }

    private static func render(_ notes: MeetingNotes) -> String {
        guard notes != MeetingNotes() else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(notes)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The search's answer, or nil when it names no source.
    static func sourced(_ answer: String) -> String? {
        let namesSource = answer.range(
            of: #"https?://|出典|参照元|情報源|출처|[Ss]ource|\b[a-z0-9-]+\.(com|org|net|io|jp|dev|kr|ai)\b"#,
            options: .regularExpression) != nil
        guard namesSource else { return nil }
        return answer
            .replacingOccurrences(of: #"[?&]utm_source=[^\s)）&]*(?=[\s)）]|$)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Structured answers

    private static let termTool = tool(
        "report_term", "Report the unfamiliar term, or empty strings when there is none.",
        ["term": ["type": "string"], "explanation": ["type": "string"]])

    private static let notesTool: ToolDefinition = {
        let text: [String: Any] = ["type": "string"]
        let optional: [String: Any] = ["type": ["string", "null"]]
        let list: [String: Any] = ["type": "array", "items": text]
        return tool("record_notes", "Save the meeting notes.", [
            "summary": text, "decisions": list, "openQuestions": list,
            "tasks": ["type": "array", "items": object(["what": text, "who": optional, "due": optional])],
        ])
    }()

    private static func object(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any]) -> ToolDefinition {
        let schema = try? JSONSerialization.data(withJSONObject: object(properties), options: [.sortedKeys])
        return ToolDefinition(name: name, description: description, parameters: schema ?? Data("{}".utf8))
    }
}
