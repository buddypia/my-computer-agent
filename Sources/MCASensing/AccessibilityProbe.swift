import AppKit
import ApplicationServices
import Foundation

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
            return "\(kind) “\(label.prefix(80))”"
        }
    }

    private static let timeout: Float = 0.25

    public init() {}

    /// The control at a point: the nearest thing with a name, looking outward from
    /// the innermost element. The innermost one is often the icon or the text inside
    /// a button rather than the button.
    public func element(at point: CGPoint) -> Element? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Self.timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              var current = hit else { return nil }
        var first: Element?
        for _ in 0..<4 {
            guard let element = describe(current) else { break }
            if Self.controls.contains(element.role), element.label != nil { return element }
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

    /// The text selected in the focused element, if the app exposes it.
    public func selectedText() -> String? {
        guard let element = focused(), copyString(element, kAXSubroleAttribute) != kAXSecureTextFieldSubrole as String,
              let text = copyString(element, kAXSelectedTextAttribute)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static let controls: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXLink",
        "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXComboBox", "AXTab",
    ]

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

    private func copyElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let text = value as? String, !text.isEmpty else { return nil }
        return text
    }
}
