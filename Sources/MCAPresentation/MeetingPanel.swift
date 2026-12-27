import AppKit
import MCACore
import SwiftUI

/// What the meeting panel shows. The meeting's controller writes it and handles the buttons.
@MainActor
@Observable
public final class MeetingPanelModel {
    public enum Phase: Equatable {
        /// Says what is going to happen before it happens for the first time.
        case introducing
        case listening
        /// No longer listening; the notes are being written.
        case finishing
        case finished
    }

    public enum Ask: Sendable { case reply, term, summary, questions }
    public enum Revision: Sendable { case shorter, different, deeper }

    /// Something the assistant has to offer.
    public struct Card: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var ask: Ask
        /// The words it answers, or the term it explains.
        public var subject: String
        public var text: String
        public var isWriting = true

        public init(_ ask: Ask, subject: String = "", text: String = "") {
            self.ask = ask
            self.subject = subject
            self.text = text
        }
    }

    /// Something the user has to put right.
    public struct Notice: Equatable {
        public var text: String
        /// The title of the button that helps.
        public var remedy: String?

        public init(text: String, remedy: String? = nil) {
            self.text = text
            self.remedy = remedy
        }
    }

    public var phase = Phase.introducing
    public var since = Date()
    /// What the user has to wait for before anything is heard.
    public var preparing: String?
    /// How loud each side is, 0...1.
    public var myLevel = 0.0
    public var theirLevel = 0.0
    public var notice: Notice?
    /// Oldest first.
    public var cards: [Card] = []
    public var lines: [MeetingLine] = []
    /// Markdown.
    public var minutes = ""
    public var automation = MeetingTrigger.Automation.questionsAndTerms
    /// What is spoken. The recogniser knows one language at a time.
    public var language = Language.english
    /// Everybody is in the room with the user, and heard through the microphone.
    public var isInPerson = false
    /// Who the user is and what the meeting is about, in their words.
    public var about = ""
    public var isEditingAbout = false
    /// Only the newest suggestion, for when the meeting needs the room.
    public var isCompact = false { didSet { onResize() } }
    /// Who receives the words, for the introduction.
    public var provider = "Google Gemini"

    @ObservationIgnored public var onStart: () -> Void = {}
    @ObservationIgnored public var onEnd: () -> Void = {}
    @ObservationIgnored public var onClose: () -> Void = {}
    @ObservationIgnored public var onAsk: (Ask) -> Void = { _ in }
    @ObservationIgnored public var onRevise: (Card.ID, Revision) -> Void = { _, _ in }
    @ObservationIgnored public var onRemedy: () -> Void = {}
    /// The user changed how the meeting is listened to, or what they said about themselves.
    @ObservationIgnored public var onPreferences: () -> Void = {}
    @ObservationIgnored var onResize: () -> Void = {}

    public init() {}

    public var transcript: String {
        lines.map { "\($0.startedAt.formatted(date: .omitted, time: .standard)) \(Self.name(of: $0.speaker)): \($0.text)" }
            .joined(separator: "\n")
    }

    static func name(of speaker: MeetingSpeaker) -> String {
        switch speaker {
        case .me: localized("Me", "自分", "나")
        case .them: localized("Them", "相手", "상대")
        }
    }

    /// For the user to paste into the meeting's chat.
    public static var announcement: String {
        localized(
            "I am using an AI assistant that transcribes this meeting to help me follow it. The audio is not recorded. "
                + "Please tell me if you would rather I did not.",
            "この会議では、内容の理解を助けるために、AIによる文字起こしを利用します。音声は録音しません。差し支えがあればお知らせください。",
            "이 회의에서는 내용 이해를 돕기 위해 AI 받아쓰기를 사용합니다. 음성은 녹음하지 않습니다. 불편하시면 말씀해 주세요.")
    }
}

/// The meeting assistant's window: beside the meeting, never in front of the keyboard.
@MainActor
public final class MeetingPanel {
    private let model: MeetingPanelModel
    private var window: NSPanel?

    public init(model: MeetingPanelModel) {
        self.model = model
        model.onResize = { [weak self] in self?.fit() }
    }

    public var isVisible: Bool { window?.isVisible == true }

    /// Where the user left it, as long as there is still a display there.
    public func show() {
        let panel = window ?? makeWindow()
        if window == nil || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { place(panel) }
        window = panel
        panel.orderFrontRegardless()
    }

    public func hide() { window?.orderOut(nil) }

    private func makeWindow() -> NSPanel {
        let panel = MeetingWindow(
            contentRect: NSRect(origin: .zero, size: MeetingPanelView.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.configureAsOverlay()
        // Only a text field needs the keyboard. It belongs to the meeting otherwise.
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.contentView = FirstMouseHostingView(rootView: MeetingPanelView(model: model))
        return panel
    }

    /// The top right corner of the display the pointer is on.
    private func place(_ panel: NSPanel) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main
        guard let area = screen?.visibleFrame else { return }
        let size = CGSize(width: MeetingPanelView.size.width, height: height(on: screen))
        panel.setFrame(NSRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    /// The top edge stays where it is.
    private func fit() {
        guard let window else { return }
        var frame = window.frame
        let height = height(on: window.screen)
        frame.origin.y += frame.height - height
        frame.size.height = height
        window.setFrame(frame, display: true)
    }

    private func height(on screen: NSScreen?) -> CGFloat {
        let full = MeetingPanelView.size.height
        return model.isCompact ? MeetingPanelView.compactHeight : min(full, screen?.visibleFrame.height ?? full)
    }
}

private final class MeetingWindow: OperatorOverlayPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - The panel

struct MeetingPanelView: View {
    /// Including the margin the shadow is drawn in.
    static let size = CGSize(width: 432, height: 680)
    static let compactHeight: CGFloat = 268
    private static let margin: CGFloat = 20
    private static let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    @Bindable var model: MeetingPanelModel
    @State private var showsTranscript = false

    var body: some View {
        VStack(spacing: 0) {
            MeetingHeader(model: model)
            Divider()
            if let notice = model.notice {
                NoticeRow(notice: notice, onRemedy: model.onRemedy) { model.notice = nil }
                Divider()
            }
            switch model.phase {
            case .introducing: MeetingIntroduction(model: model)
            case .listening:
                if model.isEditingAbout {
                    AboutEditor(model: model)
                } else if showsTranscript, !model.isCompact {
                    TranscriptView(lines: model.lines)
                } else {
                    Suggestions(model: model)
                }
                if !model.isCompact {
                    Divider()
                    LatestWords(model: model, isExpanded: $showsTranscript)
                    MeetingButtons(ask: model.onAsk)
                }
            case .finishing, .finished: MeetingMinutes(model: model)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(Self.shape)
        .background { PanelBackground(shape: Self.shape) }
        .padding(Self.margin)
        .frame(width: Self.size.width)
    }
}

/// What to say first, then the terms, then what is no longer needed.
private struct Suggestions: View {
    /// More than these are a glossary rather than a hint.
    private static let freshTerms = 3

    let model: MeetingPanelModel
    @State private var showsEarlier = false

    var body: some View {
        let terms = model.cards.filter { $0.ask == .term }.suffix(Self.freshTerms)
        // Only the newest is read in the middle of a sentence. A term that turns up must not push it away.
        let newest = model.cards.last { $0.ask != .term }
        let earlier = model.cards.filter { card in card.id != newest?.id && !terms.contains { $0.id == card.id } }
        if model.cards.isEmpty {
            Text(model.preparing ?? waiting)
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 36)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let newest { SuggestionCard(card: newest, revise: model.onRevise).id(newest.id) }
                    if !terms.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionTitle(localized("Terms", "用語", "용어"), symbol: "character.book.closed")
                            ForEach(terms.reversed()) { TermRow(card: $0) }
                        }
                    }
                    if !earlier.isEmpty {
                        DisclosureGroup(isExpanded: $showsEarlier) {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(earlier.reversed()) { card in
                                    if card.ask == .term { TermRow(card: card) } else {
                                        SuggestionCard(card: card, isEarlier: true, revise: model.onRevise)
                                    }
                                }
                            }
                            .padding(.top, 10)
                        } label: {
                            Text(localized("Earlier (\(earlier.count))", "これまでの提案（\(earlier.count)）", "이전 제안 (\(earlier.count))"))
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private var waiting: String {
        model.automation.suggestsReplies
            ? localized(
                "Listening. When you are asked something, what to say shows up here.",
                "聞いています。質問されると、ここに返答の案が出ます。",
                "듣고 있습니다. 질문을 받으면 여기에 답변 제안이 나타납니다.")
            : localized("Press a button below when you need words.", "困ったら、下のボタンを押してください。", "필요할 때 아래 버튼을 누르세요.")
    }
}

private struct MeetingHeader: View {
    @Bindable var model: MeetingPanelModel

    var body: some View {
        HStack(spacing: 10) {
            switch model.phase {
            case .introducing:
                Text(localized("Meeting Assistant", "会議アシスタント", "회의 도우미")).font(.system(size: 14, weight: .semibold))
            case .listening:
                Image(systemName: "record.circle").foregroundStyle(.red).symbolEffect(.pulse)
                    .accessibilityLabel(localized("Listening", "聞き取り中", "듣는 중"))
                Text(model.since, style: .timer).font(.system(size: 13, weight: .medium)).monospacedDigit()
                if model.isInPerson {
                    Heard(name: localized("Microphone", "マイク", "마이크"), level: model.theirLevel)
                } else {
                    Heard(name: MeetingPanelModel.name(of: .me), level: model.myLevel)
                    Heard(name: MeetingPanelModel.name(of: .them), level: model.theirLevel)
                }
            case .finishing:
                ProgressView().controlSize(.small)
                Text(localized("Writing the notes…", "議事メモを作成しています…", "회의 메모를 작성하는 중…")).font(.system(size: 13, weight: .medium))
            case .finished:
                Text(localized("Meeting Notes", "議事メモ", "회의 메모")).font(.system(size: 14, weight: .semibold))
            }
            Spacer(minLength: 0)
            if model.phase == .listening {
                options
                RoundButton(
                    symbol: model.isCompact ? "arrow.down.left.and.arrow.up.right" : "arrow.up.right.and.arrow.down.left",
                    label: model.isCompact ? localized("Larger", "広げる", "펼치기") : localized("Smaller", "小さくする", "작게 보기")) {
                        model.isCompact.toggle()
                    }
                Button(localized("End", "終了", "종료"), action: model.onEnd).buttonStyle(SmallButtonStyle(tint: .red))
            } else {
                RoundButton(symbol: "xmark", label: localized("Close", "閉じる", "닫기"), action: model.onClose)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 46)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .allowsWindowActivationEvents(true)
    }

    private var options: some View {
        Menu {
            Toggle(localized("Suggest replies by itself", "質問されたら自動で返答案を出す", "질문을 받으면 자동으로 답변 제안"), isOn: Binding(
                get: { model.automation.suggestsReplies },
                set: { model.automation = .init(suggestsReplies: $0, findsTerms: model.automation.findsTerms); model.onPreferences() }))
            Toggle(localized("Look up terms by itself", "知らなそうな用語を自動で調べる", "모를 만한 용어를 자동으로 찾기"), isOn: Binding(
                get: { model.automation.findsTerms },
                set: { model.automation = .init(suggestsReplies: model.automation.suggestsReplies, findsTerms: $0); model.onPreferences() }))
            MeetingKind(model: model)
            Button(localized("About you and the meeting…", "あなたと会議について…", "나와 회의에 대해…")) { model.isEditingAbout = true }
            Divider()
            Button(localized("Copy a notice for the others", "参加者への通知文をコピー", "참가자용 안내문 복사")) { copy(MeetingPanelModel.announcement) }
            Button(localized("Copy the transcript", "書き起こしをコピー", "받아쓴 내용 복사")) { copy(model.transcript) }
        } label: {
            Image(systemName: "ellipsis").frame(width: 28, height: 28)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).pickerStyle(.menu).fixedSize()
        .accessibilityLabel(localized("Options", "オプション", "옵션"))
    }
}

/// Shows that a side is being heard, which is the first thing to check when nothing happens.
private struct Heard: View {
    let name: String
    let level: Double

    var body: some View {
        HStack(spacing: 5) {
            Text(name).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
            Capsule().fill(.primary.opacity(0.1))
                .overlay(alignment: .leading) { Capsule().fill(.green).frame(width: 34 * min(max(level, 0), 1)) }
                .frame(width: 34, height: 5)
                .animation(.linear(duration: 0.08), value: level)
        }
        .accessibilityHidden(true)
    }
}

private struct NoticeRow: View {
    let notice: MeetingPanelModel.Notice
    let onRemedy: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 8) {
                Text(notice.text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                if let remedy = notice.remedy { Button(remedy, action: onRemedy).buttonStyle(SmallButtonStyle()) }
            }
            Spacer(minLength: 0)
            RoundButton(symbol: "xmark", label: localized("Dismiss", "閉じる", "닫기"), action: onDismiss)
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
        .background(.orange.opacity(0.1))
    }
}

/// Where the voices come from, and what they speak.
private struct MeetingKind: View {
    @Bindable var model: MeetingPanelModel

    var body: some View {
        Picker(localized("Where", "形式", "형식"), selection: Binding(
            get: { model.isInPerson }, set: { model.isInPerson = $0; model.onPreferences() })) {
            Text(localized("Online", "オンライン", "온라인")).tag(false)
            Text(localized("In one room", "対面", "대면")).tag(true)
        }
        SpokenLanguage(model: model)
    }
}

private struct SpokenLanguage: View {
    @Bindable var model: MeetingPanelModel

    var body: some View {
        Picker(localized("Language", "会議の言語", "회의 언어"), selection: Binding(
            get: { model.language }, set: { model.language = $0; model.onPreferences() })) {
            ForEach(Language.allCases, id: \.self) { Text($0.endonym).tag($0) }
        }
    }
}

/// What makes the suggestions fit: without it every abbreviation is news to the user, and a question
/// put to somebody else by name looks like one for them.
private struct AboutField: View {
    @Bindable var model: MeetingPanelModel

    var body: some View {
        TextField(
            localized(
                "e.g. I am Kim and run infrastructure. Weekly call with a supplier. New to Kubernetes.",
                "例：田中。インフラ担当。取引先との定例。Kubernetes は詳しくない",
                "예: 김민지. 인프라 담당. 거래처와의 정례 회의. Kubernetes 는 잘 모름"),
            text: $model.about, axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...5)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
    }
}

private struct AboutEditor: View {
    let model: MeetingPanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localized("About you and the meeting", "あなたと会議について", "나와 회의에 대해")).font(.system(size: 13, weight: .semibold))
            AboutField(model: model)
            Button(localized("Done", "完了", "완료")) {
                model.isEditingAbout = false
                model.onPreferences()
            }
            .buttonStyle(CardButtonStyle(isProminent: true))
            Spacer(minLength: 0)
        }
        .padding(16)
    }
}

// MARK: - Before

private struct MeetingIntroduction: View {
    @Bindable var model: MeetingPanelModel
    @State private var hasCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localized(
                "Listens along and gives you words to say, explains terms and writes the notes.",
                "会議を一緒に聞いて、返答の案・用語の説明・議事メモを出します。",
                "회의를 함께 들으며 답변 제안·용어 설명·회의 메모를 보여줍니다."))
                .font(.system(size: 15, weight: .medium))
            VStack(alignment: .leading, spacing: 12) {
                fact("waveform", localized(
                    "Hears your microphone and what this Mac plays. No bot joins the meeting.",
                    "マイクの声と、この Mac から流れる相手の声を聞き取ります。会議にボットは参加しません。",
                    "마이크 소리와 이 Mac 에서 나오는 상대의 목소리를 듣습니다. 회의에 봇이 들어가지 않습니다."))
                fact("lock", localized(
                    "Speech becomes text on this Mac, and only the text goes to \(model.provider), with a picture of the screen when the "
                        + "talk is about it. Audio is neither saved nor sent, and the text is gone once you quit the app.",
                    "音声はこの Mac の中で文字にし、\(model.provider) に送るのは文字と、画面の話が出たときの画面の画像だけです。"
                        + "音声は保存も送信もせず、文字もアプリを終了すると残りません。",
                    "음성은 이 Mac 안에서 글자로 바꾸고, \(model.provider) 로 보내는 것은 글자와 화면 이야기가 나왔을 때의 화면 이미지뿐입니다. "
                        + "음성은 저장도 전송도 하지 않으며, 글자도 앱을 종료하면 남지 않습니다."))
                fact("person.2", localized(
                    "Tell the others first: some places and companies require it.",
                    "始める前に参加者へ伝えてください。地域や会社によっては同意が必要です。",
                    "시작하기 전에 참가자에게 알리세요. 지역이나 회사에 따라 동의가 필요합니다."))
                Button(hasCopied ? localized("Copied", "コピーしました", "복사했습니다") : localized("Copy a notice to send", "通知文をコピー", "안내문 복사")) {
                    copy(MeetingPanelModel.announcement)
                    hasCopied = true
                }
                .buttonStyle(SmallButtonStyle()).padding(.leading, 28)
            }
            Form { MeetingKind(model: model) }.formStyle(.columns).font(.system(size: 13))
            VStack(alignment: .leading, spacing: 6) {
                Text(localized("About you and the meeting (optional)", "あなたと会議について（任意）", "나와 회의에 대해 (선택)"))
                    .font(.system(size: 12, weight: .semibold))
                AboutField(model: model)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(localized("Start listening", "聞き取りを始める", "듣기 시작"), action: model.onStart)
                    .buttonStyle(CardButtonStyle(isProminent: true))
            }
        }
        .padding(18)
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18)
            Text(text).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - During

private struct SectionTitle: View {
    let text: String
    let symbol: String

    init(_ text: String, symbol: String) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        Label(text, systemImage: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }
}

/// The words to say, large enough to be read in passing, and what they rest on.
private struct SuggestionCard: View {
    let card: MeetingPanelModel.Card
    var isEarlier = false
    let revise: (MeetingPanelModel.Card.ID, MeetingPanelModel.Revision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                SectionTitle(title, symbol: symbol).layoutPriority(1)
                if !card.subject.isEmpty {
                    Text(localized("to “\(card.subject)”", "「\(card.subject)」へ", "‘\(card.subject)’에 대해"))
                        .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                }
                if card.isWriting { ProgressView().controlSize(.mini) }
            }
            if !card.text.isEmpty {
                let (words, rest) = parts
                if card.ask == .reply {
                    Text(words).font(.system(size: isEarlier ? 13 : 17, weight: .semibold)).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    MarkdownText(words, size: isEarlier ? 13 : 14)
                }
                if !rest.isEmpty {
                    Text(rest).font(.system(size: isEarlier ? 12 : 13)).foregroundStyle(.secondary).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !card.isWriting { buttons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Only a reply starts with something to be read out.
    private var parts: (String, String) {
        guard card.ask == .reply, let end = card.text.firstIndex(where: \.isNewline) else { return (card.text, "") }
        return (String(card.text[..<end]), card.text[end...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            if card.ask == .reply, !isEarlier {
                Button(localized("Shorter", "短く", "짧게")) { revise(card.id, .shorter) }
                Button(localized("Another", "別の案", "다른 제안")) { revise(card.id, .different) }
                Button(localized("More", "詳しく", "자세히")) { revise(card.id, .deeper) }
            }
            CopyButton(text: card.ask == .reply ? parts.0 : card.text)
        }
        .buttonStyle(SmallButtonStyle())
    }

    private var title: String {
        switch card.ask {
        case .reply: localized("You could say", "返答の案", "답변 제안")
        case .term: localized("Terms", "用語", "용어")
        case .summary: localized("So far", "ここまでの整理", "지금까지 정리")
        case .questions: localized("You could ask", "聞くとよい質問", "물어볼 만한 질문")
        }
    }

    private var symbol: String {
        switch card.ask {
        case .reply: "text.bubble"
        case .term: "character.book.closed"
        case .summary: "list.bullet"
        case .questions: "questionmark.bubble"
        }
    }
}

private struct TermRow: View {
    let card: MeetingPanelModel.Card

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            words
                .font(.system(size: 13)).lineSpacing(2)
                .foregroundStyle(card.text.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if card.isWriting { ProgressView().controlSize(.mini) }
        }
    }

    /// The term itself stands out, so that a list of them can be skimmed.
    private var words: Text {
        guard !card.text.isEmpty else { return Text(localized("Looking it up…", "調べています…", "찾아보는 중…")) }
        guard !card.subject.isEmpty else { return Text(card.text) }
        let rest = card.text.hasPrefix(card.subject) ? String(card.text.dropFirst(card.subject.count)) : "\n\(card.text)"
        return Text("\(Text(card.subject).bold())\(Text(MarkdownText.inline(rest, size: 13)))")
    }
}

/// The last few words, to see that they were understood. When they were not, the language is
/// the first thing to look at, so it stands next to them.
private struct LatestWords: View {
    let model: MeetingPanelModel
    @Binding var isExpanded: Bool

    var body: some View {
        let lines = model.lines
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if isExpanded {
                    Text(localized("Transcript", "書き起こし", "받아쓰기")).foregroundStyle(.secondary)
                } else if lines.isEmpty {
                    Text(localized("What is said shows up here.", "話した内容がここに表示されます。", "말한 내용이 여기에 표시됩니다.")).foregroundStyle(.tertiary)
                } else {
                    ForEach(lines.suffix(2)) { line in
                        HStack(spacing: 6) {
                            SpeakerName(speaker: line.speaker).fixedSize()
                            Text(line.text).foregroundStyle(line.isFinal ? .primary : .secondary).lineLimit(1).truncationMode(.head)
                        }
                    }
                }
            }
            .font(.system(size: 12))
            Spacer(minLength: 0)
            SpokenLanguage(model: model)
                .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
                .help(localized("What is spoken in the meeting", "会議で話されている言語", "회의에서 쓰는 언어"))
            RoundButton(
                symbol: isExpanded ? "chevron.down" : "chevron.up",
                label: isExpanded ? localized("Back to the suggestions", "提案に戻る", "제안으로 돌아가기")
                    : localized("Show the transcript", "書き起こしを表示", "받아쓴 내용 보기")) { isExpanded.toggle() }
        }
        .frame(minHeight: 34)
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 6)
    }
}

private struct SpeakerName: View {
    let speaker: MeetingSpeaker

    var body: some View {
        Text(MeetingPanelModel.name(of: speaker)).bold().foregroundStyle(speaker == .me ? Color.accentColor : .orange)
    }
}

private struct TranscriptView: View {
    let lines: [MeetingLine]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SpeakerName(speaker: line.speaker).fixedSize()
                        Text(line.text).foregroundStyle(line.isFinal ? .primary : .secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 13))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .defaultScrollAnchor(.bottom)
    }
}

private struct MeetingButtons: View {
    let ask: (MeetingPanelModel.Ask) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button { ask(.reply) } label: {
                Text(localized("What do I say?", "何と返す？", "뭐라고 할까?")).frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(isProminent: true))
            .help("⌃⌥R")
            Button(localized("Term", "用語", "용어")) { ask(.term) }
                .help(localized("Explain the term just used", "直前に出た用語を調べる", "방금 나온 용어 찾아보기"))
            Button(localized("So far", "整理", "정리")) { ask(.summary) }
                .help(localized("Where the talk stands", "ここまでの話を整理する", "지금까지의 이야기 정리"))
            Button(localized("Ask", "質問案", "질문안")) { ask(.questions) }
                .help(localized("Questions worth asking now", "いま聞くとよい質問を出す", "지금 물어볼 만한 질문"))
        }
        .buttonStyle(SmallButtonStyle(isTall: true))
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .padding(.top, 2)
    }
}

// MARK: - After

private struct MeetingMinutes: View {
    let model: MeetingPanelModel

    var body: some View {
        ScrollView {
            MarkdownText(model.minutes, size: 14).padding(18)
        }
        .frame(maxHeight: .infinity)
        if model.phase == .finished {
            Divider()
            HStack(spacing: 8) {
                CopyButton(title: localized("Notes", "メモ", "메모"), text: model.minutes)
                CopyButton(title: localized("Transcript", "書き起こし", "받아쓴 내용"), text: model.transcript)
                Spacer(minLength: 0)
                Button(localized("Next meeting", "次の会議を始める", "다음 회의 시작"), action: model.onStart)
                    .help(localized("Replaces these notes", "このメモは消えます", "이 메모는 사라집니다"))
            }
            .buttonStyle(SmallButtonStyle(isTall: true))
            .padding(14)
        }
    }
}

// MARK: - Small parts

private struct CopyButton: View {
    var title: String?
    let text: String
    @State private var hasCopied = false

    var body: some View {
        Button {
            copy(text)
            hasCopied = true
        } label: {
            Label(hasCopied ? localized("Copied", "コピーしました", "복사했습니다") : title ?? localized("Copy", "コピー", "복사"),
                  systemImage: hasCopied ? "checkmark" : "doc.on.doc")
        }
        .help(localized("Copy", "コピー", "복사"))
        .onChange(of: text) { hasCopied = false }
    }
}

private struct SmallButtonStyle: ButtonStyle {
    var tint: Color?
    var isTall = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint ?? .primary)
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(minHeight: isTall ? 30 : 24)
            .background(Capsule().fill((tint ?? .primary).opacity(configuration.isPressed ? 0.2 : 0.08)))
            .contentShape(Capsule())
    }
}

@MainActor
private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
