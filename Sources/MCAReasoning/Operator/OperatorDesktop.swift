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
    /// What the field or switch an input went to holds now, if its app says so.
    func state(after action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace) async -> ControlState?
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
        // What appears under a pointer that rests takes a moment to do so.
        case .hover: .submit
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
            let over = isHidden ? nil : probe.element(at: pointer).map(Self.name)
            lines.append("Mouse pointer: (\(Int(point.x)), \(Int(point.y)))\(over.map { " on \($0)" } ?? "").")
        }
        if !keyboardOwners().contains(where: PrivacyFilter.isExcluded), let selection = probe.selectedText() {
            // Cut afterwards: half a key is not recognized as one.
            let text = PrivacyFilter().redactSensitiveText(String(selection.prefix(6000))).prefix(1500)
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
        case .click(let target, let at, _, _, let effect, _):
            let point = view.desktopPoint(x: at.x, y: at.y, in: space)
            let hit = point.flatMap(probe.element)
            let name = [hit?.label].compactMap { $0 }
            // A field is often named after what is done with it, "Send a message to #general", and a
            // click in it does none of that.
            var facts = OperatorActionFacts(
                declared: effect, labels: hit?.isField == true ? [] : [target] + name, buttons: hit?.isButton == true ? name : [])
                .aimed(at: point.flatMap(windows.window))
            if facts.effect != .none { facts.isInDialog = point.map(probe.isInDialog) ?? false }
            return facts
        case .drag(let target, _, let to, let effect):
            let point = view.desktopPoint(x: to.x, y: to.y, in: space)
            let onto = point.flatMap(probe.element)?.label
            return OperatorActionFacts(declared: effect, labels: [target, onto].compactMap { $0 }).aimed(at: point.flatMap(windows.window))
        case .type(let text, let replacing, let submitting, let effect):
            // A shell runs each line it is given, Return or not.
            let runs = OperatorActionFacts.isTerminal(keyboardOwner()?.bundleID) && text.contains(where: \.isNewline)
            return facts(effect, pressing: submitting || runs ? ["return"] : [], typing: text, replacing: replacing)
        case .press(let keys, let effect):
            return facts(effect, pressing: KeyChords.parse(keys))
        case .openURL(let address):
            return OperatorActionFacts(declared: .none, addresses: [address])
        default:
            return OperatorActionFacts(declared: .none)
        }
    }

    private func facts(
        _ effect: OperatorEffect, pressing chords: [String], typing text: String = "", replacing: Bool = false
    ) -> OperatorActionFacts {
        let owner = keyboardOwner()
        let isInBrowser = Self.isBrowser(owner?.bundleID)
        let presses = chords.contains("return") || chords.contains("space")
        let submits = chords.contains { $0.hasSuffix("return") } && !OperatorActionFacts.isTerminal(owner?.bundleID)
        // In an address bar a click on what it suggests does the same as Return.
        let opens = submits || (isInBrowser && !text.isEmpty)
        let field = presses || opens ? probe.focusedElement() : nil
        return OperatorActionFacts(
            declared: effect, buttons: presses ? probe.buttonsForReturn() : [], chords: chords,
            isWebComposer: presses && field?.role == "AXTextArea" && isInBrowser,
            text: submits ? field?.value.map { String($0.suffix(2000)) } : nil,
            addresses: opens ? [address(in: field?.value ?? "", typing: text, replacing: replacing, inBrowser: isInBrowser)].compactMap { $0 } : [])
            .aimed(at: owner)
    }

    /// The address that a field holds once `text` has been typed, unless it is a field of a page.
    private func address(in held: String, typing text: String, replacing: Bool, inBrowser: Bool) -> String? {
        // An address bar has one line.
        guard !held.contains(where: \.isNewline), !probe.isKeyboardInPage() else { return nil }
        // A click in it selects all there is.
        let isReplaced = replacing || held.trimmingCharacters(in: .whitespacesAndNewlines) == probe.selectedText()
        // A dialog asks for the name of a file more often than for an address.
        return OperatorActionFacts.address(
            typed: isReplaced && !text.isEmpty ? text : held + text, inBrowser: inBrowser && !probe.isKeyboardInDialog())
    }

    /// Usually the app in front. A floating panel, such as a terminal that drops down, takes the
    /// keyboard without coming to the front.
    private func keyboardOwner() -> DesktopWindows.Window? {
        let front = windows.frontmost()
        // A page in Safari belongs to a process of its own that is no app.
        guard let pid = probe.focusedProcess(), pid != front?.processID,
              NSRunningApplication(processIdentifier: pid).map({ $0.activationPolicy != .prohibited }) == true else { return front }
        return windows.window(ofProcess: pid) ?? front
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
        case .click(let target, let at, let button, let count, _, let holding):
            let point = try locate(at)
            let hit = probe.element(at: point).map(Self.name)
            let keys = try holding.isEmpty ? [] : EventSynthesizer.parseModifiers(holding)
            await makeWay(point)
            try EventSynthesizer.$modifierFlags.withValue(keys) {
                try synthesizer.click(at: point, button: button, clickCount: count)
            }
            return "Clicked \(hit ?? target)\(holding.isEmpty ? "" : " with \(holding)")."
        case .hover(let target, let at):
            let point = try locate(at)
            let hit = probe.element(at: point).map(Self.name)
            await makeWay(point)
            // Entering is what opens a menu, and a pointer that was there already does not enter.
            try synthesizer.mouseMove(to: CGPoint(x: max(point.x - 2, view.region.minX), y: point.y))
            try await Task.sleep(for: .milliseconds(30))
            try synthesizer.mouseMove(to: point)
            return "Pointing at \(hit ?? target)."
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

    public func state(
        after action: OperatorAction, on view: ScreenView, in space: OperatorCoordinateSpace
    ) async -> ControlState? {
        guard let owner = keyboardOwner(), !PrivacyFilter.isExcluded(owner),
              owner.processID != ProcessInfo.processInfo.processIdentifier,
              !OperatorActionFacts.isTerminal(owner.bundleID) else { return nil }
        let state: ControlState? = switch action {
        case .click(_, let at, .left, _, _, _): view.desktopPoint(x: at.x, y: at.y, in: space).flatMap(probe.state)
        case .type: probe.fieldState()
        default: nil
        }
        if case .toggle = state { return state }
        // The keyboard is in one cell while the next is being clicked.
        if Self.isTable(role: probe.focusedElement()?.role, bundleID: owner.bundleID, title: owner.title) { return nil }
        guard case .field(let text?) = state else { return state }
        // What the model has just entered comes back the way it wrote it, line breaks and all.
        if case .type(let entered, _, _, _) = action, Self.squeezed(entered) == Self.squeezed(text) { return .field(text: entered) }
        return .field(text: Self.oneLine(text))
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
        // What Return would do was judged by where the keyboard is now and what is in the field.
        if let last = chords.lastIndex(where: { ["return", "space"].contains(Self.key(of: $0)) }),
           let change = chords[..<last].first(where: { !Self.harmlessBeforeReturn.contains(Self.key(of: $0)) }) {
            throw OperatorInputRefused("Press \(change) by itself and look at the result before pressing return or space.")
        }
        if chords.contains("cmd+v") { await paster.returnClipboard() }
        for (index, chord) in chords.enumerated() {
            if index > 0 { try await Task.sleep(for: .milliseconds(60)) }
            try synthesizer.pressKey(chord)
        }
        return "Pressed \(chords.joined(separator: ", "))."
    }

    /// Keys that leave the keyboard where it is, and the text as it is.
    private static let harmlessBeforeReturn: Set<String> = [
        "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "escape", "return",
    ]

    private static func key(of chord: String) -> String { chord.split(separator: "+").last.map(String.init) ?? chord }

    private func type(_ text: String, replacing: Bool, submitting: Bool) async throws -> String {
        try allowKeyboard()
        if probe.focusedElement()?.isSecure == true {
            throw OperatorInputRefused("A password field has the keyboard. Ask the user to fill it in themselves.")
        }
        if replacing {
            let owner = keyboardOwner()
            if Self.isTable(role: probe.focusedElement()?.role, bundleID: owner?.bundleID, title: owner?.title ?? "") {
                throw OperatorInputRefused(
                    "This is a table, where replacing would overwrite every cell. To replace one cell, click it once and enter the text with replace: false.")
            }
            try synthesizer.pressKey("cmd+a")
            try await Task.sleep(for: .milliseconds(60))
        }
        guard try await paster.paste(text) == .pasted else {
            throw OperatorInputRefused("Nothing accepted the text: no text field has the keyboard. Click the field first.")
        }
        guard submitting else { return "Entered the text." }
        // Return sends whatever is in the field, so it has to be the text, and the field may need a
        // moment to show it.
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(80)) }
            let value = probe.focusedElement()?.value
            guard value.map({ Self.contains($0, text) }) ?? true else { continue }
            try Task.checkCancellation()
            try synthesizer.pressKey("return")
            return "Entered the text and pressed return."
        }
        return "Entered the text. Return was not pressed, because the text does not seem to be there."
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
            : "\(window.appName), window “\(oneLine(window.title).prefix(120))”"
    }

    /// "button “送信”".
    static func name(_ element: AccessibilityProbe.Element) -> String {
        var element = element
        // Cut afterwards: half a key is not recognized as one.
        element.label = element.label.map { String(oneLine(String($0.prefix(1000))).prefix(80)) }
        return element.summary
    }

    /// Text from the screen, as it may appear in a sentence of the app's own.
    static func oneLine(_ text: String) -> String {
        PrivacyFilter().redactSensitiveText(text.split(whereSeparator: \.isNewline).joined(separator: " "))
    }

    /// Whether "select all" would select every cell or row instead of the text in one field.
    static func isTable(role: String?, bundleID: String?, title: String) -> Bool {
        if let role, ["AXTable", "AXOutline", "AXList", "AXGrid", "AXBrowser", "AXCell", "AXRow"].contains(role) { return true }
        guard let bundleID else { return false }
        if ["com.microsoft.Excel", "com.apple.Numbers", "com.apple.iWork.Numbers"].contains(bundleID) {
            return !["AXTextField", "AXComboBox"].contains(role)
        }
        // Google Sheets keeps the keyboard in an invisible field, also when no cell is being edited.
        return isBrowser(bundleID)
            && ["Google スプレッドシート", "Google Sheets", "Google 스프레드시트", ".xlsx"].contains(where: title.contains)
    }

    /// A browser, or a page that one of them has made an app of: com.google.Chrome.app.…,
    /// com.apple.Safari.WebApp.….
    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return AXBrowserDriver.browserBundleIDs.contains { bundleID == $0 || bundleID.hasPrefix("\($0).") }
    }

    /// Whether a field shows the end of what was entered, however it wraps the lines.
    static func contains(_ value: String, _ text: String) -> Bool { squeezed(value).contains(String(squeezed(text).suffix(60))) }

    private static func squeezed(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    private static func distance(_ points: Double) -> Int32 { Int32(min(max(points, -4000), 4000).rounded()) }
}

private extension OperatorActionFacts {
    func aimed(at window: DesktopWindows.Window?) -> OperatorActionFacts {
        var facts = self
        facts.bundleID = window?.bundleID
        facts.app = window?.appName
        facts.window = window.flatMap { $0.title.isEmpty ? nil : $0.title }
        return facts
    }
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
