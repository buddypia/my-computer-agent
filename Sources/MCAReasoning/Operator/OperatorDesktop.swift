import AppKit
import CoreGraphics
import Foundation
import MCACore
import MCASensing

/// The screen and the input devices, as the operator uses them.
///
/// Points in an ``OperatorAction`` are on a picture; every method that takes one also
/// takes the ``ScreenView`` that picture came from.
public protocol OperatorDesktop: Sendable {
    var displayCount: Int { get }
    /// - Parameter display: counted from the left, from 1; `nil` for the one in use.
    func look(display: Int?) async throws -> ScreenShot
    func zoom(into region: CGRect, of view: ScreenView) async throws -> ScreenShot
    /// Waits for the screen to settle after `action`, then looks.
    func look(after action: OperatorAction, before: ScreenShot) async throws -> (shot: ScreenShot, changed: Bool)
    /// What the user means by "this": the pointer, what is under it, the selection.
    func situation(on view: ScreenView, in space: OperatorCoordinateSpace) async -> String
    /// What an input would hit, for deciding whether to ask first.
    func facts(about action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace) async -> OperatorActionFacts
    /// - Returns: what was done, in words for the model.
    func perform(_ action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace) async throws -> String
}

/// Why an input was not sent, in words for the model.
public struct OperatorInputRefused: Error, Sendable, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The real desktop.
public struct MacDesktop: OperatorDesktop {
    private let observer: ScreenObserver
    private let synthesizer: any EventSynthesizing
    private let paster: TextPaster
    private let probe = AccessibilityProbe()
    private let windows = DesktopWindows()
    private let makeWay: @Sendable (CGPoint) async -> Void

    /// - Parameter makeWay: moves the app's own panels out of the way of a pointer input.
    ///   They are left out of the pictures, so the model cannot know to avoid them.
    public init(
        observer: ScreenObserver = ScreenObserver(), synthesizer: any EventSynthesizing = EventSynthesizer(),
        makeWay: @escaping @Sendable (CGPoint) async -> Void = { _ in }
    ) {
        self.observer = observer
        self.synthesizer = synthesizer
        self.paster = TextPaster(synthesizer: synthesizer)
        self.makeWay = makeWay
    }

    // MARK: - Looking

    public var displayCount: Int { DesktopWindows.displays().count }

    public func look(display: Int?) async throws -> ScreenShot {
        guard let display else { return try await observer.look(at: windows.pointerDisplay()) }
        let displays = DesktopWindows.displays()
        guard displays.indices.contains(display - 1) else {
            throw OperatorInputRefused("There is no display \(display); there are \(displays.count).")
        }
        return try await observer.look(at: displays[display - 1])
    }

    public func zoom(into region: CGRect, of view: ScreenView) async throws -> ScreenShot {
        let whole = CGDisplayBounds(view.displayID)
        // A sliver enlarged is still a sliver; some surroundings make it readable.
        let wide = region.insetBy(dx: min(0, (region.width - 320) / 2), dy: min(0, (region.height - 200) / 2))
        return try await observer.zoom(into: wide.intersection(whole), of: view.displayID)
    }

    public func look(after action: OperatorAction, before: ScreenShot) async throws -> (shot: ScreenShot, changed: Bool) {
        let time: SettleTime = switch action {
        case .openApp, .openURL: .open
        case .type(_, _, let submitting, _): submitting ? .submit : .input
        case .press(let keys, _): Self.submits(keys) ? .submit : .input
        case .scroll: .light
        default: .input
        }
        // Another app may have come forward on another display.
        let display = switch action {
        case .openApp, .openURL: windows.activeDisplay()
        default: before.view.displayID
        }
        // A zoomed picture shows something else than the whole display does.
        let comparable = display == before.view.displayID && before.view.region == CGDisplayBounds(display)
        return try await observer.settledLook(at: display, after: time, comparedTo: comparable ? before.grid : nil)
    }

    public func situation(on view: ScreenView, in space: OperatorCoordinateSpace) async -> String {
        var lines: [String] = []
        if let front = windows.frontmost() { lines.append("Front app: \(Self.name(front)).") }
        if let pointer = try? synthesizer.cursorPosition(), let point = view.imagePoint(for: pointer, in: space) {
            let over = PrivacyFilter.isExcluded(windows.window(at: pointer)) ? nil : probe.element(at: pointer)?.summary
            lines.append("Mouse pointer: (\(Int(point.x)), \(Int(point.y)))\(over.map { " on \($0)" } ?? "").")
        }
        if !PrivacyFilter.isExcluded(windows.frontmost()), let selection = probe.selectedText() {
            lines.append("Selected text: “\(selection.prefix(1500))”")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Acting

    public func facts(
        about action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace
    ) async -> OperatorActionFacts {
        switch action {
        case .click(let target, let at, _, _, let effect):
            let point = view.desktopPoint(x: at.x, y: at.y, in: space)
            let label = point.flatMap { probe.element(at: $0)?.label }
            return OperatorActionFacts(declared: effect, labels: [target, label].compactMap { $0 })
        case .drag(let target, _, _, let effect):
            return OperatorActionFacts(declared: effect, labels: [target])
        case .type(_, _, let submitting, let effect):
            return OperatorActionFacts(
                declared: effect, keys: submitting ? "return" : nil, bundleID: windows.frontmost()?.bundleID)
        case .press(let keys, let effect):
            return OperatorActionFacts(declared: effect, keys: keys, bundleID: windows.frontmost()?.bundleID)
        default:
            return OperatorActionFacts(declared: .none)
        }
    }

    public func perform(
        _ action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace
    ) async throws -> String {
        func locate(_ point: CGPoint) throws -> CGPoint {
            guard let located = view.desktopPoint(x: point.x, y: point.y, in: space) else {
                throw OperatorInputRefused("(\(Int(point.x)), \(Int(point.y))) is outside the screenshot.")
            }
            let window = windows.window(at: located)
            if PrivacyFilter.isExcluded(window) {
                throw OperatorInputRefused("That point is covered by \(window?.appName ?? "an app"), which the user has hidden from you.")
            }
            return located
        }
        switch action {
        case .click(let target, let at, let button, let count, _):
            let point = try locate(at)
            let hit = probe.element(at: point)?.summary
            await makeWay(point)
            try synthesizer.click(at: point, button: button, clickCount: count)
            return "Clicked \(hit ?? target)."
        case .drag(_, let from, let to, _):
            let (start, end) = (try locate(from), try locate(to))
            await makeWay(start)
            await makeWay(end)
            try synthesizer.drag(from: start, to: end)
            return "Dragged."
        case .scroll(let at, let dx, let dy):
            let point = try locate(at)
            let unit = space == .pixels ? view.region.height / Double(view.imageHeight) : view.region.height / 1000
            await makeWay(point)
            try synthesizer.scroll(right: Self.distance(dx * unit), down: Self.distance(dy * unit), at: point)
            return "Scrolled."
        case .type(let text, let replacing, let submitting, _):
            return try await type(text, replacing: replacing, submitting: submitting)
        case .press(let keys, _):
            try allowKeyboard()
            let chords = Self.chords(in: keys)
            guard !chords.isEmpty else { throw OperatorInputRefused("“\(keys)” is not a key.") }
            for (index, chord) in chords.enumerated() {
                if index > 0 { try await Task.sleep(for: .milliseconds(60)) }
                try synthesizer.pressKey(chord)
            }
            return "Pressed \(chords.joined(separator: ", "))."
        case .openApp(let name):
            return try await open(app: name)
        case .openURL(let address):
            return try await open(address: address)
        default:
            return ""
        }
    }

    private func type(_ text: String, replacing: Bool, submitting: Bool) async throws -> String {
        try allowKeyboard()
        let field = probe.focusedElement()
        if field?.isSecure == true {
            throw OperatorInputRefused("A password field has the keyboard. Ask the user to fill it in themselves.")
        }
        if replacing {
            try synthesizer.pressKey("cmd+a")
            try await Task.sleep(for: .milliseconds(60))
        }
        guard try await paster.paste(text) == .pasted else {
            throw OperatorInputRefused("Nothing accepted the text: no text field has the keyboard. Click the field first.")
        }
        var report = "Entered the text."
        if let value = probe.focusedElement()?.value {
            report = value.contains(text) ? "Entered the text; the field contains it."
                : "Entered the text; the field now reads “\(value.suffix(300))”."
        }
        if submitting {
            try synthesizer.pressKey("return")
            report += " Pressed return."
        }
        return report
    }

    /// Keys go to whichever app is in front, so that is the one that has to be allowed.
    private func allowKeyboard() throws {
        let front = windows.frontmost()
        if PrivacyFilter.isExcluded(front) {
            throw OperatorInputRefused("\(front?.appName ?? "The front app") is in front, and the user has hidden it from you.")
        }
    }

    private func open(app name: String) async throws -> String {
        guard let url = InstalledApps.find(name) else {
            throw OperatorInputRefused("There is no app named “\(name)”.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        return "Opened \(app.localizedName ?? name)."
    }

    private func open(address: String) async throws -> String {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") || text.hasPrefix("x-apple.") ? text : "https://\(text)"),
              ["http", "https", "x-apple.systempreferences"].contains(url.scheme?.lowercased()) else {
            throw OperatorInputRefused("“\(address)” is not a web address.")
        }
        guard NSWorkspace.shared.open(url) else { throw OperatorInputRefused("“\(address)” could not be opened.") }
        return "Opened \(url.absoluteString)."
    }

    // MARK: - Details

    private static func name(_ window: DesktopWindows.Window) -> String {
        window.title.isEmpty || PrivacyFilter.isExcluded(window) ? window.appName : "\(window.appName), window “\(window.title.prefix(120))”"
    }

    private static func distance(_ points: Double) -> Int32 { Int32(min(max(points, -4000), 4000).rounded()) }

    private static func submits(_ keys: String) -> Bool {
        chords(in: keys).contains { $0.hasSuffix("return") || $0.hasSuffix("enter") }
    }

    /// "cmd+a delete" is two presses; names are brought to the spelling the synthesizer knows.
    static func chords(in keys: String) -> [String] {
        let joined = keys.lowercased()
            .replacingOccurrences(of: #"\s*\+\s*"#, with: "+", options: .regularExpression)
        return joined.split { $0.isWhitespace || $0 == "," }.prefix(20).map { chord in
            chord.split(separator: "+").map { aliases[String($0)] ?? String($0) }.joined(separator: "+")
        }.filter { !$0.isEmpty }
    }

    private static let aliases = [
        "⌘": "cmd", "⇧": "shift", "⌥": "option", "⌃": "ctrl", "⏎": "return", "meta": "cmd",
        "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
        "page_up": "pageup", "pgup": "pageup", "page_down": "pagedown", "pgdn": "pagedown",
        "del": "delete", "spacebar": "space", "forward_delete": "forwarddelete",
    ]
}

private extension PrivacyFilter {
    static func isExcluded(_ window: DesktopWindows.Window?) -> Bool {
        window.map { isWindowExcluded(bundleID: $0.bundleID, windowTitle: $0.title) } ?? false
    }
}

/// Finds an app by the name a person would say.
enum InstalledApps {
    private static let folders = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        NSHomeDirectory() + "/Applications", "/System/Library/CoreServices",
    ]

    static func find(_ name: String) -> URL? {
        let apps = folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { $0.hasSuffix(".app") }
                .map { URL(filePath: "\(folder)/\($0)") }
        }
        let named = apps.map { url in (names: names(of: url), url: url) }
        return best(match: name, in: named.map { ($0.names, $0.url) })
    }

    /// The file name, and the name shown in the Finder: "Notes" and "メモ".
    private static func names(of url: URL) -> [String] {
        [url.deletingPathExtension().lastPathComponent,
         FileManager.default.displayName(atPath: url.path(percentEncoded: false)).replacingOccurrences(of: ".app", with: "")]
    }

    /// An exact name, or else the shortest one that contains it: "Chrome" is Google
    /// Chrome rather than Chrome Remote Desktop.
    static func best<App>(match name: String, in apps: [([String], App)]) -> App? {
        let wanted = simplify(name)
        guard !wanted.isEmpty else { return nil }
        if let exact = apps.first(where: { $0.0.contains { simplify($0) == wanted } }) { return exact.1 }
        return apps
            .compactMap { names, app in
                names.map(simplify).filter { $0.contains(wanted) }.map(\.count).min().map { (length: $0, app: app) }
            }
            .min { $0.length < $1.length }?.app
    }

    private static func simplify(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: ".app", with: "").filter { !$0.isWhitespace }
    }
}
