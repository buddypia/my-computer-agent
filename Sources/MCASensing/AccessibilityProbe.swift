import AppKit
import ApplicationServices
import Foundation

/// What a control holds after it was used, as far as its app says.
///
/// A picture hardly shows it: a field that has only got the keyboard looks like one that
/// has been filled in.
public enum ControlState: Sendable, Equatable {
    /// A text field that has the keyboard. `text` is `nil` where it is not to be repeated: a
    /// password, something long, or the app does not say.
    case field(text: String?)
    case toggle(isOn: Bool)
    /// The keyboard is in another text field than the one asked about.
    case elsewhere
}

/// Small, bounded questions to the accessibility API: what is under this point,
/// what has the keyboard, what is selected.
///
/// Unlike ``AccessibilityInspector`` this never walks a tree. Each answer costs a
/// few messages to one app, each with a short timeout, so it can be asked around
/// every input without slowing it down. `nil` means "the app did not say", which
/// is common and never an error.
public struct AccessibilityProbe: Sendable {
    public struct Element: Sendable, Equatable {
        public var role: String
        public var label: String?
        public var value: String?
        /// A password field. Nothing is ever typed into one, and its value is not read.
        public var isSecure: Bool

        public init(role: String, label: String? = nil, value: String? = nil, isSecure: Bool = false) {
            self.role = role
            self.label = label
            self.value = value
            self.isSecure = isSecure
        }

        /// "button “送信”", as the model and the log read it.
        public var summary: String {
            let kind = role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role
            guard let label, !label.isEmpty else { return kind }
            return "\(kind) “\(label)”"
        }

        /// Whether pressing it does something, so that its name says what.
        public var isButton: Bool { ["AXButton", "AXMenuItem"].contains(role) }
        public var isField: Bool { AccessibilityProbe.fields.contains(role) }
    }

    private static let timeout: Float = 0.25

    public init() {}

    /// The control at a point: the nearest thing with a name, looking outward from
    /// the innermost element. The innermost one is often the icon or the text inside
    /// a button rather than the button.
    public func element(at point: CGPoint) -> Element? {
        guard var current = innermost(at: point) else { return nil }
        var first: Element?
        for _ in 0..<4 {
            guard let element = describe(current) else { break }
            if Self.controls.contains(element.role) || element.isField, element.label != nil { return element }
            if first == nil || (first?.label == nil && element.label != nil) { first = element }
            guard let parent = copyElement(current, kAXParentAttribute) else { break }
            current = parent
        }
        return first
    }

    /// Whatever would receive typed text now.
    public func focusedElement() -> Element? {
        focused().flatMap { describe($0, readingValue: true) }
    }

    /// The control at a point that has just been clicked: a field that got the keyboard, a switch.
    public func state(at point: CGPoint) -> ControlState? {
        let field = focusedField()
        if let field, field.frame.insetBy(dx: -8, dy: -8).contains(point) { return .field(text: text(in: field.element)) }
        var current = innermost(at: point)
        for _ in 0..<4 {
            guard let element = current else { break }
            if ["AXCheckBox", "AXRadioButton"].contains(copyString(element, kAXRoleAttribute)) {
                // Neither on nor off is possible as well.
                return switch (copy(element, kAXValueAttribute) as? NSNumber)?.intValue {
                case 0: .toggle(isOn: false)
                case 1: .toggle(isOn: true)
                default: nil
                }
            }
            current = copyElement(element, kAXParentAttribute)
        }
        return field == nil ? nil : .elsewhere
    }

    /// The text field that has the keyboard.
    public func fieldState() -> ControlState? {
        focusedField().map { .field(text: text(in: $0.element)) }
    }

    /// The process that has the keyboard. Usually the app in front, but a floating panel can
    /// take the keyboard without coming to the front.
    public func focusedProcess() -> pid_t? { focused().flatMap(processID) }

    /// The names of the buttons Return would press: the one that has the keyboard, and the
    /// default button of its dialog.
    public func buttonsForReturn() -> [String] {
        guard let element = focused() else { return [] }
        var found = describe(element).flatMap { $0.isButton || $0.role == "AXLink" ? $0.label : nil }.map { [$0] } ?? []
        for container in [kAXTopLevelUIElementAttribute, kAXWindowAttribute] {
            if let window = copyElement(element, container), let button = copyElement(window, kAXDefaultButtonAttribute),
               let label = describe(button)?.label, !found.contains(label) { found.append(label) }
        }
        return found
    }

    /// Whether what is at a point belongs to a dialog, a sheet or an alert of a page.
    public func isInDialog(at point: CGPoint) -> Bool { isInside(innermost(at: point), isDialog) }

    /// Whether the keyboard is in something that opens addresses: not in a web page, nor in a dialog
    /// that asks for the name of a file. The page of a new tab belongs to the browser.
    public func isKeyboardOutsidePages() -> Bool {
        !isInside(focused()) { element, role in
            isDialog(element, role: role) || (role == "AXWebArea"
                && (copy(element, kAXURLAttribute) as? URL)?.scheme.map(["http", "https", "file"].contains) == true)
        }
    }

    private func isDialog(_ element: AXUIElement, role: String) -> Bool {
        role == kAXSheetRole as String || copyString(element, kAXSubroleAttribute).map(Self.dialogs.contains) == true
    }

    private func isInside(_ element: AXUIElement?, _ matches: (AXUIElement, String) -> Bool) -> Bool {
        var current = element
        for _ in 0..<60 {
            guard let element = current, let role = copyString(element, kAXRoleAttribute) else { return false }
            if matches(element, role) { return true }
            if role == kAXWindowRole as String { return false }
            current = copyElement(element, kAXParentAttribute)
        }
        return false
    }

    /// The text selected in the focused element, if the app exposes it.
    public func selectedText() -> String? {
        guard let element = focused(), copyString(element, kAXSubroleAttribute) != kAXSecureTextFieldSubrole as String,
              let text = copyString(element, kAXSelectedTextAttribute)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static let fields: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
    private static let controls: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXLink",
        "AXCheckBox", "AXRadioButton", "AXTab",
    ]

    /// By subrole. The last two are what browsers call the dialogs of a page.
    private static let dialogs: Set<String> = ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"]

    private func innermost(at point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Self.timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        // This app's own panels float above the thing the question is about.
        if hit.flatMap(processID) == ProcessInfo.processInfo.processIdentifier {
            guard let below = DesktopWindows().window(at: point)?.processID else { return nil }
            let app = AXUIElementCreateApplication(below)
            AXUIElementSetMessagingTimeout(app, Self.timeout)
            hit = nil
            guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        }
        return hit
    }

    private func focusedField() -> (element: AXUIElement, frame: CGRect)? {
        guard let element = focused(), copyString(element, kAXRoleAttribute).map(Self.fields.contains) == true,
              let frame = frame(of: element),
              // An editor that draws its text itself keeps the keyboard in a field nobody sees, too
              // small or far off the screen, and what that holds is not what is on the page.
              frame.width >= 8, frame.height >= 8,
              DesktopWindows.displays().contains(where: { CGDisplayBounds($0).intersects(frame) }) else { return nil }
        return (element, frame)
    }

    private func text(in field: AXUIElement) -> String? {
        guard copyString(field, kAXSubroleAttribute) != kAXSecureTextFieldSubrole as String,
              (copy(field, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue ?? 0 <= 2000 else { return nil }
        return copy(field, kAXValueAttribute) as? String
    }

    private func focused() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Self.timeout)
        if let element = copyElement(system, kAXFocusedUIElementAttribute) { return element }
        // Some apps only answer when asked directly.
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        return copyElement(app, kAXFocusedUIElementAttribute)
    }

    private func describe(_ element: AXUIElement, readingValue: Bool = false) -> Element? {
        AXUIElementSetMessagingTimeout(element, Self.timeout)
        guard let role = copyString(element, kAXRoleAttribute) else { return nil }
        let isSecure = copyString(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String
        var label = copyString(element, kAXTitleAttribute) ?? copyString(element, kAXDescriptionAttribute)
        if label == nil, role == "AXStaticText", !isSecure { label = copyString(element, kAXValueAttribute) }
        if label == nil { label = copyString(element, kAXPlaceholderValueAttribute) }
        let value = readingValue && !isSecure ? copyString(element, kAXValueAttribute) : nil
        return Element(role: role, label: label, value: value, isSecure: isSecure)
    }

    private func processID(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    private func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private func copyElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let text = copy(element, attribute) as? String, !text.isEmpty else { return nil }
        return text
    }

    /// In global screen coordinates.
    private func frame(of element: AXUIElement) -> CGRect? {
        func read(_ attribute: String) -> AXValue? {
            guard let value = copy(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            return unsafeDowncast(value, to: AXValue.self)
        }
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = read(kAXPositionAttribute), AXValueGetValue(position, .cgPoint, &origin),
              let extent = read(kAXSizeAttribute), AXValueGetValue(extent, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
