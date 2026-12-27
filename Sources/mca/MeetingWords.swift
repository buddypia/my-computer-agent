import Foundation
import MCACore
import MCAReasoning

/// What the meeting assistant says about itself, in the user's language.
@MainActor
enum MeetingWords {
    typealias Problem = OperatorWords.Problem

    static var noKey: Problem {
        var problem = OperatorWords.problem(.noKey, with: nil)
        problem.text = localized(
            "To help in a meeting, this app needs an API key for Gemini or OpenAI.",
            "会議を手伝うには、Gemini か OpenAI の API キーが必要です。",
            "회의를 도우려면 Gemini 또는 OpenAI API 키가 필요합니다.")
        return problem
    }

    static func cannotHear(_ speaker: MeetingSpeaker, _ error: any Error) -> Problem {
        let permissions = (title: localized("Open permissions", "許可の設定を開く", "권한 설정 열기"), place: Problem.Place.settings(.permissions))
        if error is SpeechInput.NotAllowed {
            return Problem(
                text: localized(
                    "This app is not allowed to use the microphone, so your own words are missing.",
                    "マイクの使用が許可されていないため、あなたの声を聞き取れません。",
                    "마이크 사용이 허용되지 않아 내 목소리를 들을 수 없습니다."),
                remedy: permissions)
        }
        let reason = "\(error)"
        return switch speaker {
        case .me:
            Problem(text: localized(
                "Your own words are not being heard: \(reason)", "あなたの声を聞き取れません：\(reason)", "내 목소리를 들을 수 없습니다: \(reason)"))
        case .them:
            Problem(
                text: localized(
                    "The others are not being heard: \(reason)", "相手の声を聞き取れません：\(reason)", "상대의 목소리를 들을 수 없습니다: \(reason)"),
                remedy: permissions)
        }
    }

    /// Without the permission the tap delivers silence rather than an error.
    static var nothingFromTheOthers: Problem {
        Problem(
            text: localized(
                "Nothing has been heard from the others yet. If somebody is speaking, check that the meeting plays on this Mac and "
                    + "that this app may record system audio.",
                "相手の声がまだ聞こえません。誰かが話しているのに出ないときは、会議の音がこの Mac から出ているか、"
                    + "「システムオーディオ録音」が許可されているかを確認してください。",
                "아직 상대의 목소리가 들리지 않습니다. 누군가 말하고 있다면 회의 소리가 이 Mac 에서 나오는지, "
                    + "‘시스템 오디오 녹음’이 허용되어 있는지 확인해 주세요."),
            remedy: (localized("Open permissions", "許可の設定を開く", "권한 설정 열기"), .settings(.permissions)))
    }

    static var nothingSaidYet: Problem {
        Problem(text: localized(
            "Nobody has said anything yet.", "まだ発言を聞き取っていません。", "아직 들은 말이 없습니다."))
    }

    static var haveYouTold: String {
        localized(
            "Have you told the others that you are using a transcript?",
            "文字起こしを使うことを、参加者に伝えましたか？",
            "받아쓰기를 사용한다고 참가자에게 알렸나요?")
    }

    static var copyNotice: String { localized("Copy a notice to send", "通知文をコピー", "안내문 복사") }

    static var nothingWasSaid: String {
        localized("Nothing was heard, so there are no notes.", "発言を聞き取れなかったため、メモはありません。", "들린 말이 없어 메모가 없습니다.")
    }

    // MARK: - Notes

    /// Markdown, for the panel and for wherever the user pastes it.
    static func minutes(_ notes: MeetingNotes, terms: [String], from start: Date, to end: Date) -> String {
        let day = start.formatted(.dateTime.locale(Locale(identifier: Localization.shared.language.rawValue)).year().month().day())
        let times = "\(start.formatted(date: .omitted, time: .shortened))–\(end.formatted(date: .omitted, time: .shortened))"
        let sections: [(String, [String])] = [
            (localized("Decided", "決まったこと", "결정된 것"), notes.decisions),
            (localized("To do", "やること", "할 일"), notes.tasks.map(task)),
            (localized("Still open", "決まっていないこと", "아직 정해지지 않은 것"), notes.openQuestions),
            (localized("Terms", "用語", "용어"), terms),
        ]
        let parts = ["## \(day) \(times)", notes.summary]
            + sections.filter { !$0.1.isEmpty }.map { "### \($0.0)\n" + $0.1.map { "- \($0)" }.joined(separator: "\n") }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func task(_ task: MeetingNotes.Task) -> String {
        let who = task.who.map { "**\($0)**: " } ?? ""
        let due = task.due.map { localized(" (by \($0))", "（期限：\($0)）", " (기한: \($0))") } ?? ""
        return who + task.what + due
    }
}
