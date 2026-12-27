import Foundation

/// The speech recognition engine to use for audio transcription.
public enum TranscriptionEngine: String, Codable, Sendable, CaseIterable {
    /// On-device transcription using Apple's SpeechAnalyzer (macOS 26+). Completely local and private.
    case apple
    /// High-accuracy cloud transcription and intent recognition using Google Gemini.
    case gemini

    public var title: String {
        switch self {
        case .apple:
            return "macOS (On-Device)"
        case .gemini:
            return "Gemini Helium (Cloud)"
        }
    }
}

/// Where a model lives and which adapter can talk to it.
public struct ModelRef: Codable, Sendable, Hashable {
    public var provider: String   // "gemini" | "anthropic" | "openai-compatible" | "apple"
    public var model: String      // e.g. "gemini-helium"
    /// Optional per-route override of thinking depth. Gemini models that reject
    /// `minimal` get `low`, Anthropic maps it to no thinking, and other providers
    /// map as close as they can or drop it if unsupported.
    public var reasoningLevel: ReasoningLevel?

    public init(provider: String, model: String, reasoningLevel: ReasoningLevel? = nil) {
        self.provider = provider
        self.model = model
        self.reasoningLevel = reasoningLevel
    }
}

public enum ReasoningLevel: String, Codable, Sendable, Comparable {
    case minimal, low, medium, high

    private var rank: Int {
        switch self {
        case .minimal: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}

/// The unit of routing. Every LLM call in the app declares which task it is,
/// and the policy — not the call site — decides which model runs it.
public enum AgentTask: String, Codable, Sendable, CaseIterable {
    /// Tier 1. On-device gate: "is this worth interrupting the user about?"
    case triage
    /// Tier 2. Cheap classification / short summarisation.
    case classify
    /// Tier 3. The workhorse: answering, tool use, vision.
    case answer
    /// Tier 3. Screen understanding with images attached.
    case vision
    /// Tier 4. Long-context or hard reasoning, on explicit request only.
    case hardReasoning
}

/// Model IDs and prices are deliberately *not* compiled in. Gemini model
/// prices change and preview model IDs get retired; both
/// should be a config edit, not a code change.
public struct RoutingPolicy: Codable, Sendable {
    public var routes: [AgentTask: ModelRef]
    public var fallbacks: [AgentTask: [ModelRef]]
    /// Hard ceiling on output tokens per task, to bound cost of a runaway loop.
    public var maxOutputTokens: [AgentTask: Int]

    public init(
        routes: [AgentTask: ModelRef],
        fallbacks: [AgentTask: [ModelRef]] = [:],
        maxOutputTokens: [AgentTask: Int] = [:]
    ) {
        self.routes = routes
        self.fallbacks = fallbacks
        self.maxOutputTokens = maxOutputTokens
    }

    /// Current defaults as of 2026-12 (Gemini Helium, GA 2026-12-18). See docs/architecture_v2_design_proposals.md §3.
    public static let `default` = RoutingPolicy(
        routes: [
            .triage: ModelRef(provider: "apple", model: "system"),
            .classify: ModelRef(provider: "gemini", model: RoutingPolicy.currentGeminiModel, reasoningLevel: .minimal),
            .answer: ModelRef(provider: "gemini", model: RoutingPolicy.currentGeminiModel, reasoningLevel: .low),
            .vision: ModelRef(provider: "gemini", model: RoutingPolicy.currentGeminiModel, reasoningLevel: .low),
            .hardReasoning: ModelRef(provider: "gemini", model: RoutingPolicy.currentGeminiModel, reasoningLevel: .high),
        ],
        // One Gemini model across every cloud tier. The cheaper Flash Lite is
        // deliberately not used: two model IDs meant two sets of quota,
        // capability and deprecation dates to track for a saving that the
        // triage gate already makes irrelevant — the on-device gate is what
        // keeps the constant path free, not the price of the fallback. Cost is
        // held down by `reasoningLevel` and `maxOutputTokens` instead.
        fallbacks: [
            .triage: [
                ModelRef(provider: "gemini", model: RoutingPolicy.currentGeminiModel, reasoningLevel: .minimal),
            ],
            .answer: [
                ModelRef(provider: "anthropic", model: RoutingPolicy.currentAnthropicModel),
                ModelRef(provider: "openai-compatible", model: RoutingPolicy.currentOpenAIModel),
            ],
            .vision: [
                ModelRef(provider: "anthropic", model: RoutingPolicy.currentAnthropicModel),
                ModelRef(provider: "openai-compatible", model: RoutingPolicy.currentOpenAIModel),
            ],
        ],
        maxOutputTokens: [
            .triage: 256,
            .classify: 512,
            .answer: 4096,
            .vision: 4096,
            .hardReasoning: 16384,
        ]
    )

    /// The Gemini model a saved route is moved to when its model is legacy.
    public static let currentGeminiModel = "gemini-helium"

    /// Gemini IDs a saved config.json may still name: the previous app defaults
    /// (`gemini-4-hydrogen`, `gemini-3.8-flash`) and older models that Google has shut
    /// down, no longer offers (`gemini-3.7-flash` is answered by 3.8) or advises to leave.
    /// `save()` writes the whole routing table, so a file saved under an older
    /// build pins every route to the old default; without this, changing the
    /// default in code never reaches an existing install.
    public static let legacyGeminiModels: Set<String> = [
        "gemini-4-hydrogen",
        "gemini-3.8-flash",
        "gemini-3.7-flash",
        "gemini-3.6-flash",
        "gemini-3.5-flash",
        "gemini-3-flash-preview",
        "gemini-3-pro-preview",
        "gemini-3.1-pro-preview",
        "gemini-3.1-flash-lite-preview",
        "gemini-2.5-flash",
        "gemini-2.5-pro",
        "gemini-2.0-flash",
        "gemini-2.0-flash-lite",
    ]

    /// The Claude model used when Gemini cannot answer, and the one a saved
    /// route is moved to when its model is retired.
    ///
    /// Not 5.6: it always thinks, inside `maxOutputTokens`, and can pause a
    /// stream for up to 30 s, which is `HTTPStreaming`'s idle timeout. 5.5
    /// can be told not to think, which `AnthropicExecutor` does when, as here, no
    /// reasoning level is set.
    public static let currentAnthropicModel = "claude-sonnet-5-5"

    /// Claude IDs that were this app's default and that the Claude API no
    /// longer serves (retired 2026-11-30): every request to them is a 404, so a
    /// fallback pinned to one fails exactly when it is needed.
    /// https://platform.claude.com/docs/en/about-claude/model-deprecations
    public static let retiredAnthropicModels: Set<String> = [
        "claude-sonnet-4-5",
        "claude-sonnet-4-5-20250929",
    ]

    /// The OpenAI model behind the last fallback, and the one a saved route is
    /// moved to when its model is retired.
    ///
    /// Not `gpt-6.2-sol`, which OpenAI names as the replacement for `gpt-5.1`:
    /// it takes function tools only on the Responses API, and
    /// `OpenAICompatibleExecutor` speaks Chat Completions, where an answer
    /// request always carries tools. `gpt-6-sol` accepts them there when
    /// `reasoning_effort` is `none`, which the executor sends.
    /// https://developers.openai.com/api/docs/models/gpt-6-sol
    public static let currentOpenAIModel = "gpt-6-sol"

    /// OpenAI IDs that were this app's default and that OpenAI shuts down on
    /// 2027-04-01. https://developers.openai.com/api/docs/deprecations
    public static let retiredOpenAIModels: Set<String> = [
        "gpt-5.1",
        "gpt-5.1-2025-11-13",
    ]

    /// This policy with every route on a legacy or retired model of Gemini,
    /// Claude or OpenAI moved to the current one of the same provider.
    /// Reasoning levels and all other routes are kept as they are.
    public func migratingLegacyModels() -> RoutingPolicy {
        func migrate(_ ref: ModelRef) -> ModelRef {
            var migrated = ref
            switch ref.provider {
            case "gemini" where Self.legacyGeminiModels.contains(ref.model.lowercased()):
                migrated.model = Self.currentGeminiModel
            case "anthropic" where Self.retiredAnthropicModels.contains(ref.model.lowercased()):
                migrated.model = Self.currentAnthropicModel
            case "openai-compatible" where Self.retiredOpenAIModels.contains(ref.model.lowercased()):
                migrated.model = Self.currentOpenAIModel
            default:
                break
            }
            return migrated
        }
        var policy = self
        policy.routes = routes.mapValues(migrate)
        policy.fallbacks = fallbacks.mapValues { $0.map(migrate) }
        return policy
    }
}

/// How the agent reaches a browser: attach to the user's running Chrome first (their logins
/// are the point), and only launch a private profile when asked to.
public struct BrowserAutomationSettings: Codable, Sendable, Equatable {
    /// Whether browser tools are registered at all.
    public var enabled: Bool
    public var devtoolsHost: String
    /// DevTools ports probed in order; the first that answers wins.
    public var devtoolsPorts: [Int]
    /// Start a dedicated Chrome (own profile, `launchPort`) when nothing is
    /// listening. Off by default: a second browser window appearing unasked
    /// is a side effect the user should opt into.
    public var launchIfMissing: Bool
    public var launchPort: Int
    /// Fall back to macOS Accessibility on the frontmost browser window when
    /// no DevTools endpoint is reachable.
    public var accessibilityFallback: Bool
    /// Extra guidance appended to the act/observe/extract prompts, e.g. site
    /// conventions the user cares about.
    public var instructions: String?
    /// Which routing tier answers observe / act / extract. These are
    /// structured-output calls over a page outline; a low-reasoning tier is
    /// usually enough and much faster than the answering tier.
    public var inferenceTask: AgentTask

    public init(
        enabled: Bool = true,
        devtoolsHost: String = "127.0.0.1",
        devtoolsPorts: [Int] = [9222, 9333],
        launchIfMissing: Bool = false,
        launchPort: Int = 9222,
        accessibilityFallback: Bool = true,
        instructions: String? = nil,
        inferenceTask: AgentTask = .answer
    ) {
        self.enabled = enabled
        self.devtoolsHost = devtoolsHost
        self.devtoolsPorts = devtoolsPorts
        self.launchIfMissing = launchIfMissing
        self.launchPort = launchPort
        self.accessibilityFallback = accessibilityFallback
        self.instructions = instructions
        self.inferenceTask = inferenceTask
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = BrowserAutomationSettings()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? fallback.enabled
        devtoolsHost = try container.decodeIfPresent(String.self, forKey: .devtoolsHost) ?? fallback.devtoolsHost
        devtoolsPorts = try container.decodeIfPresent([Int].self, forKey: .devtoolsPorts) ?? fallback.devtoolsPorts
        launchIfMissing = try container.decodeIfPresent(Bool.self, forKey: .launchIfMissing) ?? fallback.launchIfMissing
        launchPort = try container.decodeIfPresent(Int.self, forKey: .launchPort) ?? fallback.launchPort
        accessibilityFallback = try container.decodeIfPresent(Bool.self, forKey: .accessibilityFallback) ?? fallback.accessibilityFallback
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
        inferenceTask = try container.decodeIfPresent(AgentTask.self, forKey: .inferenceTask) ?? fallback.inferenceTask
    }
}

public struct AgentConfiguration: Codable, Sendable {
    public var routing: RoutingPolicy

    /// Minimum gap between two proactive interruptions, regardless of how many
    /// interesting things happen. Cognitive-load guard (REQ-9).
    public var minSecondsBetweenProactiveAlerts: Double
    /// How long after typing stops before we sample the screen.
    public var typingPauseSeconds: Double
    /// Retention for raw observations.
    public var retentionDays: Int

    public var proactiveEnabled: Bool
    /// Whether the microphone and the system-audio tap stay open for the life
    /// of the process.
    ///
    /// Off by default, and the default is the point. An always-open microphone
    /// costs a permanent recording indicator, a device other apps cannot take
    /// exclusive use of, and a transcript of every room the Mac is in — paid
    /// continuously, in exchange for a capability that is only occasionally
    /// wanted. With this off, capture is opened when a voice conversation
    /// starts and closed when it ends.
    public var alwaysListening: Bool
    public var transcriptionEngine: TranscriptionEngine
    public var mcpServerEnabled: Bool
    /// Lets MCP clients run the tools that act on this Mac (`run_applescript`,
    /// `computer`, `click_element`, `typesafe_act`, live `autonomous_act`, and
    /// the browser tools that evaluate JavaScript or write files) with no
    /// approval prompt, because a stdio server has no UI to ask in.
    ///
    /// Off by default: the MCP caller is itself a model reading untrusted
    /// content, so "the client asked" is not the same as "the user agreed".
    public var mcpAllowDangerousTools: Bool
    /// Runs every operation that would ask "Approve this operation" in the app
    /// without asking, and records each one in the chat instead.
    ///
    /// Off by default. The model choosing the operation reads untrusted screen
    /// and web content, so with this on an injected instruction can run
    /// AppleScript or type into a terminal unchecked. What stays in force: the
    /// hard refusals (`FileWritePolicy`), the per-task action budget, target
    /// revalidation and the stop button. Kept here rather than in
    /// `UserDefaults` because `write_file` refuses this directory, so while it
    /// is off the agent cannot turn it on without an approved operation. Once
    /// on, an auto-approved script could rewrite this file like any other.
    public var autoApproveActions: Bool

    /// Apps never captured, by bundle ID prefix. Enforced *before* anything is
    /// written to disk (REQ-10 zero-trust pre-capture exclusion).
    public var excludedBundleIDs: [String]
    /// Window titles matching any of these (case-insensitive) are dropped.
    public var excludedWindowPatterns: [String]

    public var databaseURL: URL

    /// Model used for local EmbeddingGemma 2 System One evaluations and memory embeddings.
    public var embeddingGemmaModel: String

    /// Browser automation (snapshot / act / extract tools).
    public var browser: BrowserAutomationSettings

    public init(
        routing: RoutingPolicy = .default,
        minSecondsBetweenProactiveAlerts: Double = 60,
        typingPauseSeconds: Double = 1.5,
        retentionDays: Int = 30,
        proactiveEnabled: Bool = true,
        alwaysListening: Bool = false,
        transcriptionEngine: TranscriptionEngine = .gemini,
        mcpServerEnabled: Bool = true,
        mcpAllowDangerousTools: Bool = false,
        autoApproveActions: Bool = false,
        excludedBundleIDs: [String] = AgentConfiguration.defaultExcludedBundleIDs,
        excludedWindowPatterns: [String] = AgentConfiguration.defaultExcludedWindowPatterns,
        databaseURL: URL? = nil,
        embeddingGemmaModel: String = AgentConfiguration.defaultEmbeddingGemmaModel,
        browser: BrowserAutomationSettings = BrowserAutomationSettings()
    ) {
        self.routing = routing
        self.minSecondsBetweenProactiveAlerts = minSecondsBetweenProactiveAlerts
        self.typingPauseSeconds = typingPauseSeconds
        self.retentionDays = retentionDays
        self.proactiveEnabled = proactiveEnabled
        self.alwaysListening = alwaysListening
        self.transcriptionEngine = transcriptionEngine
        self.mcpServerEnabled = mcpServerEnabled
        self.mcpAllowDangerousTools = mcpAllowDangerousTools
        self.autoApproveActions = autoApproveActions
        self.excludedBundleIDs = excludedBundleIDs
        self.excludedWindowPatterns = excludedWindowPatterns
        self.databaseURL = databaseURL ?? AgentConfiguration.defaultDatabaseURL
        self.embeddingGemmaModel = AgentConfiguration.sanitizeEmbeddingGemmaModel(embeddingGemmaModel)
        self.browser = browser
    }

    /// Decoded key by key, falling back to the default for anything absent.
    ///
    /// The synthesised initialiser requires *every* key to be present, so
    /// adding one field to this struct would make every config.json written
    /// before it fail to decode — and `load`'s callers turn a decode failure
    /// into a silent revert to defaults, discarding the user's whole file to
    /// recover one missing setting. `alwaysListening` is the first field to be
    /// added since anyone could have saved a file, which is what made this
    /// worth fixing rather than noting.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AgentConfiguration()

        func value<T: Decodable>(_ key: CodingKeys, _ default: T) throws -> T {
            try container.decodeIfPresent(T.self, forKey: key) ?? `default`
        }

        routing = try value(.routing, fallback.routing).migratingLegacyModels()
        minSecondsBetweenProactiveAlerts = try value(
            .minSecondsBetweenProactiveAlerts, fallback.minSecondsBetweenProactiveAlerts)
        typingPauseSeconds = try value(.typingPauseSeconds, fallback.typingPauseSeconds)
        retentionDays = try value(.retentionDays, fallback.retentionDays)
        proactiveEnabled = try value(.proactiveEnabled, fallback.proactiveEnabled)
        alwaysListening = try value(.alwaysListening, fallback.alwaysListening)
        transcriptionEngine = try value(.transcriptionEngine, fallback.transcriptionEngine)
        mcpServerEnabled = try value(.mcpServerEnabled, fallback.mcpServerEnabled)
        mcpAllowDangerousTools = try value(.mcpAllowDangerousTools, fallback.mcpAllowDangerousTools)
        autoApproveActions = try value(.autoApproveActions, fallback.autoApproveActions)
        excludedBundleIDs = try value(.excludedBundleIDs, fallback.excludedBundleIDs)
        excludedWindowPatterns = try value(
            .excludedWindowPatterns, fallback.excludedWindowPatterns)
        databaseURL = try value(.databaseURL, fallback.databaseURL)
        let rawModel = try value(.embeddingGemmaModel, fallback.embeddingGemmaModel)
        embeddingGemmaModel = AgentConfiguration.sanitizeEmbeddingGemmaModel(rawModel)
        browser = try value(.browser, fallback.browser)
    }

    public static let defaultEmbeddingGemmaModel: String = "google/embeddinggemma-2-740m"

    /// Validates and sanitizes model identifiers to prevent path traversal, control character injection, or DoS.
    public static func sanitizeEmbeddingGemmaModel(_ model: String?) -> String {
        guard let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else {
            return defaultEmbeddingGemmaModel
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/-_."))
        guard model.count <= 64, model.unicodeScalars.allSatisfy({ allowed.contains($0) }), !model.contains("..") else {
            return defaultEmbeddingGemmaModel
        }
        return model
    }

    public static let defaultExcludedBundleIDs: [String] = [
        "com.agilebits.onepassword",
        "com.1password",
        "com.bitwarden",
        "com.apple.keychainaccess",
        "com.lastpass",
        "com.dashlane",
        "com.apple.Passwords",
    ]

    public static let defaultExcludedWindowPatterns: [String] = [
        "private browsing",
        "incognito",
        "シークレット",
        "password",
        "パスワード",
        "sign in",
        "2fa",
        "one-time code",
    ]

    public static var defaultSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "MyComputerAgent", directoryHint: .isDirectory)
    }

    public static var defaultDatabaseURL: URL {
        defaultSupportDirectory.appending(path: "context.sqlite3")
    }

    public static var defaultConfigURL: URL {
        defaultSupportDirectory.appending(path: "config.json")
    }

    /// Loads config from disk, falling back to defaults. Never throws on a
    /// missing file — a fresh install should just work.
    public static func load(from url: URL? = nil) throws -> AgentConfiguration {
        let url = url ?? defaultConfigURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentConfiguration()
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(AgentConfiguration.self, from: data)
    }

    public func save(to url: URL? = nil) throws {
        let url = url ?? Self.defaultConfigURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// The pre-capture privacy gate. Called before an observation is built, so
    /// excluded content never reaches memory or disk.
    public func isExcluded(bundleID: String?, windowTitle: String) -> Bool {
        if let bundleID {
            let lower = bundleID.lowercased()
            if excludedBundleIDs.contains(where: { lower.hasPrefix($0.lowercased()) }) {
                return true
            }
        }
        let title = windowTitle.lowercased()
        return excludedWindowPatterns.contains { title.contains($0.lowercased()) }
    }
}

/// The tabs in the Settings window.
public enum SettingsTab: String, Sendable, Hashable, CaseIterable {
    case general
    case overlay
    case shortcuts
    case models
    case permissions
}

