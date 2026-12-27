import AppKit
import MCACore
import SwiftUI

/// The operator's windows: the pill, the text field that takes its place, and the marks.
///
/// None of them activates the app or shows up in the operator's own pictures, and all
/// but the text field leave the keyboard where it is. The pill lets clicks through unless
/// the user's own pointer is on it: the operator cannot see it, and what it aims at
/// underneath has to be reachable.
@MainActor
public final class OperatorPanels {
    public let model: OperatorPillModel
    /// The user sent what they typed.
    public var onSubmit: (String) -> Void = { _ in }
    /// The text field opened or closed.
    public var onTyping: (Bool) -> Void = { _ in }

    private var pill: NSPanel?
    private var input: OperatorInputPanel?
    private var marks: [NSPanel] = []
    private var monitors: [Any] = []
    private var screen: NSScreen?
    /// The pill stays out of the way until then, wherever the pointer is.
    private var givesWayUntil = Date.distantPast
    /// The app's other windows that let clicks through for the moment.
    private var aside: [NSWindow] = []
    private var returning: Task<Void, Never>?

    public init(model: OperatorPillModel) { self.model = model }

    public var isVisible: Bool { pill?.isVisible == true }

    // MARK: - The pill

    /// Appears on the display the pointer is on: that is the one it will be asked about.
    public func show() {
        guard !isVisible else { return }
        let panel = pill ?? makePill()
        pill = panel
        screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main
        place(panel, size: OperatorPillView.size)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = 1
        }
        watchPointer()
    }

    public func hide() {
        closeInput()
        clearMarks()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        pill?.orderOut(nil)
    }

    /// Goes to the display the work is on.
    public func follow(_ quartz: CGPoint) {
        let point = AgentCursorGeometry.cocoaPoint(quartz, primaryHeight: Self.primaryHeight)
        guard let target = NSScreen.screens.first(where: { $0.frame.contains(point) }), target != screen else { return }
        screen = target
        if let pill { place(pill, size: OperatorPillView.size) }
    }

    /// Called before the operator clicks. Returns once a click there reaches what is underneath.
    ///
    /// None of the app's windows is in its pictures, so it cannot know to avoid them.
    public func makeWay(for quartz: CGPoint) async {
        let point = AgentCursorGeometry.cocoaPoint(quartz, primaryHeight: Self.primaryHeight)
        let covering = NSApp.windows.filter { window in
            window.isVisible && !window.ignoresMouseEvents
                && (window === pill ? contentFrame(of: window) : window.frame).contains(point)
        }
        covering.forEach { $0.ignoresMouseEvents = true }
        // The pointer decides about the pill.
        aside += covering.filter { $0 !== pill }
        let time = 1.2
        givesWayUntil = Date().addingTimeInterval(time)
        returning?.cancel()
        returning = Task { [weak self] in
            try? await Task.sleep(for: .seconds(time))
            guard let self, !Task.isCancelled else { return }
            aside.forEach { $0.ignoresMouseEvents = false }
            aside = []
        }
        // The window server learns of it with the next pass of the run loop.
        if !covering.isEmpty { try? await Task.sleep(for: .milliseconds(30)) }
    }

    private func makePill() -> NSPanel {
        let panel = OperatorOverlayPanel(
            contentRect: NSRect(origin: .zero, size: OperatorPillView.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.configureAsOverlay()
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.ignoresMouseEvents = true
        panel.contentView = FirstMouseHostingView(rootView: OperatorPillView(model: model))
        return panel
    }

    /// Top centre, under the menu bar.
    private func place(_ panel: NSPanel, size: CGSize) {
        guard let area = (screen ?? .main)?.visibleFrame else { return }
        panel.setFrame(
            NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 2, width: size.width, height: size.height),
            display: true)
    }

    private func contentFrame(of panel: NSWindow) -> CGRect {
        let content = model.content
        return CGRect(
            x: panel.frame.minX + content.minX, y: panel.frame.maxY - content.maxY,
            width: content.width, height: content.height)
    }

    private func watchPointer() {
        guard monitors.isEmpty else { return }
        let moved: @MainActor (Int64) -> Void = { [weak self] userData in
            guard let self, let pill = self.pill, Date() > self.givesWayUntil,
                  !AgentInputFeedback.isAgentGenerated(userData: userData) else { return }
            let isOver = self.contentFrame(of: pill).insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
            if pill.ignoresMouseEvents == isOver { pill.ignoresMouseEvents = !isOver }
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        // Global while the pointer is elsewhere, local once the pill has the mouse.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
            let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            MainActor.assumeIsolated { moved(userData) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            MainActor.assumeIsolated { moved(userData) }
            return event
        }) { monitors.append(local) }
    }

    // MARK: - Typing

    /// Takes the keyboard without bringing the app to the front.
    public func openInput(prompt: String) {
        guard input == nil else { return }
        show()
        let panel = OperatorInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 84),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.configureAsOverlay()
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panel.onResign = { [weak self] in self?.closeInput() }
        let host = NSHostingView(rootView: OperatorInputView(
            model: model, prompt: prompt,
            submit: { [weak self] text in
                self?.model.draft = ""
                // The keyboard has to be back with the app in front before anything is typed there.
                self?.closeInput()
                self?.onSubmit(text)
            },
            cancel: { [weak self] in
                self?.model.draft = ""
                self?.closeInput()
            }))
        // Grows downwards with the text.
        host.sizingOptions = [.preferredContentSize]
        panel.contentView = host
        input = panel
        placeInput(panel)
        panel.onResize = { [weak self, weak panel] in
            if let panel { self?.placeInput(panel) }
        }
        model.isTyping = true
        panel.makeKeyAndOrderFront(nil)
        onTyping(true)
    }

    public func closeInput() {
        guard let panel = input else { return }
        input = nil
        panel.onResign = nil
        panel.onResize = nil
        panel.orderOut(nil)
        model.isTyping = false
        onTyping(false)
    }

    /// Exactly over the bar: the field's own margin is 20 points, the bar's 6.
    private func placeInput(_ panel: OperatorInputPanel) {
        guard let area = (screen ?? .main)?.visibleFrame else { return }
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        let frame = NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 2 + 14, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    // MARK: - Marks

    public func show(_ shown: [OperatorMark]) {
        clearMarks()
        for screen in NSScreen.screens {
            let frame = screen.frame
            let here = shown.filter {
                frame.contains(AgentCursorGeometry.cocoaPoint(CGPoint(x: $0.rect.midX, y: $0.rect.midY), primaryHeight: Self.primaryHeight))
            }
            guard !here.isEmpty else { continue }
            let panel = OverlayPanel(
                contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.configureAsOverlay()
            panel.level = .screenSaver
            panel.ignoresMouseEvents = true
            panel.contentView = NSHostingView(rootView: OperatorMarksView(marks: here, screenFrame: frame, primaryHeight: Self.primaryHeight))
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            marks.append(panel)
        }
        model.hasMarks = !marks.isEmpty
    }

    public func clearMarks() {
        marks.forEach { $0.orderOut(nil) }
        marks = []
        model.hasMarks = false
    }

    private static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
}

/// The operator must not be able to press the app's own buttons: a click it aims at something
/// underneath could land on "Send".
class OperatorOverlayPanel: OverlayPanel {
    override func sendEvent(_ event: NSEvent) {
        if let source = event.cgEvent?.getIntegerValueField(.eventSourceUserData),
           AgentInputFeedback.isAgentGenerated(userData: source) { return }
        super.sendEvent(event)
    }
}

private final class OperatorInputPanel: OverlayPanel {
    var onResign: (() -> Void)?
    var onResize: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onResign?()
    }

    override func setContentSize(_ size: NSSize) {
        super.setContentSize(size)
        onResize?()
    }
}
