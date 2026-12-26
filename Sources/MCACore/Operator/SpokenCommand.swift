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

    /// - Parameters:
    ///   - awaitingApproval: whether a confirmation is on screen. "Yes" and "no" only
    ///     answer a question that was asked; at any other time they are ordinary words
    ///     for the model.
    ///   - marksVisible: whether the operator has drawn on the screen. A bare "消して"
    ///     clears the drawing when there is one, and otherwise means the thing the
    ///     user is looking at.
    public static func parse(
        _ utterance: String, awaitingApproval: Bool = false, marksVisible: Bool = false
    ) -> SpokenCommand {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = normalize(text)
        if awaitingApproval {
            if approvals.contains(words) { return .approve }
            if declines.contains(words) || stops.contains(words) { return .decline }
        }
        if stops.contains(words) { return .stop }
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

    private static let stops: Set<String> = [
        "止めて", "とめて", "止まって", "とまって", "ストップ", "ストップして", "やめて", "やめ", "中止", "中止して",
        "停止", "停止して", "キャンセル", "キャンセルして", "待って", "ちょっと待って", "まって",
        "stop", "stopit", "cancel", "wait", "holdon", "pause",
        "멈춰", "멈춰줘", "그만", "그만해", "중지", "정지", "취소", "잠깐", "잠깐만", "기다려",
    ]
    private static let resumes: Set<String> = [
        "続けて", "つづけて", "続けてください", "続き", "続きをお願い", "続きをやって", "再開", "再開して", "進めて",
        "continue", "goon", "keepgoing", "resume", "carryon",
        "계속", "계속해", "계속해줘", "이어서", "이어서해줘", "재개",
    ]
    private static let approvals: Set<String> = [
        "はい", "はいお願いします", "うん", "ええ", "いいよ", "いいですよ", "オーケー", "おけ", "ok", "okay",
        "お願い", "お願いします", "進めて", "続けて", "実行して", "やって", "送って", "送信して", "削除して", "それで",
        "yes", "yeah", "yep", "sure", "goahead", "doit", "sendit", "confirm", "approve",
        "네", "예", "응", "그래", "좋아", "좋아요", "해줘", "진행해", "진행해줘", "보내", "보내줘", "승인",
    ]
    private static let declines: Set<String> = [
        // In answer to an offer it means "no thanks" as often as "fine".
        "いいです", "結構です", "けっこうです",
        "いいえ", "いや", "だめ", "ダメ", "だめです", "違う", "ちがう", "違います", "いらない", "しないで", "送らないで", "消さないで",
        "no", "nope", "dont", "donot", "never", "notnow",
        "아니", "아니요", "아니오", "안돼", "안돼요", "하지마", "보내지마",
    ]
    private static let clears: Set<String> = ["消して", "消していいよ", "clear", "clearit", "지워", "지워줘"]
    private static let clearsByName: Set<String> = [
        "印を消して", "矢印を消して", "線を消して", "マークを消して", "枠を消して",
        "clearmarks", "clearthemarks", "removethearrow", "removethearrows", "hidethearrows",
        "표시지워", "표시지워줘", "화살표지워줘",
    ]
}
