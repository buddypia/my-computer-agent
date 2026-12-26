import CoreGraphics
import Foundation
import MCACore
import MCAPerception
import MCAPresentation
import MCAReasoning

/// What the operator says about itself, in the user's language.
@MainActor
enum OperatorWords {
    /// Something the user has to put right, and where.
    struct Problem {
        enum Place: Equatable {
            case settings(SettingsTab)
            case page(URL)
        }

        var text: String
        var remedy: (title: String, place: Place)?
    }

    // MARK: - What it is doing

    static func doing(_ action: OperatorAction) -> String {
        switch action {
        case .click(let target, _, .right, _, _):
            on(target, named: { localized("Right-clicking \($0)", "\($0)を右クリック", "\($0) 오른쪽 클릭") },
               otherwise: localized("Right-clicking", "右クリック", "오른쪽 클릭"))
        case .click(let target, _, _, _, _):
            on(target, named: { localized("Clicking \($0)", "\($0)をクリック", "\($0) 클릭") },
               otherwise: localized("Clicking", "クリック", "클릭"))
        case .drag(let target, _, _, _):
            on(target, named: { localized("Dragging \($0)", "\($0)をドラッグ", "\($0) 드래그") },
               otherwise: localized("Dragging", "ドラッグ", "드래그"))
        // What is typed can be private, and it is about to be on the screen anyway.
        case .type: localized("Typing", "入力しています", "입력하는 중")
        case .press(let keys, _): localized("Pressing \(symbols(keys))", "\(symbols(keys)) を押しています", "\(symbols(keys)) 누르는 중")
        case .scroll: localized("Scrolling", "スクロールしています", "스크롤하는 중")
        case .openApp(let name): localized("Opening \(quoted(name))", "\(quoted(name))を開いています", "\(quoted(name)) 여는 중")
        case .openURL(let address):
            localized("Opening \(host(address))", "\(host(address)) を開いています", "\(host(address)) 여는 중")
        case .search(let query):
            localized("Looking up \(quoted(query))", "\(quoted(query))を調べています", "\(quoted(query)) 찾아보는 중")
        case .zoom, .look, .wait, .pointOut: localized("Looking at the screen", "画面を見ています", "화면을 보는 중")
        }
    }

    private static func on(_ target: String, named: (String) -> String, otherwise: String) -> String {
        target.isEmpty ? otherwise : named(quoted(target))
    }

    private static func quoted(_ text: String) -> String {
        let short = text.count > 28 ? text.prefix(27) + "…" : text[...]
        return localized("“\(short)”", "「\(short)」", "‘\(short)’")
    }

    private static func host(_ address: String) -> String {
        URLComponents(string: address.contains("://") ? address : "https://\(address)")?.host ?? address
    }

    static func symbols(_ keys: String) -> String {
        let signs = [
            "cmd": "⌘", "shift": "⇧", "option": "⌥", "ctrl": "⌃", "left": "←", "right": "→", "up": "↑", "down": "↓",
            "escape": "esc",
        ]
        return KeyChords.parse(keys).map { chord in
            chord.split(separator: "+").map(String.init)
                .map { signs[$0] ?? ($0.count == 1 ? $0.uppercased() : $0) }.joined()
        }.joined(separator: " ")
    }

    // MARK: - Asking first

    static func question(_ request: OperatorConfirmationRequest) -> OperatorPillModel.Question {
        let (asks, goes, yes) = decision(request)
        let isCountdown = if case .countdown = request.kind { true } else { false }
        return OperatorPillModel.Question(
            title: isCountdown ? goes : asks, detail: detail(request.action),
            yes: isCountdown ? localized("Do it now", "今すぐ実行", "지금 하기") : yes,
            no: localized("Don’t", "やめる", "하지 않기"),
            canBeSpoken: request.kind != .ask(spoken: false))
    }

    private static func decision(_ request: OperatorConfirmationRequest) -> (asks: String, goes: String, yes: String) {
        if case .openURL = request.action {
            return (localized("Open this address?", "このアドレスを開きますか？", "이 주소를 열까요?"),
                    localized("About to open an address", "まもなくこのアドレスを開きます", "곧 이 주소를 엽니다"),
                    localized("Open", "開く", "열기"))
        }
        return switch request.effect {
        case .none, .send:
            (localized("Send this?", "送信しますか？", "보낼까요?"),
             localized("About to send", "まもなく送信します", "곧 보냅니다"), localized("Send", "送信する", "보내기"))
        case .delete:
            (localized("Delete this?", "削除しますか？", "삭제할까요?"),
             localized("About to delete", "まもなく削除します", "곧 삭제합니다"), localized("Delete", "削除する", "삭제하기"))
        case .pay:
            (localized("Go ahead and pay?", "支払いに進みますか？", "결제를 진행할까요?"),
             localized("About to pay", "まもなく支払います", "곧 결제합니다"), localized("Pay", "支払う", "결제하기"))
        case .permission:
            (localized("Allow this?", "許可しますか？", "허용할까요?"),
             localized("About to allow this", "まもなく許可します", "곧 허용합니다"), localized("Allow", "許可する", "허용하기"))
        case .install:
            (localized("Install this?", "インストールしますか？", "설치할까요?"),
             localized("About to install", "まもなくインストールします", "곧 설치합니다"), localized("Install", "インストールする", "설치하기"))
        case .run:
            (localized("Run this command?", "コマンドを実行しますか？", "명령을 실행할까요?"),
             localized("About to run a command", "まもなくコマンドを実行します", "곧 명령을 실행합니다"), localized("Run", "実行する", "실행하기"))
        }
    }

    /// Exactly what is about to happen, not the model's summary of it.
    private static func detail(_ action: OperatorAction) -> String {
        switch action {
        case .openURL(let address): address
        case .type(let text, _, true, _): localized("Types this and presses return:\n\(text)", "次を入力して return を押します：\n\(text)", "다음을 입력하고 return 을 누릅니다:\n\(text)")
        case .type(let text, _, false, _): localized("Types this:\n\(text)", "次を入力します：\n\(text)", "다음을 입력합니다:\n\(text)")
        default: doing(action)
        }
    }

    // MARK: - What went wrong

    static func problem(_ failure: OperatorFailure, with engine: OperatorEngine?) -> Problem {
        let provider = engine?.provider ?? "OpenAI"
        let keys = Problem.Place.settings(.models)
        let permissions = (title: localized("Open permissions", "許可の設定を開く", "권한 설정 열기"), place: Problem.Place.settings(.permissions))
        switch failure {
        case .noKey:
            return Problem(
                text: localized(
                    "To see and operate the screen, this app needs your OpenAI API key.",
                    "画面を見て操作するには、OpenAI の API キーが必要です。",
                    "화면을 보고 조작하려면 OpenAI API 키가 필요합니다."),
                remedy: (localized("Add the key", "キーを登録する", "키 등록하기"), keys))
        case .badKey:
            return Problem(
                text: localized(
                    "\(provider) did not accept the API key. Please add a valid one.",
                    "\(provider) の API キーが受け付けられませんでした。有効なキーを登録してください。",
                    "\(provider) API 키가 거부되었습니다. 유효한 키를 등록해 주세요."),
                remedy: (localized("Change the key", "キーを変更する", "키 변경하기"), keys))
        case .outOfCredit:
            return Problem(
                text: localized(
                    "Your \(provider) account has run out of credit.",
                    "\(provider) の利用残高がなくなりました。",
                    "\(provider) 계정의 잔액이 부족합니다."),
                remedy: engine?.billing.map { (localized("Add credit", "残高を追加する", "잔액 충전하기"), .page($0)) }
                    ?? (localized("Open settings", "設定を開く", "설정 열기"), keys))
        case .offline:
            return Problem(text: localized(
                "Could not reach \(provider). Check the network and try again.",
                "\(provider) に接続できませんでした。ネットワークを確認して、もう一度試してください。",
                "\(provider) 에 연결하지 못했습니다. 네트워크를 확인하고 다시 시도해 주세요."))
        case .screenUnavailable where CGPreflightScreenCaptureAccess():
            return Problem(text: localized(
                "Could not take a picture of the screen. Please try again.",
                "画面を取得できませんでした。もう一度試してください。",
                "화면을 가져오지 못했습니다. 다시 시도해 주세요."))
        case .screenUnavailable:
            return Problem(
                text: localized(
                    "This app is not allowed to see the screen yet. Turn on Screen Recording, then reopen the app.",
                    "まだ画面を見ることが許可されていません。「画面収録」を許可してから、アプリを開き直してください。",
                    "아직 화면을 볼 수 있는 권한이 없습니다. ‘화면 기록’을 허용한 뒤 앱을 다시 열어 주세요."),
                remedy: permissions)
        case .inputUnavailable:
            return Problem(
                text: localized(
                    "This app is not allowed to use the mouse and keyboard yet. Turn on Accessibility.",
                    "まだマウスとキーボードの操作が許可されていません。「アクセシビリティ」を許可してください。",
                    "아직 마우스와 키보드를 조작할 권한이 없습니다. ‘손쉬운 사용’을 허용해 주세요."),
                remedy: permissions)
        case .tooLong:
            return Problem(text: localized(
                "This is taking more steps than expected, so it stopped. Say “go on” to continue.",
                "手順が多くなりすぎたので、いったん止めました。「続けて」と言うと再開します。",
                "단계가 예상보다 많아져 멈췄습니다. ‘계속해’라고 말하면 이어서 합니다."))
        case .other(let reason):
            return Problem(text: localized("That did not work: \(reason)", "うまくいきませんでした：\(reason)", "실패했습니다: \(reason)"))
        }
    }

    static func microphoneProblem(_ error: any Error) -> Problem {
        switch error {
        case is SpeechInput.NotAllowed:
            Problem(
                text: localized(
                    "This app is not allowed to use the microphone. You can type instead.",
                    "マイクの使用が許可されていません。文字でも入力できます。",
                    "마이크 사용이 허용되지 않았습니다. 글자로도 입력할 수 있습니다."),
                remedy: (localized("Open permissions", "許可の設定を開く", "권한 설정 열기"), .settings(.permissions)))
        case let error as SpeechAnalyzerTranscriber.TranscriberError:
            Problem(
                text: localized(
                    "Speech in this language cannot be recognised on this Mac (\(error.description)). You can type instead.",
                    "この Mac では、選んだ言語の音声を認識できません（\(error.description)）。文字で入力できます。",
                    "이 Mac 에서는 선택한 언어의 음성을 인식할 수 없습니다(\(error.description)). 글자로 입력할 수 있습니다."),
                remedy: (localized("Choose the language", "言語を選ぶ", "언어 선택하기"), .settings(.general)))
        default:
            Problem(text: localized(
                "The microphone could not be started. You can type instead.",
                "マイクを開始できませんでした。文字で入力できます。",
                "마이크를 시작하지 못했습니다. 글자로 입력할 수 있습니다."))
        }
    }
}
