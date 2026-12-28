import Foundation
import MCACore
import MCAPerception
import MCAPresentation
import MCAReasoning
import os
import Testing
@testable import mca

/// Answers by what it is asked for: several things are asked at once, in no particular order.
private final class FakeModel: OperatorModel {
    struct Answers {
        var card = "確認してお返事します"
        var term = #"{"term":"","explanation":""}"#
        var notes = #"{"summary":"","decisions":[],"tasks":[],"openQuestions":[]}"#
        var found: String?
        var failure: OperatorFailure?
        var requests: [OperatorRequest] = []
    }

    let answers = OSAllocatedUnfairLock(initialState: Answers())
    var coordinates: OperatorCoordinateSpace { .pixels }
    func prepare(_ request: OperatorRequest) async {}
    func close() async {}

    func respond(to request: OperatorRequest) -> AsyncThrowingStream<OperatorModelEvent, any Error> {
        let answers = answers.withLock {
            $0.requests.append(request)
            return $0
        }
        return AsyncThrowingStream { continuation in
            if let failure = answers.failure { return continuation.finish(throwing: failure) }
            func call(_ json: String) { continuation.yield(.toolCall(ToolCall(id: "1", name: "", arguments: Data(json.utf8)))) }
            switch request.tools.first?.name {
            case "report_term": call(answers.term)
            case "record_notes": call(answers.notes)
            default: continuation.yield(.text(answers.card))
            }
            continuation.finish()
        }
    }

    func search(_ query: String) async throws -> String {
        guard let found = answers.withLock({ $0.found }) else { throw OperatorFailure.offline("") }
        return found
    }
}

/// A meeting without a microphone, a network or a window.
@MainActor
private final class Room {
    let brain = FakeModel()
    let panel = MeetingPanelModel()
    var problems: [String] = []
    var locales: [String] = []
    var loans = 0
    private var ears: [SpeechInput.Source: (SpeechListener.Event) -> Void] = [:]
    private(set) lazy var meeting = makeMeeting()

    private func makeMeeting() -> Meeting {
        Meeting(
            model: panel, engine: OperatorEngine(model: brain, provider: "OpenAI"),
            environment: .init(
                listen: { [unowned self] source, locale, _, onEvent in
                    locales.append(locale.identifier)
                    ears[source] = onEvent
                    defer { ears[source] = nil }
                    try await Task.sleep(for: .seconds(600))
                },
                takePicture: { nil },
                borrowMicrophone: { [unowned self] in loans += 1 }, returnMicrophone: { [unowned self] in loans -= 1 },
                report: { [unowned self] in problems.append($0.text) }))
    }

    var open: Set<SpeechInput.Source> { Set(ears.keys) }

    func begin(automation: MeetingTrigger.Automation = .manual, inPerson: Bool = false) async {
        panel.automation = automation
        panel.isInPerson = inPerson
        meeting.begin()
        await until { self.open.count == (inPerson ? 1 : 2) }
    }

    func say(_ words: String, _ source: SpeechInput.Source = .speakers) {
        ears[source]?(.began)
        ears[source]?(.hearing(words))
        ears[source]?(.said(words))
        ears[source]?(.ended)
    }

    func start(saying words: String, _ source: SpeechInput.Source = .speakers) {
        ears[source]?(.began)
        ears[source]?(.hearing(words))
    }

    /// The machine these run on can be very slow. How long it takes is not what is tested.
    func until(_ isSo: () -> Bool) async {
        for _ in 0..<3000 where !isSo() { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(isSo())
    }
}

@Suite("Meeting")
@MainActor
struct MeetingTests {
    @Test("A question gets words to say, with what they answer")
    func suggestion() async {
        let room = Room()
        await room.begin(automation: .questions)
        room.say("いつ出せますか")
        await room.until { room.panel.cards.first?.isWriting == false }
        #expect(room.panel.cards.map(\.text) == ["確認してお返事します"])
        #expect(room.panel.cards.first?.subject == "いつ出せますか")
        #expect(room.panel.lines.map(\.text) == ["いつ出せますか"])
        await room.meeting.abandon()
    }

    @Test("No card when the model finds that no words are needed")
    func nothingNeeded() async {
        let room = Room()
        room.brain.answers.withLock { $0.card = "[SKIP]" }
        await room.begin(automation: .questions)
        room.say("これ、田中さんはどう思いますか")
        await room.until { room.brain.answers.withLock { !$0.requests.isEmpty } }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(room.panel.cards.isEmpty)
        await room.meeting.abandon()
    }

    @Test("Asked for, a card is there at once. When it fails, the reason is there instead")
    func failure() async {
        let room = Room()
        room.brain.answers.withLock { $0.failure = .outOfCredit }
        await room.begin()
        room.meeting.ask(.reply)
        #expect(room.panel.cards.isEmpty && room.problems.count == 1, "nobody has said anything yet")

        room.say("いつ出せますか")
        room.meeting.ask(.reply)
        #expect(room.panel.cards.first?.isWriting == true)
        await room.until { room.panel.cards.isEmpty }
        #expect(room.problems.count == 2)
        await room.meeting.abandon()
    }

    @Test("A reply that cannot be changed keeps its words")
    func revision() async {
        let room = Room()
        await room.begin()
        room.say("いつ出せますか")
        room.meeting.ask(.reply)
        await room.until { room.panel.cards.first?.isWriting == false }
        guard let id = room.panel.cards.first?.id else { return }

        room.brain.answers.withLock { $0.card = "金曜までに確認します" }
        room.meeting.revise(id, .shorter)
        await room.until { room.panel.cards.first?.isWriting == false }
        #expect(room.panel.cards.first?.text == "金曜までに確認します")

        room.brain.answers.withLock { $0.failure = .offline("") }
        room.meeting.revise(id, .deeper)
        await room.until { room.panel.cards.first?.isWriting == false }
        #expect(room.panel.cards.map(\.text) == ["金曜までに確認します"])
        await room.meeting.abandon()
    }

    @Test("A term is explained by itself, once, and then with a source")
    func term() async {
        let room = Room()
        room.brain.answers.withLock {
            $0.term = #"{"term":"冪等性","explanation":"何度実行しても結果が同じになる性質"}"#
            $0.found = "冪等性とは、同じ操作を繰り返しても結果が変わらない性質です。出典: example.com"
        }
        await room.begin(automation: .questionsAndTerms)
        room.say("この処理は冪等性を担保しているので、途中で失敗してもそのまま再実行して問題ないという整理にしています")
        await room.until { room.panel.cards.contains { $0.ask == .term && !$0.isWriting } }
        let card = room.panel.cards.first { $0.ask == .term }
        #expect(card?.subject == "冪等性" && card?.text.contains("example.com") == true)
        await room.meeting.abandon()
    }

    @Test("At the end the last words count, and the notes are written")
    func notes() async {
        let room = Room()
        room.brain.answers.withLock {
            $0.notes = #"{"summary":"リリース日を決めた","decisions":["金曜に出す"],"tasks":[{"what":"告知文を書く","who":"佐藤","due":null}],"openQuestions":[]}"#
        }
        await room.begin()
        room.say("金曜に出しましょう")
        room.start(saying: "では告知文は佐藤さんが", .microphone)
        await room.meeting.end()
        #expect(room.panel.phase == .finished)
        #expect(room.panel.lines.last?.text == "では告知文は佐藤さんが" && room.panel.lines.contains { !$0.isFinal } == false)
        #expect(room.panel.minutes.contains("リリース日を決めた"))
        #expect(room.panel.minutes.contains("- 金曜に出す"))
        #expect(room.panel.minutes.contains("- **佐藤**: 告知文を書く"))
        await room.until { room.open.isEmpty && room.loans == 0 }
    }

    @Test("Without the network there are still the notes made so far, and the words")
    func notesFail() async {
        let room = Room()
        room.brain.answers.withLock { $0.failure = .offline("") }
        await room.begin()
        room.say("金曜に出しましょう")
        await room.meeting.end()
        #expect(room.panel.phase == .finished && room.problems.count == 1)
        #expect(room.panel.lines.count == 1)
    }

    @Test("In one room there is one ear, and nobody counts as the user")
    func inPerson() async {
        let room = Room()
        await room.begin(inPerson: true)
        #expect(room.open == [.microphone])
        room.say("いつ出せますか", .microphone)
        #expect(room.panel.lines.map(\.speaker) == [.them])
        await room.meeting.abandon()
    }

    @Test("Another language is listened to at once, and the microphone is lent only once")
    func language() async {
        let room = Room()
        await room.begin()
        room.start(saying: "So the next thing")
        room.panel.language = .korean
        room.meeting.adapt(listensAnew: true)
        await room.until { room.locales.count == 4 }
        #expect(room.locales.suffix(2) == ["ko-KR", "ko-KR"])
        #expect(room.loans == 1)
        #expect(room.panel.lines.contains { !$0.isFinal } == false)
        await room.meeting.abandon()
        #expect(room.loans == 0)
    }
}

@Suite("Meeting words")
@MainActor
struct MeetingWordsTests {
    @Test("Notes leave out what there is nothing to say about")
    func minutes() {
        var notes = MeetingNotes()
        notes.summary = "まとめ"
        notes.tasks = [.init(what: "送る", who: nil, due: "金曜")]
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let text = MeetingWords.minutes(notes, terms: ["SLO: 目標値"], from: start, to: start.addingTimeInterval(1800))
        #expect(text.components(separatedBy: "\n### ").count == 3, "tasks and terms, but no decisions and no open questions")
        #expect(text.contains("- 送る") && text.contains("- SLO: 目標値") && text.contains("まとめ"))
    }

    @Test("Preferences survive a relaunch")
    func preferences() throws {
        let name = "mca.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(MeetingPreferences.load(from: defaults) == MeetingPreferences())
        let chosen = MeetingPreferences(isIntroduced: true, automation: .manual, language: .korean, isInPerson: true, about: "インフラ担当")
        chosen.save(to: defaults)
        #expect(MeetingPreferences.load(from: defaults) == chosen)
    }

    @Test("suggest evaluates the decision gate exactly once via skipDecisionGate")
    func suggestSkipsDuplicateDecisionGate() async {
        struct CountingDecision: TypeSafeEvaluating {
            let count = OSAllocatedUnfairLock(initialState: 0)
            let shouldReply: Float
            func evaluate(request: TypeSafeClient.EvaluationRequest) async throws -> TypeSafeClient.EvaluationResponse {
                count.withLock { $0 += 1 }
                let json = #"{"model":"gemini-decision-2","answers":{"needs_reply":{"type":"noul","noul":\#(shouldReply)},"refers_to_screen":{"type":"noul","noul":0.0}}}"#
                return try JSONDecoder().decode(TypeSafeClient.EvaluationResponse.self, from: Data(json.utf8))
            }
        }

        // Case 1: shouldReply false -> 1 decision call, 0 model requests, 0 cards.
        let skipBrain = FakeModel()
        let skipPanel = MeetingPanelModel()
        let skipDecision = CountingDecision(shouldReply: 0.10)
        var skipEars: [SpeechInput.Source: (SpeechListener.Event) -> Void] = [:]
        let skipMeeting = Meeting(
            model: skipPanel,
            engine: OperatorEngine(model: skipBrain, provider: "Google Gemini", decisionClient: skipDecision),
            environment: .init(
                listen: { source, _, _, onEvent in
                    skipEars[source] = onEvent
                    defer { skipEars[source] = nil }
                    try await Task.sleep(for: .seconds(600))
                },
                takePicture: { nil },
                borrowMicrophone: {}, returnMicrophone: {},
                report: { _ in }))
        skipPanel.automation = .questions
        skipMeeting.begin()
        for _ in 0..<3000 where skipEars.count < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(skipEars.count == 2)
        skipEars[.speakers]?(.began)
        skipEars[.speakers]?(.hearing("いつ出せますか"))
        skipEars[.speakers]?(.said("いつ出せますか"))
        skipEars[.speakers]?(.ended)
        for _ in 0..<3000 where skipDecision.count.withLock({ $0 }) < 1 { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(skipDecision.count.withLock { $0 } == 1)
        #expect(skipBrain.answers.withLock { $0.requests.isEmpty })
        #expect(skipPanel.cards.isEmpty)
        await skipMeeting.abandon()

        // Case 2: shouldReply true -> 1 decision call (not 2, proving skipDecisionGate: true), 1 card.
        let replyBrain = FakeModel()
        let replyPanel = MeetingPanelModel()
        let replyDecision = CountingDecision(shouldReply: 0.90)
        var replyEars: [SpeechInput.Source: (SpeechListener.Event) -> Void] = [:]
        let replyMeeting = Meeting(
            model: replyPanel,
            engine: OperatorEngine(model: replyBrain, provider: "Google Gemini", decisionClient: replyDecision),
            environment: .init(
                listen: { source, _, _, onEvent in
                    replyEars[source] = onEvent
                    defer { replyEars[source] = nil }
                    try await Task.sleep(for: .seconds(600))
                },
                takePicture: { nil },
                borrowMicrophone: {}, returnMicrophone: {},
                report: { _ in }))
        replyPanel.automation = .questions
        replyMeeting.begin()
        for _ in 0..<3000 where replyEars.count < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(replyEars.count == 2)
        replyEars[.speakers]?(.began)
        replyEars[.speakers]?(.hearing("いつ出せますか"))
        replyEars[.speakers]?(.said("いつ出せますか"))
        replyEars[.speakers]?(.ended)
        for _ in 0..<3000 where replyPanel.cards.first?.isWriting != false { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(replyPanel.cards.count == 1)
        #expect(replyDecision.count.withLock { $0 } == 1)
        #expect(replyBrain.answers.withLock { $0.requests.count } == 1)
        await replyMeeting.abandon()
    }
}

@Suite("Operator state")
struct OperatorStateTests {
    @Test("One thing is said at a time: the user's words, a question, the work, why it stopped, getting ready")
    func order() {
        var state = OperatorState()
        #expect(state.status == .ready)
        state.preparing = "準備"
        #expect(state.status == .preparing("準備"))
        state.paused = "止めました"
        #expect(state.status == .paused("止めました"))
        state.isWorking = true
        state.doing = "メールを開いて"
        #expect(state.status == .thinking("メールを開いて"))
        state.isActing = true
        #expect(state.status == .acting("メールを開いて"))
        state.asking = "確認してください"
        #expect(state.status == .paused("確認してください"))
        state.hearing = "やめて"
        #expect(state.status == .hearing("やめて"))
    }

    @Test("Ending the work leaves nothing of it behind")
    func end() {
        var state = OperatorState(isWorking: true, isActing: true, doing: "クリック")
        state.endWork()
        #expect(state == OperatorState())
    }
}
