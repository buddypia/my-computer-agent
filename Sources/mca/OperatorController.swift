import AppKit
import MCACore
import MCAPerception
import MCAPresentation
import MCAReasoning
import MCASensing
import OSLog

/// A model to operate with, and whose it is.
struct OperatorEngine {
    var model: any OperatorModel
    /// The company, as the user knows it.
    var provider: String
    /// Where more credit is bought.
    var billing: URL?
    /// Decision client matching the chosen operator provider (Google Gemini only).
    var decisionClient: (any TypeSafeEvaluating)? = nil

    /// The first model on the route for screens that has a key: Gemini, unless the user's
    /// configuration says otherwise. One with a client made for this goes before one without.
    @MainActor
    static func available(from router: ModelRouter, credentials: CredentialStore = CredentialStore()) -> OperatorEngine? {
        search: for route in router.usableChain(for: .vision) {
            switch route.provider {
            // Gemini 2 takes no picture in the result of a call, which is where the client puts it.
            // It goes the general way: the screen must not end up with a company further down.
            case "gemini" where route.model.hasPrefix("gemini-2"): break search
            case "gemini": return gemini(route.model) { credentials.key(for: "gemini") }
            case "openai-compatible": return openAI { credentials.key(for: "openai-compatible") }
            default: continue
            }
        }
        return RoutedOperatorModel(router: router).map { model in
            OperatorEngine(
                model: model,
                provider: SettingsModel.providers.first { $0.id == model.provider }?.title ?? model.provider,
                decisionClient: model.provider == "gemini"
                    ? SystemOneBackend.geminiDecisionClient(apiKey: credentials.key(for: "gemini"))
                    : nil)
        }
    }

    /// For the command line: on the key that was handed over, or else what the app would use.
    @MainActor
    static func forCommand(key: String?) -> OperatorEngine? {
        guard let key else {
            let configuration = (try? AgentConfiguration.load()) ?? AgentConfiguration()
            return available(from: ModelRouter(policy: configuration.routing, credentials: CredentialStore()))
        }
        // Anthropic's begin like OpenAI's. No key may go to a company it is not from.
        if key.hasPrefix("sk-ant-") { return nil }
        return key.hasPrefix("sk-") ? openAI { key } : gemini(RoutingPolicy.currentGeminiModel) { key }
    }

    private static func gemini(_ model: String, key: @escaping @Sendable () -> String?) -> OperatorEngine {
        OperatorEngine(
            model: GeminiOperatorModel(model: model, key: key), provider: "Google Gemini",
            billing: URL(string: "https://aistudio.google.com/billing"),
            decisionClient: SystemOneBackend.geminiDecisionClient(apiKey: key()))
    }

    private static func openAI(key: @escaping @Sendable () -> String?) -> OperatorEngine {
        OperatorEngine(
            model: OpenAIResponsesSocket(key: key), provider: "OpenAI",
            billing: URL(string: "https://platform.openai.com/settings/organization/billing"))
    }
}

/// Everything that is going on at once, and the one thing the bar says about it.
struct OperatorState: Equatable {
    /// What is being said right now. Empty from the first sound to the first word.
    var hearing: String?
    /// What the user has to decide.
    var asking: String?
    var isWorking = false
    /// An input is on its way.
    var isActing = false
    /// The request, and then the latest step.
    var doing = ""
    /// Why the work was put down.
    var paused: String?
    var preparing: String?

    var status: OperatorPillModel.Status {
        if let hearing { return .hearing(hearing) }
        if let asking { return .paused(asking) }
        if isWorking { return isActing ? .acting(doing) : .thinking(doing) }
        if let paused { return .paused(paused) }
        if let preparing { return .preparing(preparing) }
        return .ready
    }

    mutating func endWork() {
        isWorking = false
        isActing = false
        doing = ""
    }
}

/// Runs the operator: the pill, the microphone, the conversation, and the brakes.
///
/// Speaking and typing lead into the same conversation. It outlives the pill by a few
/// minutes, so that "and now the other one" still works after a look at something else.
@MainActor
final class OperatorController {
    /// What it needs from the rest of the app.
    struct Environment {
        var makeEngine: () -> OperatorEngine?
        var actsWithoutAsking: () -> Bool
        /// In a meeting the microphone is taken, and what others say must not start anything.
        var isInMeeting: () -> Bool
        /// What was said in the running or the last meeting.
        var meeting: () -> String?
        /// Whoever else is listening lets go of the microphone, and takes it back.
        var borrowMicrophone: () async -> Void
        var returnMicrophone: () async -> Void
        var openSettings: (SettingsTab) -> Void
    }

    private enum Signal: Sendable {
        case event(OperatorEvent)
        /// Everything the stopped turn had to say has come before this.
        case stopped
    }

    /// A question the session is waiting on.
    private struct Asked {
        let id: UUID
        let about: SpokenCommand.Question
        let reply: CheckedContinuation<Bool, Never>
        let since = ContinuousClock.now
        let countdown: Double?
        var timer: Task<Void, Never>?
    }

    private static let log = Logger(subsystem: "com.buddypia.mca", category: "Operator")

    private let environment: Environment
    private let pill = OperatorPillModel()
    private let panels: OperatorPanels
    private let monitor = HumanInputMonitor()
    private var state = OperatorState() { didSet { if state != oldValue { show() } } }
    /// Whether the user's hand on the mouse is an interruption.
    private var watch = HumanInputMonitor.Watch.nothing { didSet { if watch != oldValue { monitor.watch(watch) } } }

    private var engine: OperatorEngine?
    private var session: OperatorSession?
    /// The settings changed since the session was made.
    private var isStale = false
    private let signals: AsyncStream<Signal>.Continuation
    /// Requests and stops reach the session in the order the user made them.
    private var queue: Task<Void, Never>?
    private var stopping = 0
    private var stoppedAt: ContinuousClock.Instant?
    private var asked: Asked?
    private var listening: Task<Void, Never>?
    private var idling: Task<Void, Never>?
    private var retiring: Task<Void, Never>?
    private var remedy: OperatorWords.Problem.Place?

    var isWorking: Bool { state.isWorking }
    var isOpen: Bool { panels.isVisible }

    init(environment: Environment) {
        self.environment = environment
        panels = OperatorPanels(model: pill)
        let (stream, continuation) = AsyncStream<Signal>.makeStream()
        signals = continuation

        pill.onStop = { [weak self] in self?.stop() }
        pill.onResume = { [weak self] in self?.submit(localized("Go on.", "続けて。", "계속해.")) }
        pill.onClose = { [weak self] in self?.close() }
        pill.onType = { [weak self] in self?.type() }
        pill.onToggleListening = { [weak self] in
            guard let self else { return }
            pill.isListening ? stopListening() : listen()
        }
        pill.onAnswer = { [weak self] yes in self?.decide(yes) }
        pill.onClearMarks = { [weak self] in self?.panels.clearMarks() }
        pill.onRemedy = { [weak self] in self?.followRemedy() }
        panels.onSubmit = { [weak self] text in self?.obey(text) }
        panels.onTyping = { [weak self] typing in self?.typingChanged(typing) }
        monitor.onTakeover = { [weak self] in
            self?.pause(localized("Yours — I stopped", "操作をお返ししました", "직접 조작하시도록 멈췄어요"))
        }
        monitor.onDoubleEscape = { [weak self] in
            guard let self else { return }
            state.isWorking ? stop() : close()
        }
        Task { [weak self] in
            for await signal in stream { self?.received(signal) }
        }
    }

    // MARK: - From outside

    /// The one shortcut: opens it and listens, stops what is running, or puts it away.
    func toggle() {
        if state.isWorking { return stop() }
        if environment.isInMeeting() { return type() }
        if panels.isVisible, pill.isListening { return close() }
        if open() { listen() }
    }

    func type() {
        guard open() else { return }
        panels.openInput(prompt: localized(
            "Ask about the screen, or say what to do", "画面について聞く、または頼みたいことを書く", "화면에 대해 묻거나 할 일을 적으세요"))
    }

    /// Ends the work, not the conversation.
    func stop() { pause(localized("Stopped", "止めました", "멈췄어요")) }

    func close() {
        if state.isWorking { stop() }
        stopListening()
        idling?.cancel()
        monitor.stop()
        panels.hide()
        pill.answer = nil
        retiring?.cancel()
        retiring = Task {
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled { retireSession() }
        }
    }

    /// Turns the microphone off, and returns when it is free for somebody else.
    func yieldMicrophone() async {
        stopListening()
        await listening?.value
    }

    /// Takes effect with the next request.
    func settingsChanged() { isStale = true }

    func shutDown() async {
        close()
        await queue?.value
        await session?.close()
        await listening?.value
    }

    // MARK: - Opening

    /// - Returns: whether there is anything to work with.
    private func open() -> Bool {
        retiring?.cancel()
        if !panels.isVisible {
            state = OperatorState()
            show()
            panels.show()
            monitor.start()
        }
        stayAwhile()
        guard let session = currentSession() else {
            report(OperatorWords.problem(.noKey, with: nil))
            return false
        }
        guard CGPreflightScreenCaptureAccess() else {
            report(OperatorWords.problem(.screenUnavailable(""), with: engine))
            return false
        }
        if !state.isWorking { Task { await session.getReady() } }
        return true
    }

    private func currentSession() -> OperatorSession? {
        if let session, !isStale || state.isWorking { return session }
        retireSession()
        isStale = false
        guard let engine = environment.makeEngine() else { return nil }
        self.engine = engine
        session = OperatorSession(
            model: engine.model,
            desktop: MacDesktop(makeWay: { [weak self] point in await self?.makeWay(for: point) }),
            settings: .init(actsWithoutAsking: environment.actsWithoutAsking()),
            meeting: { @MainActor [weak self] in self?.environment.meeting() },
            confirm: { [weak self] request in await self?.confirm(request) ?? false },
            emit: { [signals] in signals.yield(.event($0)) })
        return session
    }

    private func makeWay(for point: CGPoint) async {
        panels.follow(point)
        await panels.makeWay(for: point)
    }

    private func retireSession() {
        guard let old = session else { return }
        session = nil
        Task { await old.close() }
    }

    // MARK: - Requests

    /// Something the user said or wrote, in full.
    private func obey(_ words: String, spoken: Bool = false) {
        stayAwhile()
        switch SpokenCommand.parse(words, answering: asked?.about, marksVisible: pill.hasMarks) {
        case .approve: decide(true, inWords: true)
        case .decline: decide(false)
        case .clearMarks: panels.clearMarks()
        case .stop where state.isWorking: stop()
        // People say it twice.
        case .stop where stoppedAt.map { ContinuousClock.now - $0 < .seconds(3) } == true: break
        // Somebody who says "uh-huh" at what they see has not changed their mind, nor asked for anything.
        case .resume where state.isWorking: break
        case .request(let text) where spoken && MeetingQuestion.isSmallTalk(text) && (state.isWorking || !hasAsked): break
        case .stop, .resume: submit(words)
        case .request(let text): submit(text)
        }
    }

    /// Whether "yes" would answer the last thing it said.
    private var hasAsked: Bool { pill.answer.map { !$0.isProblem && MeetingQuestion.asks(String($0.text.suffix(80))) } ?? false }

    /// Replaces whatever is running: a correction is a request like any other.
    private func submit(_ request: String) {
        guard let session = currentSession() else { return report(OperatorWords.problem(.noKey, with: nil)) }
        answer(false)
        pill.answer = nil
        idling?.cancel()
        state.paused = nil
        state.isWorking = true
        state.isActing = false
        state.doing = request
        enqueue { await session.submit(request) }
    }

    private func pause(_ why: String) {
        guard state.isWorking, let session else { return }
        answer(false)
        stopping += 1
        stoppedAt = .now
        state.endWork()
        state.paused = why
        enqueue { [signals] in
            await session.stop()
            signals.yield(.stopped)
        }
        stayAwhile()
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task {
            await previous?.value
            await work()
        }
    }

    // MARK: - What the session reports

    private func received(_ signal: Signal) {
        switch signal {
        case .stopped: stopping -= 1
        case .event(let event) where stopping == 0: happened(event)
        // About something the user has already put an end to.
        case .event: break
        }
    }

    private func happened(_ event: OperatorEvent) {
        switch event {
        case .thinking:
            state.isWorking = true
            state.isActing = false
        case .acting(let action):
            state.isActing = true
            state.doing = OperatorWords.doing(action)
            // They point at places on a screen that is about to change.
            if case .search = action {} else { panels.clearMarks() }
        case .replying(let text):
            pill.answer = .init(text: text)
        case .finished(let text):
            state.endWork()
            pill.answer = .init(text: text.isEmpty ? localized("Done.", "完了しました。", "완료했습니다.") : text)
            stayAwhile()
        case .failed(let failure):
            Self.log.error("Failed: \(String(describing: failure), privacy: .public)")
            state.endWork()
            report(OperatorWords.problem(failure, with: engine))
            stayAwhile()
        case .marked(let marks):
            panels.show(marks.map { OperatorMark(rect: $0.rect, label: $0.label) })
        }
    }

    private func report(_ problem: OperatorWords.Problem) {
        pill.answer = .init(text: problem.text, isProblem: true, remedy: problem.remedy?.title)
        remedy = problem.remedy?.place
    }

    private func followRemedy() {
        switch remedy {
        case .settings(let tab): environment.openSettings(tab)
        case .page(let url): NSWorkspace.shared.open(url)
        case nil: break
        }
        close()
    }

    // MARK: - Asking first

    private func confirm(_ request: OperatorConfirmationRequest) async -> Bool {
        answer(false)
        let question = OperatorWords.question(request)
        let id = question.id
        let about: SpokenCommand.Question = if case .openURL = request.action { .opening } else { .doing(request.effect) }
        // Time to read it as well.
        let reading = min(Double(max(question.detail.count - 80, 0)) / 20, 7.5)
        let countdown: Double? = if case .countdown(let seconds) = request.kind { seconds + reading } else { nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                asked = Asked(id: id, about: about, reply: reply, countdown: countdown)
                pill.question = question
                state.asking = question.canBeSpoken
                    ? localized("Please check this", "確認してください", "확인해 주세요")
                    : localized("Please press a button", "ボタンで答えてください", "버튼으로 답해 주세요")
                startCountdown()
            }
        } onCancel: {
            Task { @MainActor in self.answer(false, to: id) }
        }
    }

    /// - Parameter inWords: that is not enough to spend money.
    private func decide(_ yes: Bool, inWords: Bool = false) {
        guard let asked, let question = pill.question else { return }
        // Nobody can have read it yet; the press or the word was meant for something else.
        if yes, ContinuousClock.now - asked.since < .milliseconds(500) || (inWords && !question.canBeSpoken) { return }
        answer(yes)
        setSpeaking(false)
    }

    private func answer(_ yes: Bool, to id: UUID? = nil) {
        guard let asked, id == nil || id == asked.id else { return }
        self.asked = nil
        asked.timer?.cancel()
        pill.question = nil
        state.asking = nil
        asked.reply.resume(returning: yes)
    }

    /// Not while the user is saying or writing something: it may well be "no".
    private func startCountdown() {
        guard let asked, let seconds = asked.countdown, asked.timer == nil, state.hearing == nil, !pill.isTyping else { return }
        let now = Date()
        pill.question?.countdown = now...now.addingTimeInterval(seconds)
        self.asked?.timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { answer(true, to: asked.id) }
        }
    }

    private func holdCountdown() {
        asked?.timer?.cancel()
        asked?.timer = nil
        pill.question?.countdown = nil
    }

    // MARK: - Listening

    private func listen() {
        guard !pill.isListening else { return }
        guard !environment.isInMeeting() else {
            return report(.init(text: localized(
                "The meeting assistant has the microphone. Type your request instead.",
                "マイクは会議アシスタントが使っています。文字で頼んでください。",
                "마이크는 회의 도우미가 쓰고 있습니다. 글자로 요청해 주세요.")))
        }
        pill.isListening = true
        show()
        let previous = listening
        listening = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            state.preparing = localized("Turning on the microphone…", "マイクを準備しています…", "마이크를 준비하는 중…")
            await environment.borrowMicrophone()
            do {
                try await SpeechInput.listen(
                    to: .microphone,
                    onPreparing: { self.state.preparing = $0 },
                    onEvent: { self.heard($0) })
            } catch where !Task.isCancelled {
                Self.log.error("Cannot listen: \(String(describing: error), privacy: .public)")
                stopListening()
                report(OperatorWords.microphoneProblem(error))
            } catch {}
            await environment.returnMicrophone()
        }
    }

    private func stopListening() {
        guard pill.isListening else { return }
        listening?.cancel()
        pill.isListening = false
        pill.level = 0
        state.hearing = nil
        state.preparing = nil
        setSpeaking(false)
        startCountdown()
        show()
    }

    private func heard(_ event: SpeechListener.Event) {
        // The last words may still arrive after the microphone was turned off.
        guard pill.isListening else { return }
        switch event {
        case .level(let level): pill.level = level
        case .began:
            state.hearing = ""
            holdCountdown()
            stayAwhile()
            setSpeaking(true)
            if !state.isWorking, let session { Task { await session.getReady() } }
        case .hearing(let words): state.hearing = words
        case .said(let words):
            state.hearing = nil
            obey(words, spoken: true)
        case .ended:
            state.hearing = nil
            setSpeaking(false)
            startCountdown()
        case .lost: break
        }
    }

    private func setSpeaking(_ speaking: Bool) {
        guard let session else { return }
        Task { await session.setUserSpeaking(speaking) }
    }

    private func typingChanged(_ typing: Bool) {
        if let session { Task { await session.setUserTyping(typing) } }
        typing ? holdCountdown() : startCountdown()
        show()
        stayAwhile()
        // Opened for writing, and then nothing was written.
        if !typing { Task { if isUnused { close() } } }
    }

    private var isUnused: Bool {
        !state.isWorking && !pill.isListening && !pill.isTyping && pill.draft.isEmpty && pill.answer == nil && state.paused == nil
            && !pill.hasMarks
    }

    // MARK: - Showing

    private func show() {
        pill.status = state.status
        pill.isWorking = state.isWorking
        pill.hint = if pill.isListening {
            localized("What shall I do?", "どうしますか？話しかけてください", "무엇을 할까요? 말씀하세요")
        } else if environment.isInMeeting() {
            localized("Type what you need", "文字で頼んでください", "글자로 요청하세요")
        } else {
            localized("Type or turn on the microphone", "文字かマイクで頼んでください", "글자나 마이크로 요청하세요")
        }
        watch = if !state.isWorking || pill.isTyping {
            .nothing
        } else if let asked {
            // It waits for them, or goes ahead without them.
            asked.countdown == nil ? .nothing : .clicksAndKeys
        } else {
            // Somebody else in the room may be the one who is talking.
            state.hearing == nil ? .everything : .clicksAndKeys
        }
    }

    /// Turns the microphone off, and then goes away, when nobody has wanted anything for a while.
    private func stayAwhile() {
        idling?.cancel()
        idling = Task {
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled else { return }
            if state.isWorking || pill.isTyping { return stayAwhile() }
            stopListening()
            if !isUnused { try? await Task.sleep(for: .seconds(210)) }
            if !Task.isCancelled { close() }
        }
    }
}
