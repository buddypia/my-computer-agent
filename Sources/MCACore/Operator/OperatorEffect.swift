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

    public static func worse(_ a: OperatorEffect, _ b: OperatorEffect) -> OperatorEffect {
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
    /// The name the model gave the target, and what is under the pointer calls itself.
    public var labels: [String]
    /// The buttons the input would press, by a click or by Return.
    public var buttons: [String]
    /// The presses about to be sent, as ``KeyChords`` spells them.
    public var chords: [String]
    /// The app that gets the input, by its identifier and by the name the user knows.
    public var bundleID: String?
    public var app: String?
    /// The title of the window that gets it.
    public var window: String?
    /// Whether the keyboard is in a field of several lines on a web page. Return sends
    /// the message in nearly every chat on the web.
    public var isWebComposer: Bool
    /// What is in the field Return is pressed in, or the end of it.
    public var text: String?
    /// The web addresses the input opens, or may open.
    public var addresses: [String]
    /// Whether what is clicked is in a dialog, and not in the window or the page behind it.
    public var isInDialog: Bool

    public init(
        declared: OperatorEffect, labels: [String] = [], buttons: [String] = [], chords: [String] = [],
        bundleID: String? = nil, app: String? = nil, window: String? = nil, isWebComposer: Bool = false, text: String? = nil,
        addresses: [String] = [], isInDialog: Bool = false
    ) {
        self.declared = declared
        self.labels = labels
        self.buttons = buttons
        self.chords = chords
        self.bundleID = bundleID
        self.app = app
        self.window = window
        self.isWebComposer = isWebComposer
        self.text = text
        self.addresses = addresses
        self.isInDialog = isInDialog
    }

    /// Whether the input would still do the same thing in the same place.
    public func isSame(as other: OperatorActionFacts) -> Bool {
        var (mine, theirs) = (self, other)
        (mine.window, theirs.window) = (nil, nil)
        return mine == theirs && isInSameWindow(as: other)
    }

    /// By the letters of the title. Unread counts and times in it change by themselves.
    public func isInSameWindow(as other: OperatorActionFacts) -> Bool {
        bundleID == other.bundleID && window?.filter(\.isLetter) == other.window?.filter(\.isLetter)
    }

    public var effect: OperatorEffect {
        var worst = declared
        for label in labels { worst = .worse(worst, Self.effect(ofLabel: label)) }
        for button in buttons { worst = .worse(worst, Self.effect(ofLabel: button, isButton: true)) }
        for chord in chords { worst = .worse(worst, Self.effect(ofChord: chord, bundleID: bundleID, isWebComposer: isWebComposer)) }
        return worst
    }

    // MARK: - Reading labels

    /// - Parameter isButton: a name longer than this is content — a mail titled "account
    ///   deletion notice" — unless it is known to be on a button.
    static func effect(ofLabel label: String, isButton: Bool = false) -> OperatorEffect {
        let text = label.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= (isButton ? 80 : 24) else { return .none }
        return vocabulary.reduce(.none) { worst, entry in
            entry.expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil ? worst : .worse(worst, entry.effect)
        }
    }

    /// What buttons say, by effect.
    ///
    /// Only the action itself counts. In Japanese and Korean the noun has to end the name
    /// or be made a verb: "送信" and "送信する" send, "送信済み" and "送信履歴" are places. In
    /// English the word has to stand alone and not be negated.
    static let words: [(effect: OperatorEffect, japanese: [String], korean: [String], english: [String])] = [
        (.pay, ["購入", "決済", "支払い", "支払", "課金", "送金", "振込", "振り込み"],
         ["구매", "결제", "주문", "송금", "이체"],
         ["buy", "purchase", "pay", "checkout", "subscribe", "place order", "place your order", "confirm order"]),
        (.delete, ["削除", "消去", "破棄", "初期化", "リセット", "退会", "解約", "上書き", "上書き保存"],
         ["삭제", "지우기", "초기화", "비우기", "탈퇴", "해지"],
         ["delete", "erase", "trash", "discard", "reset", "replace", "remove permanently"]),
        (.send, ["送信", "投稿", "公開", "ポスト", "応募", "提出"],
         ["보내기", "전송", "게시", "제출"],
         ["send", "post", "publish", "submit", "tweet"]),
        (.permission, ["許可", "承認", "同意"], ["허용", "승인", "동의"],
         ["allow", "authorize", "approve", "grant", "agree"]),
        (.install, ["インストール"], ["설치"], ["install"]),
    ]

    /// Names that are whole phrases or already verbs.
    static let phrases: [(effect: OperatorEffect, phrases: [String])] = [
        (.pay, ["注文を確定", "注文する", "今すぐ買う", "支払う", "振り込む", "주문하기"]),
        (.delete, ["ゴミ箱に", "ごみ箱に", "ゴミ箱を空", "ごみ箱を空", "空にする", "消す", "置き換える", "保存しない", "don't save", "저장 안 함", "휴지통"]),
        (.send, ["送る", "共有する"]),
    ]

    private static let vocabulary: [(effect: OperatorEffect, expression: NSRegularExpression)] = {
        func alternatives(_ terms: [String]) -> String {
            terms.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        }
        var patterns = words.flatMap { entry in
            // "Purchase history" is a place, and "delete history" is not.
            let isPlace = entry.effect == .delete ? "" : "(?! (history|settings|options|date|details))"
            return [
                (entry.effect, "(\(alternatives(entry.japanese)))(?=$|する|します(?!か)|して|を確定|[\\s!！)）、。])"),
                (entry.effect, "(\(alternatives(entry.korean)))(?=$|하기|합니다|하고|해요|\\s*확정|[!)])"),
                (entry.effect, "(?<!don't |not |never |undo |cancel )\\b(\(alternatives(entry.english)))\\b\(isPlace)"),
            ]
        }
        patterns += phrases.map { ($0.effect, alternatives($0.phrases)) }
        return patterns.compactMap { effect, pattern in
            (try? NSRegularExpression(pattern: pattern)).map { (effect, $0) }
        }
    }()

    // MARK: - Reading keys

    static func effect(ofChord chord: String, bundleID: String?, isWebComposer: Bool = false) -> OperatorEffect {
        let parts = Set(chord.split(separator: "+").map(String.init))
        let modifiers = parts.intersection(["cmd", "ctrl", "option", "shift"])
        if parts.contains("return") {
            if isTerminal(bundleID) { return .run }
            if modifiers.contains("cmd") { return .send }
            // With a modifier it is a line break in all of them.
            if modifiers.isEmpty, isWebComposer || bundleID.map(messengers.contains) == true { return .send }
        }
        if parts.contains("delete"), modifiers.contains("cmd"), bundleID == "com.apple.finder" { return .delete }
        if bundleID == "com.apple.mail", parts == ["cmd", "shift", "d"] { return .send }
        return .none
    }

    public static func isTerminal(_ bundleID: String?) -> Bool { bundleID.map(terminals.contains) ?? false }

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

    // MARK: - Reading addresses

    /// A web address can carry what is on the screen to whoever runs the server, and a
    /// page can ask for one to be opened. So opening one counts as sending when it holds
    /// more than a place to go, unless the user named the site or it is a search.
    public static func effect(ofOpening address: String, saidByUser words: String) -> OperatorEffect {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // A pane of System Settings.
        if text.hasPrefix("x-apple.systempreferences:") { return .none }
        // A page of the model's own making, which can open anything.
        if text.range(of: "^\(pageSchemes):", options: [.regularExpression, .caseInsensitive]) != nil { return .send }
        guard let parts = URLComponents(string: text.contains("://") ? text : "https://\(text)"),
              let host = parts.host?.lowercased() else { return .send }
        let isPlain = parts.user == nil && parts.password == nil && (parts.query ?? "").isEmpty && (parts.fragment ?? "").count <= 40
            && host.count <= 60 && !host.split(separator: ".").contains { $0.count > 24 }
            && parts.path.count <= 60 && !parts.path.split(separator: "/").contains { $0.count > 24 }
            && parts.path.range(of: #"\d{4,}"#, options: .regularExpression) == nil
        return isPlain || isSearch(host: host, path: parts.path) || isOwn(host: host, parts) || isNamed(host, in: words.lowercased())
            ? .none : .send
    }

    /// What `text` opens when Return is pressed behind it in an address bar. Browsers allow spaces
    /// after the host, and drop line breaks.
    ///
    /// - Parameter inBrowser: elsewhere, a name with a dot in it and nothing else is a file.
    public static func address(typed text: String, inBrowser: Bool) -> String? {
        let line = text.split(whereSeparator: \.isNewline).joined().trimmingCharacters(in: .whitespaces)
            // Browsers read these as dots as well. Before anything but a Latin name they end a sentence.
            .replacingOccurrences(of: "[。．｡](?=[A-Za-z0-9-]+([。．｡.:/?#]|$))", with: ".", options: .regularExpression)
        let host = #"([^\s/?#@:.]+\.)+[^\s/?#@:.]+\.?(:\d+)?"#
        let forms = [
            "(https?|\(pageSchemes)):\\S.*", "(view-source|javascript|blob):.+",
            // Spaces may surround the type, and "Data: 3 items" has none.
            #"data:\s*([\w.+-]+/[\w.+-]+\s*)?[;,].*"#, "([^\\s/?#]*@)?\(host)[/?#].*",
        ] + (inBrowser ? [host] : [])
        let isAddress = line.range(of: "^(\(forms.joined(separator: "|")))$", options: [.regularExpression, .caseInsensitive]) != nil
        return isAddress ? line : nil
    }

    private static let pageSchemes = "(view-source|data|javascript|blob)"

    /// Whether the user named the site: "github.com", or just "GitHub" where the ending is one of
    /// the old ones. Anybody can put a word before a name of their own, or register page.example and
    /// wait for "summarize this page". And what is at script.google.com is not Google's.
    private static func isNamed(_ host: String, in words: String) -> Bool {
        let labels = Array(host.split(separator: ".").map(String.init).drop { $0 == "www" })
        guard labels.count >= 2, let country = labels.last else { return false }
        let isPair = labels.count > 2 && country.count == 2 && ["co", "com", "ne", "or", "ac", "go", "re"].contains(labels[labels.count - 2])
        var names = [labels.joined(separator: ".")]
        if labels.count == (isPair ? 3 : 2), let name = labels.first, name.count >= 3, ["com", "net", "org", "edu", "gov", "jp", "kr", "uk", "de", "fr"].contains(country) {
            names.append(name)
        }
        return names.contains { name in
            words.range(
                of: "(?<![a-z0-9-])\(NSRegularExpression.escapedPattern(for: name))(?![a-z0-9-])", options: .regularExpression) != nil
        }
    }

    /// Only the search service itself sees what is asked there.
    private static func isSearch(host: String, path: String) -> Bool {
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        // Spelled out: google.example belongs to whoever registers it.
        let endings = ["com", "co.jp", "co.uk", "com.au", "ca", "de", "fr", "es", "it"]
        if path == "/search" || path.hasPrefix("/maps/"), endings.contains(where: { site == "google.\($0)" }) { return true }
        if path == "/s", endings.contains(where: { site == "amazon.\($0)" }) { return true }
        return [
            "google.co.kr/search", "youtube.com/results", "bing.com/search", "duckduckgo.com/", "search.yahoo.co.jp/search", "github.com/search",
            "x.com/search", "search.naver.com/search.naver",
        ].contains("\(site)\(path)") || site.hasSuffix(".wikipedia.org")
    }

    /// A draft of the user's own, which nobody else sees before it is saved or sent, or a search of their mail.
    private static func isOwn(host: String, _ parts: URLComponents) -> Bool {
        let query = parts.query ?? ""
        return switch host {
        case "calendar.google.com": parts.path.hasSuffix("/eventedit") || query.contains("action=TEMPLATE")
        case "mail.google.com": query.contains("view=cm") || (query.isEmpty && parts.fragment?.hasPrefix("search/") == true)
        default: false
        }
    }
}
