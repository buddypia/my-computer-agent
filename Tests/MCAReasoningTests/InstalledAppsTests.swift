import Testing
@testable import MCAReasoning

@Suite struct InstalledAppsTests {
    private let apps: [([String], Int)] = [
        (["Chrome Remote Desktop"], 1), (["Google Chrome"], 2), (["Notes", "メモ"], 3), (["Visual Studio Code"], 4),
        (["Code"], 5),
    ]

    @Test(arguments: [
        ("Chrome", 2), ("google chrome", 2), ("GoogleChrome.app", 2), ("メモ", 3), ("notes", 3),
        ("code", 5), ("studio code", 4), ("remote desktop", 1),
    ])
    func theNameAPersonWouldSay(name: String, expected: Int) {
        #expect(InstalledApps.best(match: name, in: apps) == expected)
    }

    @Test(arguments: ["", "  ", ".app", "Photoshop"])
    func nothingMatches(name: String) {
        #expect(InstalledApps.best(match: name, in: apps) == nil)
    }
}
