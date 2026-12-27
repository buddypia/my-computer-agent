import Foundation

/// What can be told about a sentence without a model. Japanese, English and Korean.
///
/// Speech recognition often leaves the question mark out, so endings and set phrases count.
public enum MeetingQuestion {
    /// Whether it reads like a question or a request.
    public static func asks(_ text: String) -> Bool {
        let sentences = text.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "?", with: "?\n")
            .split { "。.!\n".contains($0) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return sentences.contains { sentence in
            patterns.contains { sentence.range(of: $0, options: .regularExpression) != nil }
        }
    }

    /// Whether it points at something on the screen, so that a picture is worth attaching.
    public static func refersToScreen(_ text: String) -> Bool {
        text.range(of: screenWords, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Nothing but greetings, acknowledgements and hesitation.
    public static func isSmallTalk(_ text: String) -> Bool {
        var rest = Substring(text.precomposedStringWithCompatibilityMapping.lowercased()
            .filter { $0.isLetter || $0.isNumber })
        while !rest.isEmpty {
            guard let filler = fillers.first(where: { rest.hasPrefix($0) }) else { return false }
            rest = rest.dropFirst(filler.count)
        }
        return true
    }

    private static let patterns = [
        #"\?"#,
        // Japanese: question endings, then requests and invitations to comment.
        #"(ですか|ますか|ましたか|でしたか|ませんか|でしょうか|ましょうか|ですかね|ますかね|のか|かな|っけ|よね)[ねな]?$"#,
        #"教えて|聞かせて|お願いでき|お願いします|お願いしたい|いただけ|もらえ|くれ(る|ない|ます)|ください|知りたい|伺いたい"#,
        #"どう(です|でしょう|思|おも|なって|しま|します)|いかが|ご意見|さん(は|、)?どう"#,
        #"(いつ|どこ|誰|だれ|なぜ|なんで|どれ|どの|どう|いくら|いくつ|どのくらい|どれくらい)[^、,]{0,6}$"#,
        // English.
        #"^((so|and|but|ok|okay|well|also|hey)[, ]+)*(what|how|why|when|where|who|which|can you|could you|would you|will you|do you|did you|are you|have you|is there|is it|are we|do we|should we|shall we|can we|any )"#,
        #"\b(please|let me know|tell me|what do you think|your thoughts|thoughts on|walk us through|can you|could you)\b"#,
        // Korean.
        #"(까|까요|나요|가요|은가요|죠|지요|래요|을래|어때|어때요)$|알려|부탁|주세요|주시겠|어떻게 생각"#,
    ]

    /// "これまで" and "ここ数日" are about time.
    private static let screenWords = """
        この(グラフ|図|表|ページ|画面|数字|チャート|部分|箇所|ところ|行|列|項目)|こちらの(図|表|グラフ|数字)|画面|スライド|資料|\
        これ(?!から|まで|以上|以降|以外|ら)|ここ(?!数|最近|まで|から|ろ|[0-9０-９一二三])|こっち|見え(て|ます|ない)|見てもら|見てくだ|\
        見ていただ|ご覧|共有して|映って|表示され|\
        \\b(this|the|that) (slide|chart|graph|table|diagram|figure|page|number|part|row|column|line)\\b|\
        \\b(on|see|share|sharing) (the |my |your )?screen\\b|\\blook(ing)? at (this|the|my|that|what)\\b|\
        \\bsee (this|my|here|what i)\\b|\\bthis one\\b|\\b(right|over|up|down) here\\b|\
        화면|슬라이드|자료|그래프|이 (표|그림|부분|숫자|줄)|이거|이것|여기(?!까지)|보이(시|나|는|세요|죠)|보시|공유
        """

    /// Longest first, so that "そうですね" is taken whole before "そう".
    private static let fillers: [String] = [
        "はい", "ええ", "うん", "うーん", "うーんと", "んー", "ああ", "あー", "あ", "えー", "えーと", "えーっと", "えっと", "えと", "へえ", "ふむ", "ふーん", "まあ",
        "そう", "そうです", "そうですね", "そうですか", "そうですよね", "ですね", "ですよね", "なるほど", "確かに", "たしかに",
        "いいですね", "大丈夫です", "わかりました", "分かりました", "承知しました", "承知いたしました", "了解", "了解です", "了解しました",
        "お疲れ様", "お疲れ様です", "お疲れ様でした", "お疲れさまです", "お疲れさまでした", "おつかれさまです", "おつかれさまでした",
        "よろしくお願いします", "よろしくお願いいたします", "ありがとう", "ありがとうございます", "ありがとうございました",
        "おはようございます", "こんにちは", "こんばんは", "失礼します", "失礼しました", "どうも", "では", "じゃあ", "それでは",
        "以上です", "以上になります", "今日は以上です", "本日は以上です", "本日は以上になります", "これで終わります", "ここまでにしましょう",
        "今日はここまでにしましょう", "本日はここまでにしましょう", "これで終わりにしましょう", "また来週", "また明日",
        "ok", "okay", "オッケー", "right", "yeah", "yes", "yep", "sure", "alright", "cool", "great", "nice", "good",
        "gotit", "isee", "soundsgood", "thanks", "thankyou", "hello", "hi", "hey", "bye", "goodbye", "mhm", "uhhuh", "um", "uh",
        "everyone", "all",
        "thatsall", "thatsallfortoday", "letswrapup", "letsstophere", "haveagoodday", "haveagreatday",
        "seeyou", "seeyoutomorrow", "seeyounextweek",
        "네", "예", "아", "음", "그렇군요", "그렇죠", "맞아요", "알겠습니다", "감사합니다", "안녕하세요", "수고하셨습니다", "수고하셨어요", "고생하셨습니다",
        "이상입니다", "여기까지하겠습니다", "오늘은여기까지하겠습니다", "오늘은이만마치겠습니다",
    ].sorted { $0.count > $1.count }
}
