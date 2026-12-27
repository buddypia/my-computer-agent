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
        for text in ["はい。", "うーんと", "あー、えーっと", "なるほど、そうですね", "お疲れ様です", "OK", "right.", "Thank you, everyone", "네, 감사합니다",
                     "今日は以上です。ありがとうございました。", "それでは、本日はここまでにしましょう。", "That's all for today. Thanks, everyone.",
                     "오늘은 여기까지 하겠습니다. 수고하셨습니다."] {
            #expect(MeetingQuestion.isSmallTalk(text), "\(text)")
        }
        for text in ["大丈夫ですか", "はい、金曜に出します", "High availability", "そうですね、予算が課題です", "以上ですが、質問はありますか", "Tomorrow?", "OK, next week?", "今日は?", "오늘은 언제까지 가능하세요"] {
            #expect(!MeetingQuestion.isSmallTalk(text), "\(text)")
        }
    }

    @Test("Words that point at the screen", arguments: [
        "このグラフなんですけど", "次のスライドです", "画面見えてますか", "これどう思いますか", "ここの数字って", "ここなんですが", "この部分が気になります",
        "こちらの表をご覧ください", "見ていただけますか", "Look at this slide", "Can you see this?", "what about this one", "the number over here",
        "I'm sharing my screen", "이 그래프를 보면", "이거 어떻게 생각하세요", "여기 보이시나요", "화면 공유할게요",
    ])
    func screen(_ text: String) {
        #expect(MeetingQuestion.refersToScreen(text))
    }

    @Test("Words about time and people that only look like it", arguments: [
        "来週の予定を決めましょう", "これまでの進捗です", "これからどうしますか", "ここ数日忙しくて", "ここ最近の傾向", "ここまでで質問は",
        "What is your timeline", "Is this week okay", "여기까지 질문 있나요", "일정이 어떻게 되나요",
    ])
    func notScreen(_ text: String) {
        #expect(!MeetingQuestion.refersToScreen(text))
    }
}
