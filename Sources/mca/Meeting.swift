import Foundation
import MCACore
import MCAPerception
import MCAPresentation
import MCAReasoning
import OSLog

/// One meeting: an ear for the user, one for everybody else, and what is made of their words.
///
/// Suggestions, terms and notes each go their own way, so that none of them waits for another
/// and the listening waits for none.
@MainActor
final class Meeting {
    typealias Card = MeetingPanelModel.Card
    typealias Listen = @MainActor (
        _ source: SpeechInput.Source, _ locale: Locale, _ onPreparing: @escaping @MainActor (String?) -> Void,
        _ onEvent: @escaping @MainActor (SpeechListener.Event) -> Void
    ) async throws -> Void

    /// What it needs from the rest of the app.
    struct Environment {
        var listen: Listen = { source, locale, onPreparing, onEvent in
            try await SpeechInput.listen(
                to: source, locale: locale, silence: Meeting.silence, onPreparing: onPreparing, onEvent: onEvent)
        }
        /// What is on the screen.
        var takePicture: () async -> Data?
        /// Whoever else is listening lets go of the microphone, and takes it back.
        var borrowMicrophone: () async -> Void
        var returnMicrophone: () async -> Void
        /// Something the user has to put right.
        var report: (OperatorWords.Problem) -> Void
    }

    /// People in a meeting pause longer than somebody giving an order.
    static let silence = 0.45
    /// From the end of a voice to the news of it: the silence, and the recogniser settling its last words.
    private static let lag = silence + 0.15
    private static let log = Logger(subsystem: "com.buddypia.mca", category: "Meeting")

    private let model: MeetingPanelModel
    private let engine: OperatorEngine
    private let environment: Environment
    private var advisor: MeetingAdvisor
    private var transcript = MeetingTranscript() { didSet { model.lines = transcript.lines } }
    private var trigger: MeetingTrigger
    private var notes = MeetingNotes()
    /// The last line the notes know about.
    private var noted = 0
    private var begunAt: [MeetingSpeaker: Date] = [:]
    private var hasHeardTheOthers = false
    private var trouble: OperatorFailure?
    private var isOver = false

    private var ears: [Task<Void, Never>] = []
    private var ticking: Task<Void, Never>?
    // What nobody asked for. One of each at a time.
    private var suggesting: Task<Void, Never>?
    private var explaining: Task<Void, Never>?
    private var noting: Task<Void, Never>?

    init(model: MeetingPanelModel, engine: OperatorEngine, environment: Environment) {
        self.model = model
        self.engine = engine
        self.environment = environment
        advisor = Self.advisor(engine, model)
        trigger = MeetingTrigger(automation: model.automation)
        model.cards = []
        model.lines = []
        model.minutes = ""
        model.since = Date()
        model.phase = .listening
    }

    private static func advisor(_ engine: OperatorEngine, _ model: MeetingPanelModel) -> MeetingAdvisor {
        var profile = MeetingProfile()
        profile.about = model.about
        return MeetingAdvisor(
            model: engine.model,
            profile: profile,
            language: Localization.shared.language,
            isInPerson: model.isInPerson,
            decisionClient: engine.decisionClient)
    }

    // MARK: - From beginning to end

    func begin() {
        Task { await advisor.getReady() }
        openEars()
        ticking = Task {
            while !Task.isCancelled {
                tick()
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// Stops listening at once, and returns when the notes are written.
    func end() async {
        stop()
        settleWords()
        model.phase = .finishing
        let until = Date()
        if transcript.lines.isEmpty {
            model.minutes = MeetingWords.nothingWasSaid
        } else {
            showNotes(until: until)
            do { notes = try await advisor.minutes(of: transcript, notes: notes) } catch { failed(error) }
            showNotes(until: until)
        }
        model.phase = .finished
        await engine.model.close()
    }

    /// Without the notes. Returns when the microphone is free.
    func abandon() async {
        stop()
        for ear in ears { await ear.value }
        await engine.model.close()
    }

    private func stop() {
        isOver = true
        ears.forEach { $0.cancel() }
        [ticking, suggesting, explaining, noting].forEach { $0?.cancel() }
        model.preparing = nil
        model.myLevel = 0
        model.theirLevel = 0
    }

    private func showNotes(until end: Date) {
        let terms = model.cards.filter { $0.ask == .term && !$0.text.isEmpty }
            .map { $0.text.split(whereSeparator: \.isNewline).joined(separator: " ") }
        model.minutes = MeetingWords.minutes(notes, terms: terms, from: model.since, to: end)
    }

    /// The notes as they are while the meeting goes on.
    var notesSoFar: String { MeetingWords.minutes(notes, terms: [], from: model.since, to: Date()) }

    /// The user changed what is spoken, where, or what the assistant knows about them.
    func adapt(listensAnew: Bool) {
        trigger.automation = model.automation
        advisor = Self.advisor(engine, model)
        if listensAnew { openEars() }
    }

    // MARK: - Listening

    private func openEars() {
        let previous = ears
        previous.forEach { $0.cancel() }
        settleWords()
        let locale = model.language == Localization.shared.speechLanguage ? Localization.shared.speechLocale : model.language.speechLocale
        let heard: [(MeetingSpeaker, SpeechInput.Source)] = model.isInPerson
            ? [(.them, .microphone)] : [(.me, .microphone), (.them, .speakers)]
        ears = heard.map { speaker, source in
            Task {
                for ear in previous { await ear.value }
                if !Task.isCancelled { await listen(to: speaker, from: source, locale) }
            }
        }
    }

    private func listen(to speaker: MeetingSpeaker, from source: SpeechInput.Source, _ locale: Locale) async {
        let isMicrophone = if case .microphone = source { true } else { false }
        if isMicrophone { await environment.borrowMicrophone() }
        do {
            try await environment.listen(
                source, locale,
                { if !self.isOver { self.model.preparing = $0 } },
                { self.heard($0, from: speaker) })
        } catch where !Task.isCancelled {
            Self.log.error("Cannot hear \(speaker.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
            environment.report(MeetingWords.cannotHear(speaker, error))
        } catch {}
        if isMicrophone { await environment.returnMicrophone() }
    }

    private func heard(_ event: SpeechListener.Event, from speaker: MeetingSpeaker) {
        guard !isOver else { return }
        let now = ProcessInfo.processInfo.systemUptime
        switch event {
        case .level(let level):
            if speaker == .me { model.myLevel = level } else { model.theirLevel = level }
        case .began:
            begunAt[speaker] = Date()
            trigger.speech(by: speaker, isActive: true, at: now)
            if speaker == .them, !hasHeardTheOthers {
                hasHeardTheOthers = true
                withdraw(MeetingWords.nothingFromTheOthers)
            }
        case .hearing(let words):
            let line = transcript.hear(words, from: speaker, isFinal: false, at: begunAt[speaker] ?? Date())
            if speaker == .me, line != nil { trigger.userIsHeard() }
        case .said(let words):
            let line = transcript.hear(
                words, from: speaker, isFinal: true, at: begunAt[speaker] ?? Date(), endedAt: Date() - Self.lag)
            begunAt[speaker] = Date()
            if let line { trigger.heard(line, at: now) }
        case .ended:
            transcript.forgetUnfinished(from: speaker)
            trigger.speech(by: speaker, isActive: false, at: now - Self.lag)
        case .lost: break
        }
    }

    /// Nobody will finish what is still being said. Better as it is than not at all.
    private func settleWords() {
        for line in transcript.lines where !line.isFinal {
            transcript.hear(line.text, from: line.speaker, isFinal: true, at: line.startedAt)
        }
        let now = ProcessInfo.processInfo.systemUptime
        for speaker in [MeetingSpeaker.me, .them] { trigger.speech(by: speaker, isActive: false, at: now) }
    }

    // MARK: - Without being asked

    private func tick() {
        switch trigger.next(at: ProcessInfo.processInfo.systemUptime) {
        case .reply(let line): suggest(for: line)
        case .terms: findTerm()
        case .notes: keepNotes()
        case nil: break
        }
        if !hasHeardTheOthers, !model.isInPerson, Date().timeIntervalSince(model.since) > 45 {
            hasHeardTheOthers = true
            environment.report(MeetingWords.nothingFromTheOthers)
        }
    }

    private func suggest(for line: MeetingLine) {
        suggesting?.cancel()
        suggesting = Task {
            let gate: MeetingAdvisor.ReplyGate?
            do {
                gate = try await advisor.evaluateReplyNeed(transcript: transcript, notes: notes, now: Date())
            } catch is CancellationError {
                return
            } catch {
                gate = nil
            }
            guard !Task.isCancelled else { return }
            if let gate, !gate.shouldReply { return }
            let needsPicture = (gate?.refersToScreen ?? false) || MeetingQuestion.refersToScreen(line.text)
            let picture = needsPicture ? await environment.takePicture() : nil
            guard !Task.isCancelled else { return }
            await write(
                Card(.reply, subject: line.text),
                advisor.advise(
                    .replyIfNeeded,
                    transcript: transcript,
                    notes: notes,
                    picture: picture,
                    now: Date(),
                    skipDecisionGate: true))
        }
    }

    private func findTerm() {
        guard explaining == nil else { return }
        explaining = Task {
            defer { explaining = nil }
            do {
                let shown = Set(model.cards.filter { $0.ask == .term }.map(\.subject))
                let found = try await advisor.unfamiliarTerm(in: transcript, excluding: shown, now: Date())
                worked()
                guard let found, !isOver else { return }
                let definition = "\(found.term): \(found.explanation)"
                let card = Card(.term, subject: found.term, text: advisor.unchecked(definition))
                model.cards.append(card)
                let checked = await advisor.check(definition)
                change(card.id) {
                    $0.text = checked ?? $0.text
                    $0.isWriting = false
                }
            } catch { failed(error, isAwaited: false) }
        }
    }

    private func keepNotes() {
        guard noting == nil else { return }
        noting = Task {
            defer { noting = nil }
            let fresh = Array(transcript.lines(after: noted))
            do {
                let updated = try await advisor.updated(notes, with: fresh)
                worked()
                guard !isOver else { return }
                notes = updated
                noted = fresh.last?.id ?? noted
            } catch { failed(error, isAwaited: false) }
        }
    }

    // MARK: - When asked

    func ask(_ ask: MeetingPanelModel.Ask) {
        guard !isOver else { return }
        guard let last = transcript.lines.last(where: { $0.speaker == .them }) ?? transcript.lines.last else {
            return environment.report(MeetingWords.nothingSaidYet)
        }
        let card = Card(ask, subject: ask == .reply ? last.text : "")
        model.cards.append(card)
        if ask == .reply {
            suggesting?.cancel()
            trigger.answeredByHand(at: ProcessInfo.processInfo.systemUptime)
        }
        Task {
            let isAboutScreen = ask == .reply && transcript.lines.suffix(3).contains { MeetingQuestion.refersToScreen($0.text) }
            let picture = isAboutScreen ? await environment.takePicture() : nil
            let words = switch ask {
            case .reply: advise(.reply, picture)
            case .summary: advise(.catchUp)
            case .questions: advise(.nextQuestions)
            case .term: advisor.explain(nil, transcript: transcript, now: Date())
            }
            await write(card, words, isAwaited: true)
        }
    }

    func revise(_ id: Card.ID, _ revision: MeetingPanelModel.Revision) {
        guard !isOver, let card = model.cards.first(where: { $0.id == id }), !card.isWriting else { return }
        change(id) { $0.isWriting = true }
        let how: MeetingAdvisor.Request.Revision = switch revision {
        case .shorter: .shorter
        case .different: .different
        case .deeper: .deeper
        }
        Task { await write(card, advise(.revise(card.text, how)), isAwaited: true) }
    }

    private func advise(_ request: MeetingAdvisor.Request, _ picture: Data? = nil) -> AsyncThrowingStream<String, any Error> {
        advisor.advise(request, transcript: transcript, notes: notes, picture: picture, now: Date())
    }

    // MARK: - Cards

    /// Fills in a card as the words arrive. One that nobody asked for appears with its first words.
    private func write(_ card: Card, _ words: AsyncThrowingStream<String, any Error>, isAwaited: Bool = false) async {
        var isDone = false
        do {
            for try await text in words {
                if !isAwaited, !isOver, !model.cards.contains(where: { $0.id == card.id }) { model.cards.append(card) }
                change(card.id) {
                    $0.text = text
                    if card.ask == .term { $0.subject = Self.term(in: text) }
                }
            }
            isDone = !Task.isCancelled
            if isDone { worked() }
        } catch {
            if !Task.isCancelled { failed(error, isAwaited: isAwaited) }
        }
        change(card.id) {
            $0.isWriting = false
            // Half a sentence is worse than what was there before.
            if !isDone { $0.text = card.text }
        }
        model.cards.removeAll { $0.id == card.id && $0.text.isEmpty }
    }

    private func change(_ id: Card.ID, _ change: (inout Card) -> Void) {
        guard let index = model.cards.firstIndex(where: { $0.id == id }) else { return }
        change(&model.cards[index])
    }

    /// An explanation starts with the term and a colon. One that was checked may not.
    private static func term(in text: String) -> String {
        guard let colon = text.firstIndex(where: { ":：\n".contains($0) }), text[colon] != "\n" else { return "" }
        return String(text[..<colon])
    }

    // MARK: - Trouble

    /// - Parameter isAwaited: somebody is looking at an empty card. Otherwise only what will not go away by itself is news.
    private func failed(_ error: any Error, isAwaited: Bool = true) {
        guard !Task.isCancelled else { return }
        let failure = error as? OperatorFailure ?? .other("\(error)")
        Self.log.error("Failed: \(String(describing: failure), privacy: .public)")
        if !isAwaited {
            if case .other = failure { return }
            if trouble == failure { return }
        }
        trouble = failure
        environment.report(OperatorWords.problem(failure, with: engine))
    }

    private func worked() {
        guard let trouble else { return }
        self.trouble = nil
        withdraw(OperatorWords.problem(trouble, with: engine))
    }

    private func withdraw(_ problem: OperatorWords.Problem) {
        if model.notice?.text == problem.text { model.notice = nil }
    }
}
