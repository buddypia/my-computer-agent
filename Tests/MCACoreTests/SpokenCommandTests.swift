import Testing
@testable import MCACore

@Suite struct SpokenCommandTests {
    @Test(arguments: ["ストップ！", "止めて。", " やめて ", "Stop.", "stop it", "Hold on", "멈춰!", "그만해"])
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

    @Test(arguments: ["はい", "お願いします。", "Yes!", "go ahead", "네", "진행해"])
    func yesAnswersOnlyAQuestion(utterance: String) {
        #expect(SpokenCommand.parse(utterance, awaitingApproval: true) == .approve)
        #expect(SpokenCommand.parse(utterance) != .approve)
    }

    @Test(arguments: ["いいえ", "だめ", "No.", "Don't!", "Don’t", "아니요", "やめて", "stop"])
    func noAndStopDeclineAQuestion(utterance: String) {
        #expect(SpokenCommand.parse(utterance, awaitingApproval: true) == .decline)
    }

    /// "Fine" and "no, thanks" are the same words in Japanese.
    @Test(arguments: ["いいです", "結構です。"])
    func anAnswerThatMayBeEitherIsANo(utterance: String) {
        #expect(SpokenCommand.parse(utterance, awaitingApproval: true) == .decline)
    }

    @Test func noIsAnOrdinaryWordWhenNothingWasAsked() {
        #expect(SpokenCommand.parse("いいえ") == .request("いいえ"))
    }

    @Test func aLongerAnswerIsNotAYes() {
        #expect(SpokenCommand.parse("はい、でも宛先を変えて", awaitingApproval: true) == .request("はい、でも宛先を変えて"))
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
