import AppKit
import MCACore

/// Notices when the person at the Mac wants it back.
///
/// While the operator is working, moving the mouse with intent, clicking, scrolling or
/// typing takes over at once — nobody should have to find a button to get their own
/// computer back. Escape twice stops the work from anywhere.
///
/// The operator's own events carry ``AgentInputFeedback/eventSourceTag`` and are
/// ignored.
@MainActor
public final class HumanInputMonitor {
    /// The user took the mouse or the keyboard.
    public var onTakeover: (() -> Void)?
    /// Escape was pressed twice within a second.
    public var onDoubleEscape: (() -> Void)?

    private var monitors: [Any] = []
    private var detector = TakeoverDetector()
    private var lastEscape: TimeInterval?

    public init() {}

    public func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .scrollWheel, .keyDown,
        ]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
        // Escape also has to work while the operator's own text field has the keyboard.
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated {
                // While an input method is composing, Escape belongs to it.
                if (event.window?.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true { self?.handleEscape(event) }
            }
            return event
        }) { monitors.append(local) }
    }

    public func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        detector.disarm()
        lastEscape = nil
    }

    /// What of the user's own input is an interruption.
    public enum Watch: Sendable {
        /// Nothing: the operator is not sending any, so it is just work.
        case nothing
        /// While they are talking or have a moment to object, a hand that moves the mouse only
        /// points at things.
        case clicksAndKeys
        case everything
    }

    public func watch(_ watch: Watch) {
        switch watch {
        case .nothing: detector.disarm()
        case .clicksAndKeys: detector.arm(at: ProcessInfo.processInfo.systemUptime, forMoves: false)
        case .everything: detector.arm(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    private func handle(_ event: NSEvent) {
        guard !isOperators(event) else { return }
        if event.type == .keyDown, handleEscape(event) { return }
        let input: TakeoverDetector.Input = switch event.type {
        case .keyDown:
            // The operator's shortcuts are ⌃⌥ and ⌥ chords; pressing one is a command to it.
            event.modifierFlags.contains(.option) ? .ignored : .key
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: .click
        // What is still rolling after the fingers have left the trackpad is not a decision.
        case .scrollWheel where !event.momentumPhase.isEmpty: .ignored
        // A wheel counts lines where a trackpad counts points.
        case .scrollWheel:
            .move(distance: hypot(event.scrollingDeltaX, event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 1 : 10))
        default: .move(distance: hypot(event.deltaX, event.deltaY))
        }
        if detector.register(input, at: event.timestamp) { onTakeover?() }
    }

    /// Whether the event was an Escape.
    @discardableResult
    private func handleEscape(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53, !event.isARepeat, !isOperators(event) else { return false }
        if let last = lastEscape, event.timestamp - last <= 1 {
            lastEscape = nil
            onDoubleEscape?()
        } else {
            lastEscape = event.timestamp
        }
        return true
    }

    private func isOperators(_ event: NSEvent) -> Bool {
        event.cgEvent.map { AgentInputFeedback.isAgentGenerated(userData: $0.getIntegerValueField(.eventSourceUserData)) } ?? false
    }
}

/// Tells taking over from brushing the trackpad.
struct TakeoverDetector {
    enum Input: Equatable {
        case move(distance: Double)
        case click
        case key
        case ignored
    }

    /// The user is usually still moving the mouse, or finishing a sentence with a
    /// hand on the keyboard, when the work starts.
    private static let grace: TimeInterval = 1
    private static let window: TimeInterval = 0.3
    private static let distance: Double = 40

    private var armedAt: TimeInterval?
    /// Moves count from later on, or not at all.
    private var armedForMovesAt: TimeInterval?
    private var recent: [(at: TimeInterval, distance: Double)] = []

    mutating func arm(at time: TimeInterval, forMoves: Bool = true) {
        // Already armed: keep the original start, or a long task would restart the
        // grace period with every input.
        if armedAt == nil { armedAt = time }
        armedForMovesAt = forMoves ? armedForMovesAt ?? time : nil
        recent = []
    }

    mutating func disarm() {
        armedAt = nil
        armedForMovesAt = nil
        recent = []
    }

    /// - Returns: whether this input is the user taking over. Reported once per arming.
    mutating func register(_ input: Input, at time: TimeInterval) -> Bool {
        guard let armedAt, time - armedAt >= Self.grace else { return false }
        switch input {
        case .ignored:
            return false
        case .key, .click:
            break
        case .move(let step):
            guard let armedForMovesAt, time - armedForMovesAt >= Self.grace else { return false }
            recent.removeAll { time - $0.at > Self.window }
            recent.append((time, step))
            guard recent.reduce(0, { $0 + $1.distance }) > Self.distance else { return false }
        }
        disarm()
        return true
    }
}
