import Foundation

/// What an input would do that an undo does not take back.
///
/// The model names it with every input, and ``OperatorActionFacts/effect`` looks at
/// the same input independently. Whichever answer is worse wins: a page that
/// talks the model into calling a purchase harmless still has a button that says
/// "購入".
public enum OperatorEffect: String, Sendable, CaseIterable, Codable {
    case none
    /// Runs a command in a terminal.
    case run
    /// Installs software or an extension.
    case install
    /// Grants an app or a site a permission, or accepts terms.
    case permission
    /// Sends, posts, publishes or shares something other people will see.
    case send
    /// Deletes, overwrites or discards something.
    case delete
    /// Spends money.
    case pay

    private var severity: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    static func worse(_ a: OperatorEffect, _ b: OperatorEffect) -> OperatorEffect {
        a.severity >= b.severity ? a : b
    }
}

/// What stands between an input and the desktop.
public enum OperatorConfirmation: Sendable, Equatable {
    case none
    /// Goes ahead by itself unless the user stops it in time.
    case countdown(seconds: Double)
    /// Waits for an explicit yes. `spoken` is whether saying it is enough.
    case ask(spoken: Bool)

    /// Ordinary inputs are never confirmed: an operator that asks before each click
    /// is slower than doing it by hand. Money always waits for a button press, in
    /// every mode — a voice in the room must not be able to spend it.
    public static func required(for effect: OperatorEffect, actsWithoutAsking: Bool) -> OperatorConfirmation {
        switch effect {
        case .none: .none
        case .pay: .ask(spoken: false)
        default: actsWithoutAsking ? .countdown(seconds: 2.5) : .ask(spoken: true)
        }
    }
}

/// Everything known about one input before it is sent.
public struct OperatorActionFacts: Sendable, Equatable {
    /// What the model said the input does.
    public var declared: OperatorEffect
    /// The name the model gave the target, and what the control under the pointer calls itself.
    public var labels: [String]
    /// The chord about to be pressed, such as `cmd+return`.
    public var keys: String?
    public var bundleID: String?

    public init(declared: OperatorEffect, labels: [String] = [], keys: String? = nil, bundleID: String? = nil) {
        self.declared = declared
        self.labels = labels
        self.keys = keys
        self.bundleID = bundleID
    }

    public var effect: OperatorEffect {
        var worst = declared
        for label in labels { worst = .worse(worst, Self.effect(ofLabel: label)) }
        if let keys { worst = .worse(worst, Self.effect(ofKeys: keys, bundleID: bundleID)) }
        return worst
    }

    // MARK: - Reading labels

    /// Longer than this and it is content — a mail titled "account deletion notice" —
    /// rather than the name of a control.
    private static let longestControlName = 24

    static func effect(ofLabel label: String) -> OperatorEffect {
        let text = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= longestControlName,
              !notActions.contains(where: text.contains) else { return .none }
        let words = Set(text.split { !$0.isLetter }.map(String.init))
        var worst = OperatorEffect.none
        for (effect, vocabulary) in vocabularies {
            // Latin words are matched whole ("post" is not "posture"); Japanese and
            // Korean do not separate words, so theirs are matched anywhere.
            let hit = vocabulary.contains { term in
                if term.contains(" ") { return text.contains(term) }
                return term.first?.isASCII == true ? words.contains(term) : text.contains(term)
            }
            if hit { worst = .worse(worst, effect) }
        }
        return worst
    }

    /// Names of places and states that contain an action's name: the Sent folder, the
    /// order history, the sender column.
    private static let notActions = [
        "済み", "済", "履歴", "送信者", "送信元", "送信先", "送信日", "送信トレイ", "削除しない", "送信しない", "許可しない",
        "history", "don't", "do not", "내역", "보낸", "안 함", "허용 안",
    ]

    private static let vocabularies: [(OperatorEffect, [String])] = [
        (.pay, ["購入", "支払", "決済", "注文を確定", "注文する", "課金", "今すぐ買う",
                "buy", "purchase", "pay", "checkout", "subscribe", "place order", "place your order",
                "구매", "결제", "주문하기"]),
        (.delete, ["削除", "消去", "ゴミ箱", "ごみ箱", "破棄", "空にする", "初期化",
                   "delete", "erase", "trash", "discard", "empty trash", "reset",
                   "삭제", "지우기", "휴지통", "초기화"]),
        (.send, ["送信", "投稿", "公開", "送る", "共有する",
                 "send", "post", "publish", "submit", "tweet",
                 "보내기", "전송", "게시", "제출"]),
        (.permission, ["許可", "承認", "同意",
                       "allow", "authorize", "approve", "grant", "agree",
                       "허용", "승인", "동의"]),
        (.install, ["インストール", "install", "설치"]),
    ]

    // MARK: - Reading keys

    static func effect(ofKeys keys: String, bundleID: String?) -> OperatorEffect {
        let parts = Set(keys.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) })
        let command = !parts.isDisjoint(with: ["cmd", "command", "super"])
        let submits = !parts.isDisjoint(with: ["return", "enter"])
        let erases = !parts.isDisjoint(with: ["delete", "backspace"])
        if submits, let bundleID, terminals.contains(bundleID) { return .run }
        if submits, let bundleID, messengers.contains(bundleID), parts.isDisjoint(with: ["shift", "option", "alt"]) {
            return .send
        }
        if submits, command { return .send }
        if erases, command, bundleID == "com.apple.finder" { return .delete }
        return .none
    }

    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
    ]
    /// Apps where Return in the message field sends it.
    private static let messengers: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams", "com.hnc.Discord",
        "com.apple.MobileSMS", "jp.naver.line.mac", "com.kakao.KakaoTalkMac", "net.whatsapp.WhatsApp",
        "org.telegram.desktop", "ru.keepcoder.Telegram", "com.facebook.archon", "us.zoom.xos",
    ]
}
