import MCACore
import SwiftUI

/// What the pill at the top of the screen shows.
///
/// The operator's controller writes it and handles the buttons; the views only read it.
@MainActor
@Observable
public final class OperatorPillModel {
    public enum Status: Equatable {
        /// Not listening yet, and why.
        case preparing(String)
        case ready
        /// What has been understood so far.
        case hearing(String)
        /// Deciding on the next step, and what the work is about.
        case thinking(String)
        case acting(String)
        /// Stopped before the work was done, and why.
        case paused(String)
    }

    /// What the operator has to say, or what went wrong.
    public struct Answer: Equatable {
        public var text: String
        public var isProblem: Bool
        /// The title of the button that helps with a problem.
        public var remedy: String?

        public init(text: String, isProblem: Bool = false, remedy: String? = nil) {
            self.text = text
            self.isProblem = isProblem
            self.remedy = remedy
        }
    }

    /// Asked before an input that cannot be taken back.
    public struct Question: Equatable, Identifiable {
        public let id = UUID()
        public var title: String
        public var detail: String
        public var yes: String
        public var no: String
        public var canBeSpoken: Bool
        /// Goes ahead by itself at the end of this interval.
        public var countdown: ClosedRange<Date>?

        public init(
            title: String, detail: String, yes: String, no: String, canBeSpoken: Bool, countdown: ClosedRange<Date>? = nil
        ) {
            self.title = title
            self.detail = detail
            self.yes = yes
            self.no = no
            self.canBeSpoken = canBeSpoken
            self.countdown = countdown
        }
    }

    public var status: Status = .ready
    /// Shown while there is nothing else to say.
    public var hint = ""
    public var isWorking = false
    public var isListening = false
    /// How loud the user is, 0...1.
    public var level = 0.0
    public var answer: Answer?
    public var question: Question?
    public var hasMarks = false
    /// The text field covers the bar while it is open.
    public internal(set) var isTyping = false
    /// Kept when the field closes because the user looked something up in another window.
    public internal(set) var draft = ""
    /// The part of the panel that is not transparent, in the panel's own coordinates, y down.
    var content = CGRect.zero

    @ObservationIgnored public var onStop: () -> Void = {}
    @ObservationIgnored public var onResume: () -> Void = {}
    @ObservationIgnored public var onClose: () -> Void = {}
    @ObservationIgnored public var onToggleListening: () -> Void = {}
    @ObservationIgnored public var onType: () -> Void = {}
    @ObservationIgnored public var onAnswer: (_ yes: Bool) -> Void = { _ in }
    @ObservationIgnored public var onRemedy: () -> Void = {}
    @ObservationIgnored public var onClearMarks: () -> Void = {}

    public init() {}
}

// MARK: - The pill

struct OperatorPillView: View {
    static let size = CGSize(width: 580, height: 480)

    @Bindable var model: OperatorPillModel

    var body: some View {
        VStack(spacing: 8) {
            OperatorBar(model: model)
                .opacity(model.isTyping ? 0 : 1)
            if let question = model.question {
                QuestionCard(question: question, isListening: model.isListening, answer: model.onAnswer)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(question.id)
            } else if let answer = model.answer {
                AnswerCard(answer: answer, onRemedy: model.onRemedy) { model.answer = nil }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { model.content = $0 }
        .padding(.top, 6)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .coordinateSpace(.named(Self.space))
        .animation(.snappy(duration: 0.22), value: model.question)
        .animation(.snappy(duration: 0.22), value: model.answer == nil)
    }

    private nonisolated static let space = "operator pill"
}

private struct OperatorBar: View {
    let model: OperatorPillModel

    var body: some View {
        HStack(spacing: 10) {
            OperatorSign(model: model)
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isHint ? .secondary : .primary)
                .lineLimit(1)
                // The end of what is being said is the part that is new.
                .truncationMode(isHearing ? .head : .tail)
                .contentTransition(.opacity)
                .frame(minWidth: 130, maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityAddTraits(.updatesFrequently)
            HStack(spacing: 2) {
                if model.hasMarks {
                    RoundButton(symbol: "eraser", label: localized("Clear the marks", "印を消す", "표시 지우기"), action: model.onClearMarks)
                }
                RoundButton(
                    symbol: model.isListening ? "mic.fill" : "mic.slash",
                    label: model.isListening
                        ? localized("Mute the microphone", "マイクをオフにする", "마이크 끄기")
                        : localized("Turn on the microphone", "マイクをオンにする", "마이크 켜기"),
                    action: model.onToggleListening)
                RoundButton(symbol: "keyboard", label: localized("Type instead", "文字で入力", "글자로 입력"), action: model.onType)
                primaryButton
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .frame(height: 44)
        .background { PanelBackground(shape: Capsule(style: .circular), isActive: model.isWorking) }
        .animation(.snappy(duration: 0.2), value: model.isWorking)
    }

    @ViewBuilder private var primaryButton: some View {
        if model.isWorking {
            RoundButton(symbol: "stop.fill", label: localized("Stop (esc esc)", "停止（esc 2回）", "중지 (esc 두 번)"),
                        fill: .red, action: model.onStop)
        } else if case .paused = model.status {
            RoundButton(symbol: "play.fill", label: localized("Go on", "続ける", "계속하기"), fill: .accentColor, action: model.onResume)
            RoundButton(symbol: "xmark", label: localized("Close", "閉じる", "닫기"), action: model.onClose)
        } else {
            RoundButton(symbol: "xmark", label: localized("Close (esc esc)", "閉じる（esc 2回）", "닫기 (esc 두 번)"), action: model.onClose)
        }
    }

    private var isHint: Bool { model.status == .ready }
    private var isHearing: Bool { if case .hearing = model.status { true } else { false } }

    private var text: String {
        switch model.status {
        case .preparing(let words), .paused(let words), .acting(let words): words
        case .ready: model.hint
        case .hearing(let words): words.isEmpty ? localized("Listening…", "聞いています…", "듣고 있어요…") : words
        case .thinking(let words): words.isEmpty ? localized("Thinking…", "考えています…", "생각하는 중…") : words
        }
    }
}

/// The round sign at the left: what the operator is doing, readable without reading.
private struct OperatorSign: View {
    let model: OperatorPillModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(isQuiet ? AnyShapeStyle(.secondary.opacity(0.35)) : AnyShapeStyle(AgentCursorStyle.gradient))
            switch model.status {
            case .thinking, .preparing:
                TimelineView(.animation(paused: reduceMotion)) { context in
                    Circle().trim(from: 0, to: 0.28)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                        .padding(6)
                        .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) * 400))
                }
            case .acting: symbol("cursorarrow")
            case .paused: symbol("pause.fill")
            case .hearing: LevelBars(level: model.level)
            case .ready: if model.isListening { LevelBars(level: model.level) } else { symbol("sparkles") }
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    private var isQuiet: Bool { if case .paused = model.status { true } else { false } }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
    }
}

private struct LevelBars: View {
    let level: Double

    var body: some View {
        HStack(spacing: 2) {
            ForEach([0.55, 1.0, 0.7], id: \.self) { share in
                Capsule().fill(.white).frame(width: 2.6, height: 4 + 12 * level * share)
            }
        }
        .animation(.linear(duration: 0.08), value: level)
    }
}

struct RoundButton: View {
    let symbol: String
    let label: String
    var fill: Color?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(fill == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                .frame(width: 28, height: 28)
                .background(Circle().fill(fill ?? .primary.opacity(isHovered ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The system's prominent style turns grey in a window that is not key, and the pill never is.
struct CardButtonStyle: ButtonStyle {
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 16)
            .frame(minHeight: 30)
            .background(Capsule().fill(isProminent ? Color.accentColor : .primary.opacity(0.09)))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Opaque enough to be read over anything that may be behind it.
struct PanelBackground<S: InsettableShape>: View {
    let shape: S
    var isActive = false

    var body: some View {
        shape.fill(.background)
            .overlay {
                if isActive { shape.strokeBorder(AgentCursorStyle.gradient, lineWidth: 1.5) } else { shape.strokeBorder(.primary.opacity(0.12)) }
            }
            .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
    }
}

// MARK: - Cards

private struct AnswerCard: View {
    let answer: OperatorPillModel.Answer
    let onRemedy: () -> Void
    let onDismiss: () -> Void
    @State private var hasCopied = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if answer.isProblem {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.top, 1)
            }
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words }
                }
                .frame(maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
                if let remedy = answer.remedy {
                    Button(remedy, action: onRemedy).buttonStyle(CardButtonStyle(isProminent: true))
                }
            }
            VStack(spacing: 2) {
                RoundButton(symbol: "xmark", label: localized("Dismiss", "閉じる", "닫기"), action: onDismiss)
                if !answer.isProblem {
                    RoundButton(symbol: hasCopied ? "checkmark" : "doc.on.doc", label: localized("Copy", "コピー", "복사")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer.text, forType: .string)
                        hasCopied = true
                    }
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 12)
        .frame(width: 460)
        .background { PanelBackground(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)) }
        .onChange(of: answer.text) { hasCopied = false }
    }

    private var words: some View {
        Text(Self.inline(answer.text))
            .font(.system(size: 14))
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

private struct QuestionCard: View {
    let question: OperatorPillModel.Question
    let isListening: Bool
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(question.title).font(.system(size: 15, weight: .semibold))
                // All of it can be read: the part that was cut off would be the part that matters.
                ViewThatFits(in: .vertical) {
                    detail
                    ScrollView { detail }
                }
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if question.canBeSpoken, isListening {
                    Label(localized("Or say yes or no", "「はい」「いいえ」でも答えられます", "‘네’ ‘아니요’로도 답할 수 있어요"), systemImage: "mic")
                        .font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Button(question.no) { answer(false) }.buttonStyle(CardButtonStyle())
                Button(question.yes) { answer(true) }.buttonStyle(CardButtonStyle(isProminent: true))
            }
            if let countdown = question.countdown {
                TimelineView(.animation) { context in
                    let total = countdown.upperBound.timeIntervalSince(countdown.lowerBound)
                    let left = countdown.upperBound.timeIntervalSince(context.date)
                    GeometryReader { proxy in
                        Capsule().fill(AgentCursorStyle.gradient).frame(width: proxy.size.width * min(max(left / total, 0), 1))
                    }
                }
                .frame(height: 3)
                .background(Capsule().fill(.primary.opacity(0.08)))
                .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(width: 460)
        .background { PanelBackground(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), isActive: true) }
        .accessibilityElement(children: .contain)
    }

    private var detail: some View {
        Text(question.detail).font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Typing

struct OperatorInputView: View {
    @Bindable var model: OperatorPillModel
    @FocusState private var isFocused: Bool
    let prompt: String
    let submit: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(AgentCursorStyle.gradient))
            TextField(prompt, text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...5)
                .focused($isFocused)
                .onSubmit(send)
                .onExitCommand(perform: cancel)
            RoundButton(symbol: "arrow.up", label: localized("Send (return)", "送る（return）", "보내기 (return)"),
                        fill: isEmpty ? .secondary.opacity(0.4) : .accentColor, action: send)
                .disabled(isEmpty)
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .padding(.vertical, 8)
        .frame(width: 520)
        .frame(minHeight: 44)
        .background { PanelBackground(shape: RoundedRectangle(cornerRadius: 22, style: .continuous), isActive: true) }
        .padding(20)
        .onAppear { isFocused = true }
    }

    private var text: String { model.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isEmpty: Bool { text.isEmpty }

    private func send() {
        if !isEmpty { submit(text) }
    }
}

// MARK: - Marks on the screen

/// Something the operator points at.
public struct OperatorMark: Equatable, Identifiable, Sendable {
    public let id = UUID()
    /// Global Quartz coordinates.
    public var rect: CGRect
    public var label: String

    public init(rect: CGRect, label: String) {
        self.rect = rect
        self.label = label
    }
}

struct OperatorMarksView: View {
    let marks: [OperatorMark]
    let screenFrame: CGRect
    let primaryHeight: CGFloat
    @State private var isShown = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(marks) { mark in
                let rect = local(mark.rect).insetBy(dx: -6, dy: -6)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AgentCursorStyle.gradient, lineWidth: 3.5)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white, lineWidth: 6.5))
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.25), radius: 2.5)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                if !mark.label.isEmpty {
                    Text(mark.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(AgentCursorStyle.gradient))
                        .compositingGroup()
                        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                        .frame(maxWidth: 320, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        // Below the box when there is no room above it.
                        .offset(x: min(max(rect.minX, 4), max(screenFrame.width - 330, 4)),
                                y: rect.minY > 40 ? rect.minY - 34 : rect.maxY + 6)
                }
            }
        }
        .frame(width: screenFrame.width, height: screenFrame.height, alignment: .topLeading)
        .opacity(isShown ? 1 : 0)
        .scaleEffect(isShown ? 1 : 1.03)
        .onAppear { withAnimation(.snappy(duration: 0.3)) { isShown = true } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func local(_ rect: CGRect) -> CGRect {
        CGRect(origin: AgentCursorGeometry.localPoint(rect.origin, screenFrame: screenFrame, primaryHeight: primaryHeight), size: rect.size)
    }
}
