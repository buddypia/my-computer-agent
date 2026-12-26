import CoreGraphics
import Foundation
import MCACore
import Testing
@testable import MCAReasoning

@Suite struct OperatorActionTests {
    private func decode(_ name: String, _ json: String) throws -> OperatorAction {
        try OperatorAction(ToolCall(id: "c", name: name, arguments: Data(json.utf8)))
    }

    @Test func everyToolDecodes() throws {
        #expect(try decode("click", #"{"target":"OK","x":1,"y":2,"button":"right","count":2,"effect":"send"}"#)
            == .click(target: "OK", at: CGPoint(x: 1, y: 2), button: .right, count: 2, effect: .send))
        #expect(try decode("click", #"{"target":"row","x":1,"y":2,"modifiers":"cmd+shift","effect":"none"}"#)
            == .click(target: "row", at: CGPoint(x: 1, y: 2), button: .left, count: 1, effect: .none, holding: "cmd+shift"))
        #expect(try decode("hover", #"{"target":"File","x":1,"y":2}"#) == .hover(target: "File", at: CGPoint(x: 1, y: 2)))
        #expect(try decode("drag", #"{"target":"f","from_x":1,"from_y":2,"to_x":3,"to_y":4,"effect":"delete"}"#)
            == .drag(target: "f", from: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4), effect: .delete))
        #expect(try decode("type_text", #"{"text":"hi","replace":true,"submit":false,"effect":"none"}"#)
            == .type(text: "hi", replacing: true, submitting: false, effect: .none))
        #expect(try decode("press_keys", #"{"keys":"cmd+a","effect":"none"}"#) == .press(keys: "cmd+a", effect: .none))
        #expect(try decode("scroll", #"{"x":5,"y":6,"dx":0,"dy":-300}"#)
            == .scroll(at: CGPoint(x: 5, y: 6), dx: 0, dy: -300))
        #expect(try decode("open_app", #"{"name":"Safari"}"#) == .openApp("Safari"))
        #expect(try decode("open_url", #"{"url":"example.com"}"#) == .openURL("example.com"))
        #expect(try decode("zoom", #"{"x":1,"y":2,"width":30,"height":40}"#)
            == .zoom(CGRect(x: 1, y: 2, width: 30, height: 40)))
        #expect(try decode("look_at_display", #"{"number":2}"#) == .look(display: 2))
        #expect(try decode("wait", #"{"seconds":1.5}"#) == .wait(seconds: 1.5))
        #expect(try decode("point_out", #"{"marks":[{"x":1,"y":2,"width":3,"height":4,"label":"here"}]}"#)
            == .pointOut([.init(rect: CGRect(x: 1, y: 2, width: 3, height: 4), label: "here")]))
        #expect(try decode("search_web", #"{"query":"q"}"#) == .search("q"))
        #expect(try decode("read_meeting", "{}") == .readMeeting)
    }

    /// Asking first and noticing a missed field both need to know what the click led to.
    @Test func fillingInAFieldIsAClickAndAText() throws {
        func steps(_ name: String, _ json: String) throws -> [OperatorAction] {
            try OperatorAction.steps(of: ToolCall(id: "c", name: name, arguments: Data(json.utf8)))
        }
        #expect(try steps("fill_field", #"{"target":"To","x":1,"y":2,"text":"hi","replace":true,"submit":true,"effect":"send"}"#) == [
            .click(target: "To", at: CGPoint(x: 1, y: 2), button: .left, count: 1, effect: .none),
            .type(text: "hi", replacing: true, submitting: true, effect: .send),
        ])
        #expect(try steps("open_app", #"{"name":"Safari"}"#) == [.openApp("Safari")])
        for incomplete in [#"{"x":1,"y":2}"#, #"{"x":1,"text":"hi"}"#] {
            #expect(throws: OperatorAction.Malformed.self) { try steps("fill_field", incomplete) }
        }
    }

    @Test(arguments: [
        ("click", #"{"x":10,"y":10,"target":"OK"}"#, #"{"x":14,"y":3,"target":"the OK button"}"#, true),
        ("click", #"{"x":10,"y":10}"#, #"{"x":10,"y":40}"#, false),
        ("click", #"{"x":10,"y":10}"#, #"{"x":10,"y":10,"button":"right"}"#, false),
        ("scroll", #"{"x":10,"y":10,"dy":300}"#, #"{"x":10,"y":10,"dy":500}"#, true),
        ("scroll", #"{"x":10,"y":10,"dy":300}"#, #"{"x":10,"y":10,"dy":-300}"#, false),
        ("type_text", #"{"text":"a"}"#, #"{"text":"a","replace":true}"#, true),
        ("press_keys", #"{"keys":"tab"}"#, #"{"keys":"escape"}"#, false),
    ])
    func theSameInputOnceMoreIsKnown(name: String, first: String, second: String, expected: Bool) throws {
        #expect(try decode(name, first).isAlike(try decode(name, second)) == expected)
    }

    @Test func numbersWrittenAsStringsAreAccepted() throws {
        #expect(try decode("click", #"{"x":"10","y":"20.5"}"#)
            == .click(target: "", at: CGPoint(x: 10, y: 20.5), button: .left, count: 1, effect: .none))
    }

    @Test(arguments: [
        ("click", "not json"), ("click", "[1,2]"), ("click", #"{"x":1}"#), ("click", #"{"x":"left","y":1}"#),
        ("click", #"{"x":"nan","y":1}"#), ("type_text", #"{"text":""}"#), ("type_text", "{}"),
        ("press_keys", #"{"keys":7}"#), ("open_app", "{}"), ("open_url", "{}"), ("zoom", #"{"x":1,"y":1}"#),
        ("drag", #"{"from_x":1,"from_y":1}"#), ("scroll", "{}"), ("look_at_display", "{}"), ("wait", "{}"),
        ("point_out", #"{"marks":[]}"#), ("point_out", #"{"marks":[1]}"#), ("point_out", #"{"marks":[{"x":1}]}"#),
        ("hover", #"{"x":1}"#), ("search_web", "{}"), ("format_disk", "{}"),
    ])
    func malformedCallsAreReportedRatherThanGuessed(name: String, json: String) {
        #expect(throws: OperatorAction.Malformed.self) { try decode(name, json) }
    }

    @Test(arguments: ["none", "", "fn", "shift+cmd"])
    func onlyTheModifiersOfferedAreHeld(modifiers: String) throws {
        #expect(try decode("click", "{\"x\":1,\"y\":1,\"modifiers\":\"\(modifiers)\"}")
            == .click(target: "", at: CGPoint(x: 1, y: 1), button: .left, count: 1, effect: .none))
    }

    /// Converting an enormous Double to Int traps; a model's typo must not end the app.
    @Test func enormousNumbersDoNotCrash() throws {
        #expect(try decode("click", #"{"x":1,"y":1,"count":1e30}"#)
            == .click(target: "", at: CGPoint(x: 1, y: 1), button: .left, count: 3, effect: .none))
        #expect(try decode("click", #"{"x":1,"y":1,"count":-1e30}"#)
            == .click(target: "", at: CGPoint(x: 1, y: 1), button: .left, count: 1, effect: .none))
        guard case .look(let display) = try decode("look_at_display", #"{"number":1e30}"#) else {
            Issue.record("not a look")
            return
        }
        #expect(display > 16)
    }

    @Test func valuesAreKeptInRange() throws {
        #expect(try decode("wait", #"{"seconds":600}"#) == .wait(seconds: 10))
        #expect(try decode("wait", #"{"seconds":-1}"#) == .wait(seconds: 0.2))
        #expect(try decode("zoom", #"{"x":1,"y":1,"width":0,"height":-5}"#)
            == .zoom(CGRect(x: 1, y: 1, width: 1, height: 1)))
        let mark = #"{"x":1,"y":1,"width":2,"height":2}"#
        let many = Array(repeating: mark, count: 12).joined(separator: ",")
        guard case .pointOut(let marks) = try decode("point_out", "{\"marks\":[\(many)]}") else {
            Issue.record("not marks")
            return
        }
        #expect(marks.count == 8)
    }

    @Test func anInventedEffectIsTreatedAsCareful() throws {
        #expect(try decode("press_keys", #"{"keys":"a","effect":"harmless"}"#) == .press(keys: "a", effect: .send))
    }

    @Test func onlyWhatChangesTheDesktopIsAnInput() throws {
        #expect(try decode("open_url", #"{"url":"a.com"}"#).isInput)
        #expect(try decode("scroll", #"{"x":1,"y":1}"#).isInput)
        #expect(try decode("hover", #"{"x":1,"y":1}"#).isInput)
        #expect(!(try decode("read_meeting", "{}").isInput))
        #expect(!(try decode("wait", #"{"seconds":1}"#).isInput))
        #expect(!(try decode("search_web", #"{"query":"q"}"#).isInput))
    }

    /// Strict mode refuses a schema unless every object lists all its properties as
    /// required and allows no others.
    @Test(arguments: [OperatorCoordinateSpace.pixels, .normalized1000], [1, 2])
    func schemasAreValidForStrictMode(space: OperatorCoordinateSpace, displays: Int) throws {
        // As a meeting comes with the second display here, both are seen with and without.
        let tools = OperatorAction.tools(
            coordinates: space, picture: CGSize(width: 1280, height: 800), displays: displays, hasMeeting: displays > 1)
        var expected: Set = [
            "click", "fill_field", "type_text", "press_keys", "scroll", "drag", "hover", "open_app", "open_url", "zoom", "wait", "point_out",
            "search_web",
        ]
        if displays > 1 { expected.formUnion(["look_at_display", "read_meeting"]) }
        #expect(Set(tools.map(\.name)) == expected)
        #expect(tools.count == expected.count)

        var objects = 0
        func check(_ schema: [String: Any], _ path: String) {
            if schema["type"] as? String == "object" {
                objects += 1
                let properties = schema["properties"] as? [String: Any] ?? [:]
                #expect(Set(schema["required"] as? [String] ?? []) == Set(properties.keys), "\(path)")
                #expect(schema["additionalProperties"] as? Bool == false, "\(path)")
                for (key, value) in properties { check(value as? [String: Any] ?? [:], "\(path).\(key)") }
            }
            if let items = schema["items"] as? [String: Any] { check(items, "\(path)[]") }
        }
        for tool in tools {
            check(try #require(try JSONSerialization.jsonObject(with: tool.parameters) as? [String: Any]), tool.name)
        }
        // One per tool, and the mark inside point_out.
        #expect(objects == tools.count + 1)
        let click = try #require(tools.first { $0.name == "click" }).description
        #expect(click.contains(space == .pixels ? "1280x800" : "0 to 1000"))
        // The same tools are the same bytes, so that the prompt cache holds.
        #expect(tools == OperatorAction.tools(
            coordinates: space, picture: CGSize(width: 1280, height: 800), displays: displays, hasMeeting: displays > 1))
    }
}
