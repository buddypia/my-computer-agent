import AppKit
import MCACore
import MCAPresentation

/// How the user wants meetings listened to, remembered across launches.
struct MeetingPreferences: Codable, Equatable {
    private static let key = "meeting"

    /// The introduction has been read, and a meeting started from it.
    var isIntroduced = false
    var automation = MeetingTrigger.Automation.questionsAndTerms
    var language: Language?
    var isInPerson = false
    var about = ""

    static func load(from defaults: UserDefaults) -> MeetingPreferences {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(MeetingPreferences.self, from: $0) } ?? MeetingPreferences()
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

/// Starts and ends meetings, one at a time, and shows their panel.
@MainActor
final class MeetingController {
    /// What it needs from the rest of the app.
    struct Environment {
        var makeEngine: () -> OperatorEngine?
        var takePicture: () async -> Data?
        var borrowMicrophone: () async -> Void
        var returnMicrophone: () async -> Void
        var openSettings: (SettingsTab) -> Void
        var defaults = UserDefaults.standard
    }

    private let environment: Environment
    private let model = MeetingPanelModel()
    private let panel: MeetingPanel
    private var meeting: Meeting?
    private var preferences: MeetingPreferences {
        didSet { if preferences != oldValue { preferences.save(to: environment.defaults) } }
    }
    private var remedy: (() -> Void)?

    /// When the running meeting began.
    var since: Date? { model.phase == .listening ? model.since : nil }
    /// The last meeting's, until the next one begins.
    var hasNotes: Bool { model.phase == .finishing || model.phase == .finished }

    init(environment: Environment) {
        self.environment = environment
        panel = MeetingPanel(model: model)
        preferences = .load(from: environment.defaults)
        model.automation = preferences.automation
        model.language = preferences.language ?? Localization.shared.speechLanguage ?? .english
        model.isInPerson = preferences.isInPerson
        model.about = preferences.about

        model.onStart = { [weak self] in self?.start() }
        model.onEnd = { [weak self] in self?.end() }
        model.onClose = { [weak self] in self?.panel.hide() }
        model.onAsk = { [weak self] in self?.meeting?.ask($0) }
        model.onRevise = { [weak self] in self?.meeting?.revise($0, $1) }
        model.onRemedy = { [weak self] in self?.remedy?() }
        model.onPreferences = { [weak self] in self?.preferencesChanged() }
    }

    // MARK: - From outside

    /// The one shortcut: starts, and ends. The notes that follow are put away with it as well.
    func toggle() {
        if model.phase == .listening { end() } else if panel.isVisible { panel.hide() } else { open() }
    }

    /// Starts a meeting, after an introduction the first time. The next one is started from the
    /// panel: it takes the place of the last one's notes, and there is no other copy of them.
    func open() {
        if model.phase == .introducing {
            if preferences.isIntroduced { start() } else { introduce() }
        }
        panel.show()
    }

    func reply() {
        if model.phase == .listening { meeting?.ask(.reply) } else { open() }
    }

    func showNotes() { if hasNotes { panel.show() } }

    /// What was said in the running or the last meeting, and what came of it.
    var record: String? {
        guard !model.lines.isEmpty else { return nil }
        return "\(meeting?.notesSoFar ?? model.minutes)\n\n\(model.transcript.suffix(12_000))"
    }

    func shutDown() async {
        if model.phase == .listening { await meeting?.abandon() }
        panel.hide()
    }

    // MARK: - One meeting after another

    private func introduce() {
        model.phase = .introducing
        model.provider = environment.makeEngine()?.provider ?? model.provider
    }

    private func start() {
        remember()
        model.notice = nil
        model.isEditingAbout = false
        guard let engine = environment.makeEngine() else {
            introduce()
            return report(MeetingWords.noKey)
        }
        preferences.isIntroduced = true
        let meeting = Meeting(model: model, engine: engine, environment: .init(
            takePicture: environment.takePicture, borrowMicrophone: environment.borrowMicrophone,
            returnMicrophone: environment.returnMicrophone, report: { [weak self] in self?.report($0) }))
        self.meeting = meeting
        meeting.begin()
        model.notice = .init(text: MeetingWords.haveYouTold, remedy: MeetingWords.copyNotice)
        remedy = { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(MeetingPanelModel.announcement, forType: .string)
            self?.model.notice = nil
        }
    }

    private func end() {
        guard let meeting else { return }
        self.meeting = nil
        model.notice = nil
        model.isCompact = false
        Task { await meeting.end() }
    }

    private func preferencesChanged() {
        let old = preferences
        remember()
        guard preferences != old else { return }
        meeting?.adapt(listensAnew: preferences.language != old.language || preferences.isInPerson != old.isInPerson)
    }

    private func remember() {
        preferences = MeetingPreferences(
            isIntroduced: preferences.isIntroduced, automation: model.automation, language: model.language,
            isInPerson: model.isInPerson, about: model.about)
    }

    private func report(_ problem: OperatorWords.Problem) {
        model.notice = .init(text: problem.text, remedy: problem.remedy?.title)
        remedy = { [weak self] in
            switch problem.remedy?.place {
            case .settings(let tab): self?.environment.openSettings(tab)
            case .page(let url): NSWorkspace.shared.open(url)
            case nil: break
            }
        }
    }
}
