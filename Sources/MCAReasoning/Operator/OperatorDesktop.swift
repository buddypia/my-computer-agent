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
    /// The display `view` is of, as it is now: all of it, or only the part `view` shows.
    func look(again view: ScreenView, closely: Bool) async throws -> ScreenShot
    func zoom(into region: CGRect, of view: ScreenView) async throws -> ScreenShot
    /// Waits for the screen to settle after `action`, then looks.
    func look(after action: OperatorAction, before: ScreenShot) async throws -> (shot: ScreenShot, change: ScreenChange)
    /// What the user means by "this": the pointer, what is under it, the selection.
    func situation(on view: ScreenView, in space: OperatorCoordinateSpace) async -> String
    /// What an input would hit, for deciding whether to ask first.
    func facts(about action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace) async -> OperatorActionFacts
    /// - Returns: what was done, in words for the model.
    func perform(_ action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace) async throws -> String
    /// Gives back what was borrowed from the user: the clipboard.
    func putBack() async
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

    public func look(again view: ScreenView, closely: Bool) async throws -> ScreenShot {
        if closely, view.region != CGDisplayBounds(view.displayID) {
            return try await observer.zoom(into: view.region, of: view.displayID)
        }
        return try await observer.look(at: view.displayID)
    }

    public func zoom(into region: CGRect, of view: ScreenView) async throws -> ScreenShot {
        let whole = CGDisplayBounds(view.displayID)
        // A sliver enlarged is still a sliver; some surroundings make it readable.
        let wide = region.insetBy(dx: min(0, (region.width - 320) / 2), dy: min(0, (region.height - 200) / 2))
        return try await observer.zoom(into: wide.intersection(whole), of: view.displayID)
    }

    public func look(after action: OperatorAction, before: ScreenShot) async throws -> (shot: ScreenShot, change: ScreenChange) {
        let time: SettleTime = switch action {
        case .openApp, .openURL: .open
        case .type(_, _, let submitting, _): submitting ? .submit : .input
        case .press(let keys, _): KeyChords.parse(keys).contains { $0.hasSuffix("return") } ? .submit : .input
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
            let isHidden = windows.covering(pointer).contains(where: PrivacyFilter.isExcluded)
            let over = isHidden ? nil : probe.element(at: pointer).map { Self.oneLine($0.summary) }
            lines.append("Mouse pointer: (\(Int(point.x)), \(Int(point.y)))\(over.map { " on \($0)" } ?? "").")
        }
        if !keyboardOwners().contains(where: PrivacyFilter.isExcluded), let selection = probe.selectedText() {
            let text = PrivacyFilter().redactSensitiveText(String(selection.prefix(1500)))
                .replacingOccurrences(of: "<<<", with: "‹‹‹").replacingOccurrences(of: ">>>", with: "›››")
            lines.append("Selected text, between the arrows:\n<<<\n\(text)\n>>>")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Judging

    public func facts(
        about action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace
    ) async -> OperatorActionFacts {
        switch action {
        case .click(let target, let at, _, _, let effect):
            let point = view.desktopPoint(x: at.x, y: at.y, in: space)
            let hit = point.flatMap(probe.element)
            let name = [hit?.label].compactMap { $0 }
            return OperatorActionFacts(
                declared: effect, labels: [target] + name, buttons: hit?.isButton == true ? name : [],
                bundleID: point.flatMap(windows.window)?.bundleID)
        case .drag(let target, _, let to, let effect):
            let onto = view.desktopPoint(x: to.x, y: to.y, in: space).flatMap(probe.element)?.label
            return OperatorActionFacts(declared: effect, labels: [target, onto].compactMap { $0 })
        case .type(let text, _, let submitting, let effect):
            // A shell runs each line it is given, Return or not.
            let runs = OperatorActionFacts.isTerminal(windows.frontmost()?.bundleID) && text.contains(where: \.isNewline)
            return facts(effect, pressing: submitting || runs ? ["return"] : [])
        case .press(let keys, let effect):
            return facts(effect, pressing: KeyChords.parse(keys))
        default:
            return OperatorActionFacts(declared: .none)
        }
    }

    private func facts(_ effect: OperatorEffect, pressing chords: [String]) -> OperatorActionFacts {
        let bundleID = windows.frontmost()?.bundleID
        let presses = chords.contains("return") || chords.contains("space")
        return OperatorActionFacts(
            declared: effect, buttons: presses ? probe.buttonsForReturn() : [], chords: chords, bundleID: bundleID,
            isWebComposer: presses && bundleID.map(AXBrowserDriver.browserBundleIDs.contains) == true
                && probe.focusedElement()?.role == "AXTextArea")
    }

    // MARK: - Acting

    public func perform(
        _ action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace
    ) async throws -> String {
        func locate(_ point: CGPoint) throws -> CGPoint {
            guard let located = view.desktopPoint(x: point.x, y: point.y, in: space) else {
                // Not as an Int: the numbers this is about may be too large for one.
                throw OperatorInputRefused(String(format: "(%.0f, %.0f) is outside the screenshot.", point.x, point.y))
            }
            if let hidden = windows.covering(located).first(where: PrivacyFilter.isExcluded) {
                throw OperatorInputRefused("That point is covered by \(hidden.appName), which the user has hidden from you.")
            }
            return located
        }
        switch action {
        case .click(let target, let at, let button, let count, _):
            let point = try locate(at)
            let hit = probe.element(at: point).map { Self.oneLine($0.summary) }
            await makeWay(point)
            try synthesizer.click(at: point, button: button, clickCount: count)
            return "Clicked \(hit ?? target)."
        case .drag(_, let from, let to, _):
            let (start, end) = (try locate(from), try locate(to))
            await makeWay(start)
            await makeWay(end)
            try await drag(from: start, to: end)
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
            return try await press(keys)
        case .openApp(let name):
            return try await open(app: name)
        case .openURL(let address):
            return try await open(address: address)
        default:
            return ""
        }
    }

    public func putBack() async { await paster.returnClipboard() }

    /// Moves the way a hand does: what is dropped on usually notices only what passes over it.
    private func drag(from start: CGPoint, to end: CGPoint) async throws {
        try synthesizer.mouseMove(to: start)
        try await Task.sleep(for: .milliseconds(40))
        try synthesizer.leftMouse(down: true)
        do {
            let steps = 16
            for step in 1...steps {
                try await Task.sleep(for: .milliseconds(step == 1 ? 90 : 16))
                let way = Double(step) / Double(steps)
                try synthesizer.mouseMove(to: CGPoint(x: start.x + (end.x - start.x) * way, y: start.y + (end.y - start.y) * way))
            }
            try await Task.sleep(for: .milliseconds(150))
        } catch {
            try? synthesizer.leftMouse(down: false)
            throw error
        }
        try synthesizer.leftMouse(down: false)
    }

    private func press(_ keys: String) async throws -> String {
        try allowKeyboard()
        let chords = KeyChords.parse(keys)
        guard !chords.isEmpty else { throw OperatorInputRefused("“\(keys)” is not a key.") }
        // All of them before the first is sent: half a sequence is worse than none.
        for chord in chords where (try? EventSynthesizer().parseKeyChord(chord)) == nil {
            throw OperatorInputRefused("There is no key named “\(chord)”.")
        }
        // What Return would press was judged by where the keyboard is now, and Tab moves it.
        if let tab = chords.firstIndex(where: { $0.hasSuffix("tab") }),
           chords[tab...].contains(where: { $0.hasSuffix("return") || $0.hasSuffix("space") }) {
            throw OperatorInputRefused("Press tab by itself and see what it selects before pressing return or space.")
        }
        if chords.contains("cmd+v") { await paster.returnClipboard() }
        for (index, chord) in chords.enumerated() {
            if index > 0 { try await Task.sleep(for: .milliseconds(60)) }
            try synthesizer.pressKey(chord)
        }
        return "Pressed \(chords.joined(separator: ", "))."
    }

    private func type(_ text: String, replacing: Bool, submitting: Bool) async throws -> String {
        try allowKeyboard()
        if probe.focusedElement()?.isSecure == true {
            throw OperatorInputRefused("A password field has the keyboard. Ask the user to fill it in themselves.")
        }
        if replacing {
            try synthesizer.pressKey("cmd+a")
            try await Task.sleep(for: .milliseconds(60))
        }
        guard try await paster.paste(text) == .pasted else {
            throw OperatorInputRefused("Nothing accepted the text: no text field has the keyboard. Click the field first.")
        }
        // The app has the text; the field may need a moment to show it.
        var value: String?
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(80)) }
            value = probe.focusedElement()?.value
            if value.map({ Self.contains($0, text) }) ?? true { break }
        }
        let isThere = value.map { Self.contains($0, text) }
        var report = "Entered the text."
        if isThere == true {
            report = "Entered the text; the field contains it."
        } else if let value, !OperatorActionFacts.isTerminal(windows.frontmost()?.bundleID) {
            report = "Entered the text; the field now reads “\(Self.oneLine(String(value.suffix(300))))”."
        }
        guard submitting else { return report }
        // Return sends whatever is in the field, so it has to be the text.
        guard isThere != false else { return "\(report) Return was not pressed, because the text does not seem to be there." }
        try Task.checkCancellation()
        try synthesizer.pressKey("return")
        return "\(report) Pressed return."
    }

    /// The app in front, and whatever has the keyboard if that is something else.
    private func keyboardOwners() -> [DesktopWindows.Window] {
        [windows.frontmost(), probe.focusedProcess().flatMap(windows.window(ofProcess:))].compactMap { $0 }
    }

    private func allowKeyboard() throws {
        let owners = keyboardOwners()
        if let hidden = owners.first(where: PrivacyFilter.isExcluded) {
            throw OperatorInputRefused("\(hidden.appName) has the keyboard, and the user has hidden it from you.")
        }
        if owners.contains(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
            throw OperatorInputRefused("A window of this assistant has the keyboard. Click the window the input is meant for first.")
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
        window.title.isEmpty || PrivacyFilter.isExcluded(window) ? window.appName
            : "\(window.appName), window “\(oneLine(String(window.title.prefix(120))))”"
    }

    /// Text from the screen, as it may appear in a sentence of the app's own.
    static func oneLine(_ text: String) -> String {
        PrivacyFilter().redactSensitiveText(text.split(whereSeparator: \.isNewline).joined(separator: " "))
    }

    /// Whether a field shows the end of what was entered, however it wraps the lines.
    static func contains(_ value: String, _ text: String) -> Bool {
        value.filter { !$0.isWhitespace }.contains(String(text.filter { !$0.isWhitespace }.suffix(60)))
    }

    private static func distance(_ points: Double) -> Int32 { Int32(min(max(points, -4000), 4000).rounded()) }
}

private extension PrivacyFilter {
    static func isExcluded(_ window: DesktopWindows.Window) -> Bool {
        isWindowExcluded(bundleID: window.bundleID, windowTitle: window.title)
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
