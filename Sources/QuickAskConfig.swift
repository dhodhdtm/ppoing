import Foundation

enum BackendProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case geminiAPI
    case agyCLI

    var id: String {
        return rawValue
    }

    var displayName: String {
        switch self {
        case .geminiAPI:
            return "Google Gemini API (무료 티어)"
        case .agyCLI:
            return "AGY CLI (로컬)"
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

    var agyModelName: String {
        switch self {
        case .fast:
            return "Gemini 4 Carbon (Low)"
        case .standard:
            return "Gemini 4 Carbon (Medium)"
        case .deep:
            return "Claude Sonnet 5.5 (Medium)"
        }
    }

    var geminiModelName: String {
        switch self {
        case .fast, .standard:
            return "gemini-2.5-flash"
        case .deep:
            return "gemini-2.5-pro"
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
            return "빠름 · 즉답 (Carbon Low / Flash 즉답)"
        case .standard:
            return "균형 · 표준 (Carbon Medium / Flash 균형)"
        case .deep:
            return "깊게 · 상세 (Sonnet 5.5 / Gemini Pro)"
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

    static let defaultSystemGuidance =
        "개념의 큰 그림만 빠르게 잡으려는 사용자에게 답해줘. "
        + "인사나 군더더기 없이 핵심부터 한국어로 답하고, "
        + "전문 용어는 쉬운 말과 짧은 비유 1개로 풀어서 전체 3~5줄 이내 입문 개요 수준으로 정리해줘."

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
        copy.geminiModel = trimmedModel.isEmpty ? GeminiClient.defaultModel : trimmedModel
        let trimmedPath = agyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.agyPath = trimmedPath.isEmpty ? "/opt/homebrew/bin/agy" : trimmedPath
        let trimmedGuidance = systemGuidance.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.systemGuidance = trimmedGuidance.isEmpty ? Self.defaultSystemGuidance : trimmedGuidance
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
