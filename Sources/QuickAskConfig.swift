import Foundation

enum BackendProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case claudeCode
    case agyCLI
    case codexCLI
    case geminiAPI

    var id: String {
        return rawValue
    }

    var displayName: String {
        switch self {
        case .claudeCode:
            return "Claude Code (로컬 로그인)"
        case .agyCLI:
            return "AGY CLI (로컬 로그인)"
        case .codexCLI:
            return "Codex CLI (로컬 로그인)"
        case .geminiAPI:
            return "Google Gemini API (무료 키)"
        }
    }

    /// CLI-backed providers fall back through the other signed-in CLIs; the Gemini API does not.
    var engine: AnswerEngine? {
        switch self {
        case .claudeCode:
            return .claudeCode
        case .agyCLI:
            return .agy
        case .codexCLI:
            return .codex
        case .geminiAPI:
            return nil
        }
    }
}

enum ModelPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case fast
    case standard
    case deep

    var id: String {
        return rawValue
    }

    var shortLabel: String {
        switch self {
        case .fast:
            return "빠름"
        case .standard:
            return "균형"
        case .deep:
            return "깊게"
        }
    }

    /// Stable `agy models` IDs. agy 1.6.1 renamed the display names ("Gemini 4 Carbon (Low)" →
    /// "Gemini Carbon (Low)") and rejects the old ones, while the IDs stayed the same.
    var agyModelName: String {
        switch self {
        case .fast:
            return "gemini-4-carbon-low"
        case .standard:
            return "gemini-4-carbon-medium"
        case .deep:
            return "claude-sonnet-5-5-medium"
        }
    }

    /// Claude Code `--model` alias and `--effort` level.
    var claudeModelName: String {
        switch self {
        case .fast, .standard:
            return "sonnet"
        case .deep:
            return "opus"
        }
    }

    var claudeEffort: String {
        switch self {
        case .fast:
            return "low"
        case .standard, .deep:
            return "medium"
        }
    }

    /// Codex keeps the user's configured model; only reasoning effort changes.
    var codexEffort: String {
        switch self {
        case .fast:
            return "low"
        case .standard:
            return "medium"
        case .deep:
            return "high"
        }
    }

    /// Free-tier Gemini API models. No thinkingConfig is sent for these, so each runs at its
    /// default level (Flash-Lite minimal, 3.8 Flash medium, 4 Hydrogen high).
    var geminiModelName: String {
        switch self {
        case .fast:
            return "gemini-3.1-flash-lite"
        case .standard:
            return "gemini-3.8-flash"
        case .deep:
            return "gemini-4-hydrogen"
        }
    }

    var geminiThinkingBudget: Int? {
        switch self {
        case .fast:
            return 0
        case .standard:
            return 1_024
        case .deep:
            return nil
        }
    }

    var description: String {
        switch self {
        case .fast:
            return "빠름 · 즉답 (Sonnet low / Carbon Low)"
        case .standard:
            return "균형 · 표준 (Sonnet medium / Carbon Medium)"
        case .deep:
            return "깊게 · 상세 (Opus / AGY Sonnet)"
        }
    }
}

struct HotKeySpec: Codable, Equatable, Sendable {
    var key: String
    var modifiers: [ModifierKey]

    static let defaultSpec = HotKeySpec(key: "Space", modifiers: [.option])

    var keyCode: UInt32? {
        return KeyCodeMap.keyCode(for: key)
    }

    var carbonModifiers: UInt32 {
        return ModifierKey.carbonFlags(for: modifiers)
    }

    var displayCombo: String {
        return KeyCodeMap.displayCombo(modifiers: modifiers, key: key)
    }

    func sanitized() -> HotKeySpec {
        let orderedMods = ModifierKey.ordered(modifiers)
        guard !orderedMods.isEmpty, KeyCodeMap.keyCode(for: key) != nil else {
            return .defaultSpec
        }
        return HotKeySpec(key: KeyCodeMap.normalizedLabel(key), modifiers: orderedMods)
    }
}

struct QuickAskConfig: Codable, Equatable, Sendable {
    static let currentVersion = 1

    static let legacyDefaultSystemGuidance =
        "개념의 큰 그림만 빠르게 잡으려는 사용자에게 답해줘. "
        + "인사나 군더더기 없이 핵심부터 한국어로 답하고, "
        + "전문 용어는 쉬운 말과 짧은 비유 1개로 풀어서 전체 3~5줄 이내 입문 개요 수준으로 정리해줘."

    static let defaultSystemGuidance = """
        You are Ppoing, an instant micro-reference HUD. Reply in the exact same language as the user's question, with zero greetings, filler, or meta-commentary.

        Formatting & depth:
        - Lead with one bold takeaway sentence (**...**), followed by at most 2-3 tight bullets (3-5 lines total).
        - Adapt to the question type:
          - Concept / term: plain explanation + 1 crisp everyday analogy + where it is used.
          - Comparison (A vs B): core difference in line 1, then when to use A vs B (no forced analogy).
          - How-to / error / command: root cause or direct fix + copy-ready command or snippet.
          - Quick lookup / translation: 1-2 lines only, no padding.
        - Explain unavoidable jargon briefly in parentheses on first mention.
        - On follow-up turns, never repeat earlier explanations; go one level deeper only on what was just asked.
        - If ambiguous, answer the most common meaning and add one short note at the end; if unsure of a fact, say so directly instead of guessing.
        """

    var version: Int
    var provider: BackendProvider
    var geminiModel: String
    var hotKey: HotKeySpec
    var defaultPreset: ModelPreset
    var agyPath: String
    var autoResetSeconds: Int
    var systemGuidance: String
    var stripRouterBadge: Bool

    init(
        version: Int,
        provider: BackendProvider = .geminiAPI,
        geminiModel: String = GeminiClient.defaultModel,
        hotKey: HotKeySpec,
        defaultPreset: ModelPreset,
        agyPath: String,
        autoResetSeconds: Int,
        systemGuidance: String,
        stripRouterBadge: Bool
    ) {
        self.version = version
        self.provider = provider
        self.geminiModel = geminiModel
        self.hotKey = hotKey
        self.defaultPreset = defaultPreset
        self.agyPath = agyPath
        self.autoResetSeconds = autoResetSeconds
        self.systemGuidance = systemGuidance
        self.stripRouterBadge = stripRouterBadge
    }

    enum CodingKeys: String, CodingKey {
        case version
        case provider
        case geminiModel
        case hotKey
        case defaultPreset
        case agyPath
        case autoResetSeconds
        case systemGuidance
        case stripRouterBadge
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        // Preserve legacy agyCLI behavior for pre-Phase1 config files that omitted `provider`.
        provider = try container.decodeIfPresent(BackendProvider.self, forKey: .provider) ?? .agyCLI
        geminiModel =
            try container.decodeIfPresent(String.self, forKey: .geminiModel) ?? GeminiClient.defaultModel
        hotKey = try container.decodeIfPresent(HotKeySpec.self, forKey: .hotKey) ?? .defaultSpec
        defaultPreset = try container.decodeIfPresent(ModelPreset.self, forKey: .defaultPreset) ?? .fast
        agyPath = try container.decodeIfPresent(String.self, forKey: .agyPath) ?? "/opt/homebrew/bin/agy"
        autoResetSeconds = try container.decodeIfPresent(Int.self, forKey: .autoResetSeconds) ?? 180
        systemGuidance =
            try container.decodeIfPresent(String.self, forKey: .systemGuidance) ?? Self.defaultSystemGuidance
        stripRouterBadge = try container.decodeIfPresent(Bool.self, forKey: .stripRouterBadge) ?? true
    }

    static func defaultConfig() -> QuickAskConfig {
        return QuickAskConfig(
            version: currentVersion,
            provider: .geminiAPI,
            geminiModel: GeminiClient.defaultModel,
            hotKey: .defaultSpec,
            defaultPreset: .fast,
            agyPath: "/opt/homebrew/bin/agy",
            autoResetSeconds: 180,
            systemGuidance: defaultSystemGuidance,
            stripRouterBadge: true
        )
    }

    func sanitized() -> QuickAskConfig {
        var copy = self
        copy.version = Self.currentVersion
        copy.hotKey = hotKey.sanitized()
        copy.autoResetSeconds = max(30, min(3_600, autoResetSeconds))
        let trimmedModel = geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.geminiModel =
            trimmedModel.isEmpty || GeminiClient.retiredModels.contains(trimmedModel)
            ? GeminiClient.defaultModel : trimmedModel
        let trimmedPath = agyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.agyPath = trimmedPath.isEmpty ? "/opt/homebrew/bin/agy" : trimmedPath
        let trimmedGuidance = systemGuidance.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedGuidance.isEmpty || trimmedGuidance == Self.legacyDefaultSystemGuidance {
            copy.systemGuidance = Self.defaultSystemGuidance
        } else {
            copy.systemGuidance = trimmedGuidance
        }
        return copy
    }
}

final class QuickAskConfigStore: @unchecked Sendable {
    static let defaultDirectoryURL: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".config/daily-tools", isDirectory: true)
    }()

    static let defaultFileURL: URL = {
        return defaultDirectoryURL.appendingPathComponent("quickask.json")
    }()

    let fileURL: URL

    init(fileURL: URL = QuickAskConfigStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    func load() -> QuickAskConfig {
        guard let data = try? Data(contentsOf: fileURL) else {
            let defaults = QuickAskConfig.defaultConfig()
            try? save(defaults)
            return defaults
        }
        guard let decoded = try? JSONDecoder().decode(QuickAskConfig.self, from: data) else {
            return QuickAskConfig.defaultConfig()
        }
        return decoded.sanitized()
    }

    func save(_ config: QuickAskConfig) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config.sanitized())
        try data.write(to: fileURL, options: .atomic)
    }
}
