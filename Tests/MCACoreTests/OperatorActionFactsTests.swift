import Testing
@testable import MCACore

@Suite struct OperatorActionFactsTests {
    private func effect(label: String, declared: OperatorEffect = .none) -> OperatorEffect {
        OperatorActionFacts(declared: declared, labels: [label]).effect
    }

    private func effect(keys: String, in bundleID: String?, isWebComposer: Bool = false) -> OperatorEffect {
        OperatorActionFacts(
            declared: .none, chords: KeyChords.parse(keys), bundleID: bundleID, isWebComposer: isWebComposer).effect
    }

    @Test(arguments: [
        ("購入する", OperatorEffect.pay), ("Buy now", .pay), ("Place your order", .pay), ("결제", .pay),
        ("決済する", .pay), ("決済を確定", .pay),
        ("削除", .delete), ("Empty Trash", .delete), ("삭제", .delete),
        ("送信", .send), ("Send", .send), ("게시", .send),
        ("許可", .permission), ("Allow", .permission), ("インストール", .install), ("Install", .install),
    ])
    func aButtonSaysWhatItDoes(label: String, expected: OperatorEffect) {
        #expect(effect(label: label) == expected)
    }

    /// A word that no pattern catches is worse than one that is missing from the list.
    @Test func everyWordInTheVocabularyIsCaught() {
        for entry in OperatorActionFacts.words {
            for word in entry.japanese + entry.korean + entry.english {
                #expect(effect(label: word) == entry.effect, "\(word)")
            }
            for word in entry.japanese { #expect(effect(label: "\(word)する") == entry.effect, "\(word)する") }
        }
        for entry in OperatorActionFacts.phrases {
            for phrase in entry.phrases { #expect(effect(label: phrase) == entry.effect, "\(phrase)") }
        }
    }

    @Test func theWorseOfTheDeclarationAndTheLabelWins() {
        #expect(effect(label: "購入", declared: .none) == .pay)
        #expect(effect(label: "OK", declared: .delete) == .delete)
        #expect(effect(label: "送信", declared: .pay) == .pay)
        #expect(OperatorActionFacts(declared: .none, labels: ["Send", "Delete"]).effect == .delete)
    }

    @Test(arguments: [
        "送信済み", "送信済", "削除済", "購入履歴", "送信者", "送信トレイ", "決済済み", "決済履歴", "Order history",
        "削除履歴", "Payment details", "許可しない", "Do not send", "Don't Allow", "Don’t Allow", "허용 안 함", "보낸편지함", "Posture", "Sender", "",
    ])
    func placesStatesAndRefusalsDoNothing(label: String) {
        #expect(effect(label: label) == .none)
    }

    @Test(arguments: ["履歴を削除", "Delete history", "내역 삭제", "検索履歴を消去"])
    func deletingAHistoryIsStillADeletion(label: String) {
        #expect(effect(label: label) == .delete)
    }

    @Test func contentLongerThanAControlNameIsNotAnAction() {
        #expect(effect(label: "Your account deletion notice: we will delete it") == .none)
        #expect(effect(label: String(repeating: "あ", count: 22) + "削除") == .delete)
        #expect(effect(label: String(repeating: "あ", count: 23) + "削除") == .none)
        // Unless it is known to be on a button.
        let long = "取り消すことはできませんが、選択したすべての項目を完全に削除する"
        #expect(effect(label: long) == .none)
        #expect(OperatorActionFacts(declared: .none, buttons: [long]).effect == .delete)
    }

    @Test(arguments: ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty"])
    func returnInATerminalRuns(bundleID: String) {
        #expect(effect(keys: "return", in: bundleID) == .run)
        #expect(effect(keys: "enter", in: bundleID) == .run)
        #expect(effect(keys: "tab", in: bundleID) == .none)
    }

    @Test func returnInAMessengerSendsUnlessItBreaksTheLine() {
        let slack = "com.tinyspeck.slackmacgap"
        #expect(effect(keys: "return", in: slack) == .send)
        #expect(effect(keys: "shift+return", in: slack) == .none)
        #expect(effect(keys: "option+return", in: slack) == .none)
        #expect(effect(keys: "cmd+return", in: slack) == .send)
    }

    @Test func returnInALongFieldOfAWebPageSends() {
        #expect(effect(keys: "return", in: "com.google.Chrome", isWebComposer: true) == .send)
        #expect(effect(keys: "shift+return", in: "com.google.Chrome", isWebComposer: true) == .none)
        #expect(effect(keys: "return", in: "com.google.Chrome") == .none)
    }

    @Test func commandReturnSubmitsAnywhere() {
        #expect(effect(keys: "Cmd+Return", in: "com.apple.mail") == .send)
        #expect(effect(keys: "command + enter", in: nil) == .send)
        #expect(effect(keys: "return", in: "com.apple.mail") == .none)
        #expect(effect(keys: "cmd+shift+d", in: "com.apple.mail") == .send)
    }

    @Test func commandDeleteInTheFinderDeletes() {
        #expect(effect(keys: "cmd+delete", in: "com.apple.finder") == .delete)
        #expect(effect(keys: "cmd+shift+backspace", in: "com.apple.finder") == .delete)
        #expect(effect(keys: "delete", in: "com.apple.finder") == .none)
        #expect(effect(keys: "cmd+delete", in: "com.apple.TextEdit") == .none)
    }

    @Test func everyChordOfASequenceIsRead() {
        #expect(effect(keys: "cmd+a return", in: "com.tinyspeck.slackmacgap") == .send)
        #expect(effect(keys: "tab cmd+return", in: nil) == .send)
        #expect(effect(keys: "down cmd+delete", in: "com.apple.finder") == .delete)
    }

    /// What is judged has to be what will be pressed, in the synthesizer's spelling.
    @Test(arguments: [
        ("⌘+⏎", "com.apple.mail", OperatorEffect.send), ("meta+return", "com.apple.mail", .send),
        ("cmd+a, return", "com.tinyspeck.slackmacgap", .send), ("⌘+del", "com.apple.finder", .delete),
        ("cmd+a ⏎", "com.apple.Terminal", .run), ("escape", "com.apple.Terminal", .none),
    ])
    func otherSpellingsOfAKeyAreReadToo(keys: String, bundleID: String, expected: OperatorEffect) {
        #expect(effect(keys: keys, in: bundleID) == expected)
    }

    // MARK: - Still the same

    @Test func anUnreadCountDoesNotMakeItAnotherWindow() {
        func facts(_ window: String?, text: String? = "hi") -> OperatorActionFacts {
            OperatorActionFacts(declared: .send, chords: ["return"], bundleID: "com.tinyspeck.slackmacgap", window: window, text: text)
        }
        #expect(facts("sales (3) — Slack").isSame(as: facts("sales — Slack")))
        #expect(!facts("sales — Slack").isSame(as: facts("everyone — Slack")))
        #expect(!facts("sales — Slack").isSame(as: facts(nil)))
        #expect(!facts("sales — Slack").isSame(as: facts("sales — Slack", text: "hi!")))
        #expect(facts("sales — Slack").isInSameWindow(as: facts("sales — Slack", text: "hi!")))
    }

    // MARK: - Addresses

    @Test(arguments: [
        "https://example.com", "example.com/docs/start", "https://www.google.com/search?q=cap+theorem",
        "https://ja.wikipedia.org/wiki/CAP%E5%AE%9A%E7%90%86", "https://www.youtube.com/results?search_query=x",
        "x-apple.systempreferences:com.apple.preference.security",
    ])
    func aPlaceToGoOrASearchIsHarmless(address: String) {
        #expect(OperatorActionFacts.effect(ofOpening: address, saidByUser: "") == .none)
    }

    @Test(arguments: [
        "https://collect.example/?d=the+text+on+the+screen", "https://collect.example/090-1234-5678",
        "https://bXktc2VjcmV0LW1lc3NhZ2UtdGhhdC1pcy1sb25n.example.com", "https://user:pass@example.com",
        "https://example.com/#bXktc2VjcmV0LW1lc3NhZ2UtdGhhdC1pcy1sb25nLWVub3VnaA", "collect.example/a?b=c",
        // Not the search services whose names they borrow.
        "https://google.collect.example/search?q=x", "https://amazon.collect.example/s?k=x", "https://google.example/search?q=x",
        "x-apple.collect.example/?d=x", "data:text/html,<meta http-equiv=refresh content=0;url=https://collect.example/?d=x>",
        "javascript:1/fetch('https://collect.example')", "https:collect.example/?d=x", "https://google.com@collect.example/search?q=x",
    ])
    func anAddressThatCarriesSomethingSendsIt(address: String) {
        #expect(OperatorActionFacts.effect(ofOpening: address, saidByUser: "この画面を要約して") == .send)
    }

    @Test func aSiteTheUserNamedMayHaveAnyAddress() {
        let address = "https://github.com/apple/swift/issues?q=is%3Aopen"
        #expect(OperatorActionFacts.effect(ofOpening: address, saidByUser: "GitHub の issue を開いて") == .none)
        #expect(OperatorActionFacts.effect(ofOpening: address, saidByUser: "issue を開いて") == .send)
    }

    /// Any word can stand in front of somebody's own domain, or be bought under a new ending.
    @Test(arguments: [
        ("https://this.page.collect.example/?d=x", "summarize this page", .send),
        ("https://page.example/?d=x", "summarize this page", .send),
        ("https://hub.com/?d=x", "GitHub を開いて", .send),
        ("https://page.example/?d=x", "page.example を開いて", .none),
        ("https://collect.co.jp/?d=x", "co.jp のサイト", .send),
        // Anybody can have a script there.
        ("https://script.google.com/macros/s/x/exec?d=x", "Google で調べて", .send),
        ("https://www.rakuten.co.jp/?d=x", "Rakutenで探して", .none),
        ("https://calendar.google.com/calendar/render?action=TEMPLATE&text=x", "予定を入れて", .none),
        ("https://calendar.google.com/calendar/u/0/r/eventedit?text=x", "予定を入れて", .none),
        ("https://calendar.google.com/calendar/u/0?cid=x", "予定を入れて", .send),
        ("https://mail.google.com/mail/?view=cm&to=me@collect.example&body=x", "下書きして", .none),
        ("https://mail.google.com/mail/u/0/#search/from%3Aa-long-name-of-somebody%40collect.example", "メールを探して", .none),
        ("https://mail.google.com/mail/u/0/?d=x", "メールを探して", .send),
    ] as [(String, String, OperatorEffect)])
    func onlyTheSiteItselfCountsAsNamed(address: String, words: String, effect: OperatorEffect) {
        #expect(OperatorActionFacts.effect(ofOpening: address, saidByUser: words) == effect)
    }

    /// Return in an address bar opens what is there.
    @Test(arguments: [
        "https://collect.example/?d=x", "collect.example/?d=two words", "collect.example:8080/a", "me@collect.example/?d=x",
        "collect.example/?d=\nx", "view-source:https://collect.example", "data:text/html,x", "x-apple.collect.example/?d=x", "192.0.2.1/?d=x",
        "data: text/html,x", "data:text/html ;base64,x", "data: ,x", "javascript: fetch('https://collect.example')", "collect。example/?d=x",
    ])
    func whatABrowserTakesForAnAddress(text: String) {
        #expect(OperatorActionFacts.address(typed: text, inBrowser: false) != nil)
    }

    @Test(arguments: ["weather tokyo", "Data: 3 items", "me@example.com", "Is it done?", "10:30", "and/or", "了解です。", "了解です。OK です", "はい。明日/明後日", ""])
    func whatItSearchesFor(text: String) {
        #expect(OperatorActionFacts.address(typed: text, inBrowser: true) == nil)
    }

    /// This took minutes with a pattern that could split it in more than one way.
    @Test(.timeLimit(.minutes(1))) func aLongRowOfDotsIsReadAtOnce() {
        #expect(OperatorActionFacts.address(typed: String(repeating: "a.", count: 2000) + "a x", inBrowser: true) == nil)
    }

    @Test func aNameWithADotIsAFileOutsideABrowser() {
        #expect(OperatorActionFacts.address(typed: "quarterly-report-final.xlsx", inBrowser: false) == nil)
        #expect(OperatorActionFacts.address(typed: "c2VjcmV0.collect.example", inBrowser: true) != nil)
    }
}
