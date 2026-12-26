import Testing
@testable import MCACore

@Suite struct KeyChordsTests {
    @Test(arguments: [
        ("cmd+a", ["cmd+a"]), ("Cmd + Shift + T", ["cmd+shift+t"]), ("⌘+⏎", ["cmd+return"]),
        ("meta+ArrowDown", ["cmd+down"]), ("cmd+a delete", ["cmd+a", "delete"]), ("tab, tab, return", ["tab", "tab", "return"]),
        ("tab,return", ["tab", "return"]), ("pgdn", ["pagedown"]), ("cmd+del", ["cmd+delete"]), ("  ", []),
        // The Preferences shortcut: the comma is the key, not a separator.
        ("cmd+,", ["cmd+,"]), ("cmd + ,", ["cmd+,"]), ("cmd+, return", ["cmd+,", "return"]), (",", [","]),
        // Larger text: the plus is the key.
        ("cmd++", ["cmd+="]), ("cmd + +", ["cmd+="]),
    ])
    func parse(keys: String, expected: [String]) {
        #expect(KeyChords.parse(keys) == expected)
    }

    @Test func aRunawaySequenceIsCut() {
        #expect(KeyChords.parse(String(repeating: "a ", count: 100)).count == 20)
    }
}
