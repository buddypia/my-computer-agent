import Testing
@testable import MCACore

@Suite("Meeting question")
struct MeetingQuestionTests {
    @Test("Questions and requests, with or without a question mark", arguments: [
        "いつ頃になりそうですか", "教えていただけると", "共有お願いできれば", "この件どう思われます", "いかがでしょう",
        "田中さんはどうですか", "予算はいくら", "What is your timeline", "So could you walk us through it",
        "Is that right?", "일정이 어떻게 되나요", "자료 좀 부탁드립니다",
    ])
    func asks(_ text: String) {
        #expect(MeetingQuestion.asks(text))
    }

    @Test("Statements", arguments: [
        "ログイン画面の改修が終わりました", "次は通知まわりに着手します", "We closed twelve tickets", "배포를 마쳤습니다",
    ])
    func statements(_ text: String) {
        #expect(!MeetingQuestion.asks(text))
    }

    @Test("Small talk is nothing but greetings and acknowledgements")
    func smallTalk() {
        for text in ["はい。", "うーんと", "あー、えーっと", "なるほど、そうですね", "お疲れ様です", "OK", "right.", "Thank you, everyone", "네, 감사합니다"] {
            #expect(MeetingQuestion.isSmallTalk(text), "\(text)")
        }
        for text in ["大丈夫ですか", "はい、金曜に出します", "High availability", "そうですね、予算が課題です"] {
            #expect(!MeetingQuestion.isSmallTalk(text), "\(text)")
        }
    }

    @Test("Words that point at the screen")
    func screen() {
        for text in ["このグラフなんですけど", "次のスライドです", "Look at this slide", "画面見えてますか", "이 그래프를 보면"] {
            #expect(MeetingQuestion.refersToScreen(text), "\(text)")
        }
        #expect(!MeetingQuestion.refersToScreen("来週の予定を決めましょう"))
    }
}
