import CoreGraphics
import Foundation
import MCACore
import MCASensing

/// One thing the operator can do, decoded from a tool call.
///
/// Points and rectangles are on the picture the model was shown; mapping them onto
/// the desktop needs the ``ScreenView`` that picture came from.
public enum OperatorAction: Sendable, Equatable {
    /// `holding` is the keys held down meanwhile, as in "cmd+shift".
    case click(target: String, at: CGPoint, button: MouseButton, count: Int, effect: OperatorEffect, holding: String = "")
    case hover(target: String, at: CGPoint)
    case drag(target: String, from: CGPoint, to: CGPoint, effect: OperatorEffect)
    case type(text: String, replacing: Bool, submitting: Bool, effect: OperatorEffect)
    case press(keys: String, effect: OperatorEffect)
    case scroll(at: CGPoint, dx: Double, dy: Double)
    case openApp(String)
    case openURL(String)
    case zoom(CGRect)
    case look(display: Int)
    case wait(seconds: Double)
    case pointOut([Mark])
    case search(String)
    case readMeeting

    public struct Mark: Sendable, Equatable {
        public var rect: CGRect
        public var label: String

        public init(rect: CGRect, label: String) {
            self.rect = rect
            self.label = label
        }
    }

    public struct Malformed: Error, Equatable, CustomStringConvertible {
        public var description: String
    }

    /// Whether the action changes the desktop, and so has to wait its turn and be
    /// followed by a look at the result.
    var isInput: Bool {
        switch self {
        case .click, .hover, .drag, .type, .press, .scroll, .openApp, .openURL: true
        case .zoom, .look, .wait, .pointOut, .search, .readMeeting: false
        }
    }

    /// Whether it amounts to the same input once more. A model rarely names the same pixel twice.
    func isAlike(_ other: OperatorAction) -> Bool {
        func isNear(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) <= 12 && abs(a.y - b.y) <= 12 }
        return switch (self, other) {
        case let (.click(_, point, button, count, _, keys), .click(_, point2, button2, count2, _, keys2)):
            isNear(point, point2) && button == button2 && count == count2 && keys == keys2
        case let (.scroll(point, dx, dy), .scroll(point2, dx2, dy2)):
            isNear(point, point2) && dx.sign == dx2.sign && dy.sign == dy2.sign
        case let (.type(text, _, _, _), .type(text2, _, _, _)): text == text2
        case let (.press(keys, _), .press(keys2, _)): keys == keys2
        default: self == other
        }
    }

    // MARK: - Decoding

    /// What a call asks for, as the inputs to send one after the other.
    ///
    /// Filling in a field is two, a click and the text: what Return would do there is only
    /// known once the field has the keyboard.
    static func steps(of call: ToolCall) throws -> [OperatorAction] {
        guard call.name == "fill_field" else { return [try OperatorAction(call)] }
        let read = try Arguments(call)
        return [
            .click(target: read.optionalText("target") ?? "", at: try read.point("x", "y"), button: .left, count: 1, effect: .none),
            .type(
                text: try read.text("text"), replacing: read.flag("replace"),
                submitting: read.flag("submit"), effect: read.effect),
        ]
    }

    public init(_ call: ToolCall) throws {
        let read = try Arguments(call)
        switch call.name {
        case "click":
            self = .click(
                target: read.optionalText("target") ?? "", at: try read.point("x", "y"),
                button: read.optionalText("button") == "right" ? .right : .left,
                // Clamped first: a number too large for an Int is a crash.
                count: Int(min(max(read.optionalNumber("count") ?? 1, 1), 3)), effect: read.effect,
                holding: Self.modifiers.first { $0 == read.optionalText("modifiers") } ?? "")
        case "hover": self = .hover(target: read.optionalText("target") ?? "", at: try read.point("x", "y"))
        case "drag":
            self = .drag(
                target: read.optionalText("target") ?? "", from: try read.point("from_x", "from_y"),
                to: try read.point("to_x", "to_y"), effect: read.effect)
        case "type_text":
            self = .type(
                text: try read.text("text"), replacing: read.flag("replace"),
                submitting: read.flag("submit"), effect: read.effect)
        case "press_keys":
            self = .press(keys: try read.text("keys"), effect: read.effect)
        case "scroll":
            self = .scroll(at: try read.point("x", "y"), dx: read.optionalNumber("dx") ?? 0, dy: read.optionalNumber("dy") ?? 0)
        case "open_app": self = .openApp(try read.text("name"))
        case "open_url": self = .openURL(try read.text("url"))
        case "zoom": self = .zoom(try read.rect())
        case "look_at_display": self = .look(display: Int(min(max(try read.number("number"), 0), 1000)))
        case "wait": self = .wait(seconds: min(max(try read.number("seconds"), 0.2), 10))
        case "point_out":
            let marks = (read.values["marks"] as? [[String: Any]] ?? []).map { Arguments(tool: call.name, values: $0) }
            guard !marks.isEmpty else { throw Malformed(description: "point_out needs at least one mark.") }
            self = .pointOut(try marks.prefix(8).map { Mark(rect: try $0.rect(), label: $0.optionalText("label") ?? "") })
        case "search_web": self = .search(try read.text("query"))
        case "read_meeting": self = .readMeeting
        default: throw Malformed(description: "There is no tool named \(call.name).")
        }
    }

    /// Reads arguments leniently about numbers written as strings, which every
    /// provider produces now and then, and strictly about missing ones.
    private struct Arguments {
        let tool: String
        let values: [String: Any]

        init(tool: String, values: [String: Any]) {
            self.tool = tool
            self.values = values
        }

        init(_ call: ToolCall) throws {
            guard let object = try? JSONSerialization.jsonObject(with: call.arguments) as? [String: Any] else {
                throw Malformed(description: "The arguments of \(call.name) are not a JSON object.")
            }
            self.init(tool: call.name, values: object)
        }

        func optionalNumber(_ key: String) -> Double? {
            let number = (values[key] as? NSNumber)?.doubleValue ?? (values[key] as? String).flatMap(Double.init)
            return number.flatMap { $0.isFinite ? $0 : nil }
        }
        func number(_ key: String) throws -> Double {
            guard let number = optionalNumber(key) else { throw Malformed(description: "\(tool) needs a number for \(key).") }
            return number
        }
        func optionalText(_ key: String) -> String? { values[key] as? String }
        func text(_ key: String) throws -> String {
            guard let text = optionalText(key), !text.isEmpty else { throw Malformed(description: "\(tool) needs text for \(key).") }
            return text
        }
        func flag(_ key: String) -> Bool { (values[key] as? NSNumber)?.boolValue ?? false }
        func point(_ x: String, _ y: String) throws -> CGPoint { CGPoint(x: try number(x), y: try number(y)) }
        func rect() throws -> CGRect {
            CGRect(x: try number("x"), y: try number("y"), width: max(try number("width"), 1), height: max(try number("height"), 1))
        }
        /// An effect the model made up is treated as the cautious one.
        var effect: OperatorEffect {
            guard let name = optionalText("effect") else { return .none }
            return OperatorEffect(rawValue: name) ?? .send
        }
    }

    // MARK: - Tools

    private static let modifiers = ["cmd", "shift", "option", "ctrl", "cmd+shift"]

    /// - Parameters:
    ///   - picture: size of the picture the coordinates refer to, spelled out because
    ///     models are markedly more accurate when told it.
    ///   - displays: how many displays there are. The tool for switching between them
    ///     exists only when there is something to switch to.
    ///   - hasMeeting: whether there is a meeting to read about, going on or just over.
    public static func tools(
        coordinates: OperatorCoordinateSpace, picture: CGSize, displays: Int, hasMeeting: Bool = false
    ) -> [ToolDefinition] {
        let where_ = switch coordinates {
        case .pixels: "x and y are pixels of the latest screenshot (\(Int(picture.width))x\(Int(picture.height)))"
        case .normalized1000: "x and y are positions on the latest screenshot from 0 to 1000 (left to right, top to bottom)"
        }
        let effects = """
            What this input does by itself. none: nothing that matters outside this screen, or easily undone \
            (opening, selecting, writing a draft, saving the user's own note, setting or appointment). send: sends, \
            posts, publishes, submits or shares, so that other people get to see it. delete: deletes or overwrites. \
            pay: buys or pays. permission: grants access or accepts terms. install: installs. run: runs a command.
            """
        let effect: [String: Any] = ["type": "string", "enum": OperatorEffect.allCases.map(\.rawValue), "description": effects]
        let shortEffect: [String: Any] = ["type": "string", "enum": OperatorEffect.allCases.map(\.rawValue), "description": "As for click."]
        let integer: [String: Any] = ["type": "integer"]
        let string: [String: Any] = ["type": "string"]
        func described(_ type: String, _ text: String) -> [String: Any] { ["type": type, "description": text] }
        // Only the newest picture is kept, so what an earlier one said has to be written down.
        let note = described("string", "What you read on this screen that a later step or the answer needs, word for word: "
            + "an amount, a name, a date, a sentence. You will not see this screen again. Empty if nothing.")
        let shortNote = described("string", "As for click.")
        let replace = described(
            "boolean",
            "true replaces everything in the field, false adds at the insertion point. In a spreadsheet always false: "
                + "typing over a cell clicked once replaces it.")
        let submit = described("boolean", "Press Return afterwards.")

        var tools = [
            tool("click", "Click one point. \(where_); give the center of the target.", [
                "target": described("string", "The visible name of what is clicked."),
                "x": integer, "y": integer,
                "button": ["type": "string", "enum": ["left", "right"]],
                "count": described("integer", "1, or 2 for a double click, or 3 to select a line."),
                "modifiers": [
                    "type": "string", "enum": ["none"] + modifiers,
                    "description": "Keys held down: cmd adds to a selection or opens a link in a new tab, shift selects up to here.",
                ],
                "effect": effect, "note": note,
            ]),
            tool("fill_field", "Click a field and enter text in it, in one step. Use this for every field you can see.", [
                "target": described("string", "The visible name of the field."), "x": integer, "y": integer,
                "text": string, "replace": replace, "submit": submit, "effect": shortEffect, "note": shortNote,
            ]),
            tool("type_text", "Enter text where the keyboard already is. Line breaks stay line breaks.", [
                "text": string, "replace": replace, "submit": submit, "effect": shortEffect, "note": shortNote,
            ]),
            tool("press_keys", "Press a key or a shortcut, such as \"return\", \"tab\", \"escape\", \"cmd+a\" or \"cmd+shift+t\".", [
                "keys": string, "effect": shortEffect, "note": shortNote,
            ]),
            tool("scroll", "Scroll at a point. dy is in screenshot pixels: positive scrolls down, negative up. dx: positive scrolls right.", [
                "x": integer, "y": integer, "dx": integer, "dy": integer, "note": shortNote,
            ]),
            tool("drag", "Press at one point, move, and release at another.", [
                "target": described("string", "What is dragged."),
                "from_x": integer, "from_y": integer, "to_x": integer, "to_y": integer, "effect": shortEffect, "note": shortNote,
            ]),
            tool("hover", "Move the pointer onto a point without clicking, for menus and buttons that only appear then.", [
                "target": described("string", "What is pointed at."), "x": integer, "y": integer,
            ]),
            tool("open_app", "Open an app, or bring it to the front, by its name.", ["name": string, "note": shortNote]),
            tool("open_url", "Open a web address in the default browser.", ["url": string, "note": shortNote]),
            tool("zoom", "Look closely at part of the screenshot, when text is too small to read. Until the next screenshot, points refer to this closer picture.", [
                "x": integer, "y": integer, "width": integer, "height": integer,
            ]),
            tool("wait", "Wait for something that is loading, then look again.", ["seconds": described("number", "0.5 to 10")]),
            tool("point_out", "Draw labelled boxes on the user's screen to show them something. Use it when they ask where something is or how to do it themselves.", [
                "marks": ["type": "array", "items": object([
                    "x": integer, "y": integer, "width": integer, "height": integer,
                    "label": described("string", "A few words in the user's language."),
                ])],
            ]),
            tool("search_web", "Look something up on the web: a term, a product, a person, anything recent or anything you are not sure about.", [
                "query": string,
            ]),
        ]
        if displays > 1 {
            tools.append(tool("look_at_display", "Look at another display. There are \(displays), numbered from the left.", [
                "number": integer, "note": shortNote,
            ]))
        }
        if hasMeeting {
            tools.append(tool(
                "read_meeting",
                "Read the notes and the transcript of the meeting the user is in or has just left. Use it when they refer to it.", [:]))
        }
        return tools
    }

    private static func object(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any]) -> ToolDefinition {
        // Sorted, so that the same tools are the same bytes and the provider's prompt cache holds.
        let schema = try? JSONSerialization.data(withJSONObject: object(properties), options: [.sortedKeys])
        return ToolDefinition(name: name, description: description, parameters: schema ?? Data("{}".utf8))
    }
}
