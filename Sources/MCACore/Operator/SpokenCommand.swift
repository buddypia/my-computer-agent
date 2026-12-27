import Foundation

/// What a short utterance does to the operator itself, before any model sees it.
///
/// Only whole utterances count. "Stop" ends the work at once, without a network
/// round trip; "stop the timer" is a request like any other.
public enum SpokenCommand: Sendable, Equatable {
    case stop
    case resume
    case approve
    case decline
    case clearMarks
    case request(String)

    /// What a confirmation on screen is about. Naming it is a yes as well: "send it".
    public enum Question: Sendable, Equatable {
        case doing(OperatorEffect)
        case opening
    }

    /// - Parameters:
    ///   - question: the confirmation on screen, if there is one. "Yes" and "no" only
    ///     answer a question that was asked; at any other time they are ordinary words
    ///     for the model.
    ///   - marksVisible: whether the operator has drawn on the screen. A bare "消して"
    ///     clears the drawing when there is one, and otherwise means the thing the
    ///     user is looking at.
    public static func parse(
        _ utterance: String, answering question: Question? = nil, marksVisible: Bool = false
    ) -> SpokenCommand {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = normalize(text)
        if let question {
            if noThanks.contains(words) || says(words, declines) { return .decline }
            if says(words, approvals.union(verbs(of: question))) { return .approve }
        }
        // "いや、止めて"
        if says(words, stops, around: courtesies.union(declines)) { return .stop }
        if resumes.contains(words) { return .resume }
        if clearsByName.contains(words) || (marksVisible && clears.contains(words)) { return .clearMarks }
        return .request(text)
    }

    /// Lowercased, without punctuation or spaces: "ストップ！" and "ストップ" are one
    /// command, and speech recognition adds full stops of its own.
    public static func normalize(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "ー"
        })
    }

    /// Whether an utterance is made of these words and nothing but courtesy: "はい、送って" is a
    /// yes, and "はい、でも宛先が違う" is not.
    private static func says(_ words: String, _ meant: Set<String>, around fillers: Set<String> = courtesies) -> Bool {
        var rest = Substring(words)
        var isMeant = false
        while !rest.isEmpty {
            // The longest first: "いいですよ" is a yes, while "いいです" and "よ" are only polite.
            guard let word = meant.union(fillers).filter({ rest.hasPrefix($0) }).max(by: { $0.count < $1.count }) else {
                return false
            }
            if meant.contains(word) { isMeant = true }
            rest = rest.dropFirst(word.count)
        }
        return isMeant
    }

    /// "Delete it" is no answer to "Send this?".
    private static func verbs(of question: Question) -> Set<String> {
        switch question {
        case .opening: ["開いて", "ひらいて", "open", "openit", "열어", "열어줘", "열어주세요"]
        case .doing(.send):
            ["送って", "送っちゃって", "送る", "送信", "送信して", "投稿", "投稿して", "公開して", "共有して", "提出して",
             "send", "sendit", "postit", "보내", "보내줘", "보내주세요", "보내도돼", "보내도돼요", "전송", "전송해"]
        case .doing(.delete):
            ["削除", "削除して", "消して", "捨てて", "delete", "deleteit", "삭제", "삭제해", "삭제해줘", "지워", "지워줘"]
        case .doing(.permission): ["許可", "許可して", "承認", "承認して", "allow", "allowit", "허용", "허용해", "허용해줘"]
        case .doing(.install): ["インストール", "インストールして", "入れて", "install", "installit", "설치", "설치해", "설치해줘"]
        case .doing(.run): ["実行", "run", "runit", "실행", "실행해", "실행해줘"]
        case .doing(.pay):
            ["買って", "購入", "購入して", "支払って", "払って", "注文して", "buyit", "payit", "결제", "결제해", "결제해줘", "구매해줘"]
        case .doing(.none): []
        }
    }

    private static let stops: Set<String> = [
        "止めて", "とめて", "止まって", "とまって", "ストップ", "ストップして", "やめて", "やめ", "中止", "中止して",
        "停止", "停止して", "キャンセル", "キャンセルして", "待って", "まって", "もういい", "もういいよ", "もういいです",
        "stop", "stopit", "cancel", "wait", "holdon", "pause",
        "멈춰", "멈춰줘", "그만", "그만해", "중지", "정지", "취소", "잠깐", "잠깐만", "기다려",
    ]
    private static let resumes: Set<String> = [
        "続けて", "つづけて", "続けてください", "続き", "続きをお願い", "続きをやって", "再開", "再開して", "進めて",
        "continue", "goon", "keepgoing", "resume", "carryon",
        "계속", "계속해", "계속해줘", "이어서", "이어서해줘", "재개",
    ]
    /// "いい" by itself is not one of them: "いいえ" begins with it.
    private static let approvals: Set<String> = [
        "はい", "はーい", "うん", "ええ", "いいよ", "いいですよ", "それでいい", "それで", "これでいい",
        "オーケー", "オッケー", "おけ", "ok", "okay", "お願い", "お願いします", "お願いいたします", "おねがい", "おねがいします",
        "進めて", "続けて", "やって", "実行して", "どうぞ", "もちろん",
        "yes", "yeah", "yep", "sure", "goahead", "doit", "confirm", "approve", "thatsfine", "thatsright", "soundsgood",
        "네", "예", "응", "그래", "그래요", "좋아", "좋아요", "좋습니다", "해줘", "해주세요", "진행해", "진행해줘", "진행해주세요",
        "승인", "부탁해", "부탁해요", "부탁드려요", "부탁드립니다",
    ]
    private static let declines: Set<String> = [
        "いいえ", "いや", "いえ", "ううん", "だめ", "ダメ", "違う", "ちがう", "違います", "いらない", "しないで", "送らないで", "消さないで",
        "やめて", "やめる", "やめとく", "やめておく", "キャンセル", "まだ",
        "no", "nope", "dont", "donot", "never", "notnow", "nothanks", "nothankyou", "cancel",
        "아니", "아니요", "아니오", "안돼", "안돼요", "하지마", "보내지마", "취소",
    ]
    /// In answer to an offer it means "no, thanks" as often as "fine".
    private static let noThanks: Set<String> = ["いいです", "結構です", "けっこうです"]
    /// Said around an answer, and no answer alone.
    private static let courtesies: Set<String> = [
        "です", "いい", "いいです", "結構です", "けっこうです", "大丈夫", "大丈夫です", "する", "します", "を", "ね", "よ", "ください", "下さい",
        "くれ", "くれる", "くれますか", "もらえる", "もらえますか", "おいて", "そのまま", "このまま", "それを", "これを", "これで",
        "じゃあ", "では", "ちょっと", "あ", "あー", "えっと", "えーと", "まあ",
        "please", "now", "um", "uh", "and", "then", "요", "좀", "음", "그렇게",
    ]
    private static let clears: Set<String> = ["消して", "消していいよ", "clear", "clearit", "지워", "지워줘"]
    private static let clearsByName: Set<String> = [
        "印を消して", "矢印を消して", "線を消して", "マークを消して", "枠を消して",
        "clearmarks", "clearthemarks", "removethearrow", "removethearrows", "hidethearrows",
        "표시지워", "표시지워줘", "화살표지워줘",
    ]
}
