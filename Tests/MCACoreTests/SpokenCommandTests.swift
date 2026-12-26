import Testing
@testable import MCACore

@Suite struct SpokenCommandTests {
    @Test(arguments: [
        "ストップ！", "止めて。", " やめて ", "止めてください", "いや、止めて", "ちょっと待って", "もういいです", "Stop.", "stop it", "No, stop!",
        "Please stop", "Hold on", "멈춰!", "그만해", "잠깐만요",
    ])
    func aWholeStopWordStops(utterance: String) {
        #expect(SpokenCommand.parse(utterance) == .stop)
    }

    @Test(arguments: ["タイマーを止めて", "stop the timer", "타이머 멈춰", "音楽を停止して", "待ってるファイルを開いて"])
    func aStopWordInsideASentenceIsARequest(utterance: String) {
        #expect(SpokenCommand.parse(utterance) == .request(utterance))
    }

    @Test(arguments: ["続けて", "Go on.", "keep going", "계속해"])
    func resume(utterance: String) {
        #expect(SpokenCommand.parse(utterance) == .resume)
    }

    @Test(arguments: [
        "はい", "お願いします。", "はい、送って", "送ってください", "うん、いいよ", "はい、大丈夫です", "送信していいですよ", "送信をお願いします",
        "それで送って", "Yes!", "yes, please", "Send it.", "go ahead", "네", "네, 보내주세요", "진행해",
    ])
    func yesAnswersOnlyAQuestion(utterance: String) {
        #expect(SpokenCommand.parse(utterance, answering: .doing(.send)) == .approve)
        #expect(SpokenCommand.parse(utterance) != .approve)
    }

    @Test(arguments: ["いいえ", "だめ", "いや、送らないで", "まだです", "No.", "Don't!", "Don’t", "No, thanks", "아니요", "やめて"])
    func noDeclinesAQuestion(utterance: String) {
        #expect(SpokenCommand.parse(utterance, answering: .doing(.send)) == .decline)
    }

    @Test(arguments: ["ストップ", "いや、止めて", "stop", "wait"])
    func stopIsMoreThanANo(utterance: String) {
        #expect(SpokenCommand.parse(utterance, answering: .doing(.send)) == .stop)
    }

    /// "Fine" and "no, thanks" are the same words in Japanese.
    @Test(arguments: ["いいです", "結構です。"])
    func anAnswerThatMayBeEitherIsANo(utterance: String) {
        #expect(SpokenCommand.parse(utterance, answering: .doing(.send)) == .decline)
    }

    @Test(arguments: [
        "はい、でも宛先が違う", "はい、でも宛先を変えて", "いいえ、続けて", "大丈夫です", "大丈夫ですか", "送信しますか", "送信はしないで", "削除して",
        "開いて", "Yes, but not to her", "네, 그런데 주소가 틀려요",
    ])
    func anythingLessClearIsNoYes(utterance: String) {
        #expect(SpokenCommand.parse(utterance, answering: .doing(.send)) == .request(utterance))
    }

    @Test func onlyTheVerbThatWasAskedAboutIsAYes() {
        #expect(SpokenCommand.parse("開いて", answering: .opening) == .approve)
        #expect(SpokenCommand.parse("送って", answering: .opening) == .request("送って"))
        #expect(SpokenCommand.parse("削除して", answering: .doing(.delete)) == .approve)
        // Not the marks on the screen.
        #expect(SpokenCommand.parse("消して", answering: .doing(.delete), marksVisible: true) == .approve)
    }

    @Test func noIsAnOrdinaryWordWhenNothingWasAsked() {
        #expect(SpokenCommand.parse("いいえ") == .request("いいえ"))
    }

    @Test(arguments: ["消して", "Clear it", "지워"])
    func aBareClearNeedsMarksOnScreen(utterance: String) {
        #expect(SpokenCommand.parse(utterance, marksVisible: true) == .clearMarks)
        #expect(SpokenCommand.parse(utterance) == .request(utterance))
    }

    @Test(arguments: ["矢印を消して", "Clear the marks.", "화살표 지워줘"])
    func marksNamedAsSuchAreAlwaysCleared(utterance: String) {
        #expect(SpokenCommand.parse(utterance) == .clearMarks)
    }

    @Test func aRequestIsTrimmedAndOtherwiseVerbatim() {
        #expect(SpokenCommand.parse("  Open Safari, please.\n") == .request("Open Safari, please."))
    }
}
