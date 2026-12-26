import Foundation

/// The presses a model asked for, one by one, in the spelling the synthesizer knows.
///
/// "cmd+a delete" is two presses. Judging what they do and sending them both start here:
/// a chord the check reads one way and the keyboard another is a way around the check.
public enum KeyChords {
    public static func parse(_ keys: String) -> [String] {
        let joined = keys.lowercased().replacingOccurrences(of: #"\s*\+\s*"#, with: "+", options: .regularExpression)
        // A comma separates presses, except where it is the key itself, as in "cmd+,".
        let presses = joined.split(whereSeparator: \.isWhitespace).flatMap { word in
            word == "," || word.hasSuffix("+,") ? [word] : word.split(separator: ",")
        }
        return presses.prefix(20).map { press in
            // The plus is on the key that types "=" by itself.
            let chord = press.hasSuffix("++") ? "\(press.dropLast())=" : String(press)
            return chord.split(separator: "+").map { aliases[String($0)] ?? String($0) }.joined(separator: "+")
        }.filter { !$0.isEmpty }
    }

    private static let aliases = [
        "⌘": "cmd", "⇧": "shift", "⌥": "option", "⌃": "ctrl", "⏎": "return", "↩": "return", "meta": "cmd",
        "command": "cmd", "super": "cmd", "alt": "option", "opt": "option", "control": "ctrl", "enter": "return",
        "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
        "page_up": "pageup", "pgup": "pageup", "page_down": "pagedown", "pgdn": "pagedown",
        "del": "delete", "backspace": "delete", "spacebar": "space", "esc": "escape", "forward_delete": "forwarddelete",
    ]
}
