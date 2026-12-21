import AppKit
import Foundation

struct QAExchange: Identifiable, Equatable, Sendable {
    let id: UUID
    let question: String
    var answer: String
    var errorMessage: String?
    var durationSeconds: Double?
    var isStreaming: Bool
    var notice: String?

    init(
        id: UUID = UUID(),
        question: String,
        answer: String = "",
        errorMessage: String? = nil,
        durationSeconds: Double? = nil,
        isStreaming: Bool = true,
        notice: String? = nil
    ) {
        self.id = id
        self.question = question
        self.answer = answer
        self.errorMessage = errorMessage
        self.durationSeconds = durationSeconds
        self.isStreaming = isStreaming
        self.notice = notice
    }
}

struct SkippedEngine: Sendable {
    let engine: AnswerEngine
    let reason: String
}

struct EngineBlock: Sendable {
    let until: Date
    let reason: String

    /// Quota errors wait for the reported reset (15 min if unknown); other failures retry after 2 min.
    init(failureMessage: String, now: Date = Date()) {
        if EngineQuota.isExhausted(failureMessage) {
            until = now.addingTimeInterval(EngineQuota.resetInterval(from: failureMessage) ?? 15 * 60)
            reason = "한도 소진(\(QuickAskViewModel.resetDescription(until: until, now: now)) 뒤 초기화)"
        } else {
            until = now.addingTimeInterval(2 * 60)
            let firstLine = failureMessage.split(separator: "\n").first.map(String.init) ?? failureMessage
            reason = "오류(\(firstLine.prefix(80)))"
        }
    }
}

@MainActor
final class QuickAskViewModel: ObservableObject {
    @Published var inputText = ""
    @Published var exchanges: [QAExchange] = []
    @Published var selectedPreset: ModelPreset
    @Published var isThreadMode = false
    @Published var showFirstRunCoach = false
    @Published var isPinned = false
    @Published var copiedToastVisible = false
    @Published var hotKeyDisplay: String

    private static let seenFirstRunCoachKey = "ppoing.hasCompletedFirstRunCoach"

    private var config: QuickAskConfig
    private let agyClient: AgyClient
    private let geminiClient: GeminiClient
    private let keychainStore: KeychainStore
    private let userDefaults: UserDefaults
    private var activeTask: AgyStreamingTask?
    private var currentConversationID: String?
    private var lastDismissedAt: Date?
    private var promptHistory: [String] = []
    private var historyCursor: Int?
    private var copyToastWorkItem: DispatchWorkItem?
    /// Engines that failed before their first token, skipped until `until` so the next
    /// question goes straight to one that works. Keyed by `engineBlockKey(_:)`.
    private(set) var engineBlocks: [String: EngineBlock] = [:]
    private let cliClient: CLIEngineClient
    private let executableOverrides: [AnswerEngine: String]

    var onPreferredHeightChanged: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenOnboarding: (() -> Void)?
    var onRequestDismiss: (() -> Void)?

    var isStreaming: Bool {
        return exchanges.last?.isStreaming == true
    }

    var isExpanded: Bool {
        return !exchanges.isEmpty || showFirstRunCoach
    }

    var latestAnswerText: String? {
        for item in exchanges.reversed() {
            let trimmed = item.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    init(
        config: QuickAskConfig,
        agyClient: AgyClient = AgyClient(),
        geminiClient: GeminiClient = GeminiClient(),
        cliClient: CLIEngineClient = CLIEngineClient(),
        keychainStore: KeychainStore = KeychainStore(),
        userDefaults: UserDefaults = .standard,
        executableOverrides: [AnswerEngine: String] = [:]
    ) {
        self.config = config.sanitized()
        self.agyClient = agyClient
        self.geminiClient = geminiClient
        self.cliClient = cliClient
        self.executableOverrides = executableOverrides
        self.keychainStore = keychainStore
        self.userDefaults = userDefaults
        self.selectedPreset = self.config.defaultPreset
        self.hotKeyDisplay = self.config.hotKey.displayCombo
    }

    func applyConfig(_ newConfig: QuickAskConfig) {
        let sanitized = newConfig.sanitized()
        let providerChanged = sanitized.provider != config.provider
        config = sanitized
        // 백엔드가 바뀌면 이전 대화가 새 백엔드(예: agy → Gemini)로 전송되지 않도록 초기화
        if providerChanged {
            resetConversation()
        }
        hotKeyDisplay = sanitized.hotKey.displayCombo
        selectedPreset = sanitized.defaultPreset
    }

    func prepareForPresentation(now: Date = Date()) {
        if !isThreadMode, !isPinned, !isStreaming, !exchanges.isEmpty {
            resetConversation()
        }
        lastDismissedAt = nil
    }

    func recordDismissal(now: Date = Date()) {
        lastDismissedAt = now
        if showFirstRunCoach {
            dismissFirstRunCoach()
        }
        if !isThreadMode, !isPinned {
            resetConversation()
        }
    }

    func toggleThreadMode() {
        isThreadMode.toggle()
        if showFirstRunCoach {
            dismissFirstRunCoach()
        }
    }

    func presentFirstRunCoachIfNeeded() {
        guard !userDefaults.bool(forKey: Self.seenFirstRunCoachKey) else {
            return
        }
        showFirstRunCoach = true
        onPreferredHeightChanged?()
    }

    func dismissFirstRunCoach() {
        guard showFirstRunCoach || !userDefaults.bool(forKey: Self.seenFirstRunCoachKey) else {
            return
        }
        showFirstRunCoach = false
        userDefaults.set(true, forKey: Self.seenFirstRunCoachKey)
        onPreferredHeightChanged?()
    }

    func submitCurrentInput() {
        let question = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            return
        }

        cancelActiveStream()
        inputText = ""
        historyCursor = nil
        if promptHistory.last != question {
            promptHistory.append(question)
            if promptHistory.count > 20 {
                promptHistory.removeFirst()
            }
        }

        let previousExchanges = exchanges
        let exchange = QAExchange(question: question, isStreaming: true)
        let exchangeID = exchange.id
        if showFirstRunCoach {
            dismissFirstRunCoach()
        }
        exchanges.append(exchange)
        onPreferredHeightChanged?()

        switch config.provider {
        case .geminiAPI:
            guard let apiKey = keychainStore.loadAPIKey(), !apiKey.isEmpty else {
                failExchange(
                    id: exchangeID,
                    message: "Gemini 무료 API 키가 아직 연결되지 않았습니다. 설정(⌘,) 또는 메뉴 막대에서 30초 만에 키를 연결해 주세요."
                )
                onOpenOnboarding?()
                return
            }
            startGeminiStream(
                apiKey: apiKey,
                question: question,
                previousExchanges: previousExchanges,
                exchangeID: exchangeID
            )

        case .claudeCode, .agyCLI, .codexCLI:
            runEngineChain(
                AnswerEngine.chain(startingWith: config.provider.engine ?? .claudeCode),
                question: question,
                previousExchanges: previousExchanges,
                exchangeID: exchangeID,
                skipped: []
            )
        }
    }

    /// Tries each signed-in CLI in turn until one answers. An engine that fails before its first
    /// token (quota, renamed model, not installed) is skipped for a while.
    private func runEngineChain(
        _ chain: [AnswerEngine],
        question: String,
        previousExchanges: [QAExchange],
        exchangeID: UUID,
        skipped: [SkippedEngine]
    ) {
        guard let engine = chain.first else {
            let lines = skipped.map { "• \($0.engine.displayName): \($0.reason)" }.joined(separator: "\n")
            failExchange(id: exchangeID, message: "지금 답할 수 있는 엔진이 없습니다.\n\(lines)")
            return
        }
        let rest = Array(chain.dropFirst())
        let blockKey = engineBlockKey(engine)
        let next: (SkippedEngine) -> Void = { [weak self] skip in
            self?.runEngineChain(
                rest,
                question: question,
                previousExchanges: previousExchanges,
                exchangeID: exchangeID,
                skipped: skipped + [skip]
            )
        }

        if let block = engineBlocks[blockKey], block.until > Date() {
            next(SkippedEngine(engine: engine, reason: block.reason))
            return
        }
        guard let executablePath = executablePath(for: engine) else {
            next(SkippedEngine(engine: engine, reason: "설치되어 있지 않음"))
            return
        }
        if !skipped.isEmpty, let idx = exchanges.firstIndex(where: { $0.id == exchangeID }) {
            let reasons = skipped.map { "\($0.engine.displayName) \($0.reason)" }.joined(separator: ", ")
            exchanges[idx].notice = "\(reasons) → \(engine.displayName)로 답변"
        }

        let onDelta: @Sendable (String) -> Void = { [weak self] delta in
            Task { @MainActor [weak self] in
                self?.appendDelta(delta, to: exchangeID)
            }
        }
        let onComplete: @Sendable (String, Double?) -> Void = { [weak self] finalText, duration in
            Task { @MainActor [weak self] in
                self?.finishExchange(id: exchangeID, finalText: finalText, duration: duration)
            }
        }
        let onError: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                guard self.isAwaitingFirstToken(exchangeID) else {
                    self.failExchange(id: exchangeID, message: message)
                    return
                }
                let block = EngineBlock(failureMessage: message)
                self.engineBlocks[blockKey] = block
                next(SkippedEngine(engine: engine, reason: block.reason))
            }
        }

        let guidance = config.systemGuidance
        switch engine {
        case .agy:
            let isFollowUp = currentConversationID != nil && !previousExchanges.isEmpty
            let request = AgyRequest(
                prompt: PromptBuilder.build(question: question, systemGuidance: guidance, isFollowUp: isFollowUp),
                modelName: selectedPreset.agyModelName,
                agyPath: executablePath,
                conversationID: isFollowUp ? currentConversationID : nil,
                stripRouterBadge: config.stripRouterBadge
            )
            activeTask = agyClient.startStream(
                request: request,
                onDelta: onDelta,
                onConversationID: { [weak self] conversationID in
                    Task { @MainActor [weak self] in
                        self?.currentConversationID = conversationID
                    }
                },
                onComplete: onComplete,
                onError: onError
            )

        case .claudeCode:
            let request = CLIEngineRequest(
                executablePath: executablePath,
                arguments: [
                    "-p",
                    "--model", selectedPreset.claudeModelName,
                    "--effort", selectedPreset.claudeEffort,
                    "--system-prompt", "\(guidance)\nAnswer directly without running tools or inspecting files.",
                    "--output-format", "stream-json",
                    "--verbose",
                    "--include-partial-messages",
                    "--tools", "",
                    "--strict-mcp-config",
                    "--setting-sources", "",
                    "--no-session-persistence",
                    "--disable-slash-commands",
                ],
                stdinText: PromptBuilder.withHistory(question: question, previousExchanges: previousExchanges),
                parseLine: { ClaudeCodeStreamParser.parseLine($0) }
            )
            activeTask = cliClient.startStream(
                request: request, onDelta: onDelta, onComplete: onComplete, onError: onError)

        case .codex:
            let request = CLIEngineRequest(
                executablePath: executablePath,
                arguments: [
                    "exec", "--json", "--skip-git-repo-check", "--ephemeral",
                    "-s", "read-only",
                    "-c", "model_reasoning_effort=\"\(selectedPreset.codexEffort)\"",
                    "-",
                ],
                stdinText: PromptBuilder.build(
                    question: PromptBuilder.withHistory(question: question, previousExchanges: previousExchanges),
                    systemGuidance: guidance,
                    isFollowUp: false
                ),
                parseLine: { CodexStreamParser.parseLine($0) }
            )
            activeTask = cliClient.startStream(
                request: request, onDelta: onDelta, onComplete: onComplete, onError: onError)
        }
    }

    private func engineBlockKey(_ engine: AnswerEngine) -> String {
        guard engine == .agy else {
            return engine.rawValue
        }
        return "agy:" + EngineQuota.agyGroup(forModel: selectedPreset.agyModelName)
    }

    private func executablePath(for engine: AnswerEngine) -> String? {
        if let override = executableOverrides[engine] {
            return FileManager.default.isExecutableFile(atPath: override) ? override : nil
        }
        if engine == .agy {
            return AgyClient.resolveExecutablePath(configuredPath: config.agyPath)
        }
        return AnswerEngine.resolveExecutable(named: engine.executableName)
    }

    private func startGeminiStream(
        apiKey: String,
        question: String,
        previousExchanges: [QAExchange],
        exchangeID: UUID
    ) {
        var turns: [GeminiTurn] = []
        for item in previousExchanges where item.errorMessage == nil {
            turns.append(GeminiTurn(role: "user", text: item.question))
            let trimmedAnswer = item.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAnswer.isEmpty {
                turns.append(GeminiTurn(role: "model", text: trimmedAnswer))
            }
        }
        turns.append(GeminiTurn(role: "user", text: question))

        let request = GeminiRequest(
            apiKey: apiKey,
            model: geminiModelName,
            systemGuidance: config.systemGuidance,
            turns: turns,
            thinkingBudget: selectedPreset.geminiThinkingBudget
        )
        activeTask = geminiClient.startStream(
            request: request,
            onDelta: { [weak self] delta in
                Task { @MainActor [weak self] in
                    self?.appendDelta(delta, to: exchangeID)
                }
            },
            onComplete: { [weak self] finalText, duration in
                Task { @MainActor [weak self] in
                    self?.finishExchange(id: exchangeID, finalText: finalText, duration: duration)
                }
            },
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.failExchange(id: exchangeID, message: message)
                }
            }
        )
    }

    private var geminiModelName: String {
        return config.geminiModel == GeminiClient.defaultModel
            ? selectedPreset.geminiModelName
            : config.geminiModel
    }

    private func isAwaitingFirstToken(_ exchangeID: UUID) -> Bool {
        guard let last = exchanges.last, last.id == exchangeID else {
            return false
        }
        return last.isStreaming && last.answer.isEmpty
    }

    nonisolated static func resetDescription(until resetAt: Date, now: Date = Date()) -> String {
        let minutes = max(1, Int((resetAt.timeIntervalSince(now) / 60).rounded(.up)))
        if minutes >= 24 * 60 {
            return "약 \(minutes / (24 * 60))일"
        }
        if minutes >= 60 {
            return "약 \(minutes / 60)시간"
        }
        return "\(minutes)분"
    }

    func cancelActiveStream() {
        activeTask?.cancel()
        activeTask = nil
        if let idx = exchanges.indices.last, exchanges[idx].isStreaming {
            exchanges[idx].isStreaming = false
            if exchanges[idx].answer.isEmpty && exchanges[idx].errorMessage == nil {
                exchanges[idx].errorMessage = "응답 생성을 중단했습니다."
            }
        }
    }

    func resetConversation() {
        activeTask?.cancel()
        activeTask = nil
        exchanges.removeAll()
        currentConversationID = nil
        inputText = ""
        historyCursor = nil
        copiedToastVisible = false
        onPreferredHeightChanged?()
    }

    func togglePin() {
        isPinned.toggle()
    }

    func copyLatestAnswer() {
        guard let text = latestAnswerText else {
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        copyToastWorkItem?.cancel()
        copiedToastVisible = true
        let workItem = DispatchWorkItem { [weak self] in
            self?.copiedToastVisible = false
        }
        copyToastWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: workItem)
    }

    func recallPreviousPrompt() {
        guard !promptHistory.isEmpty else {
            return
        }
        if let cursor = historyCursor {
            let next = max(0, cursor - 1)
            historyCursor = next
            inputText = promptHistory[next]
        } else if inputText.isEmpty {
            let lastIdx = promptHistory.count - 1
            historyCursor = lastIdx
            inputText = promptHistory[lastIdx]
        }
    }

    func recallNextPrompt() {
        guard let cursor = historyCursor else {
            return
        }
        if cursor + 1 < promptHistory.count {
            let next = cursor + 1
            historyCursor = next
            inputText = promptHistory[next]
        } else {
            historyCursor = nil
            inputText = ""
        }
    }

    func handleEscape() {
        if isStreaming {
            cancelActiveStream()
            return
        }
        onRequestDismiss?()
    }

    private func appendDelta(_ delta: String, to exchangeID: UUID) {
        guard let idx = exchanges.firstIndex(where: { $0.id == exchangeID }) else {
            return
        }
        exchanges[idx].answer.append(delta)
        onPreferredHeightChanged?()
    }

    private func finishExchange(id exchangeID: UUID, finalText: String, duration: Double?) {
        activeTask = nil
        guard let idx = exchanges.firstIndex(where: { $0.id == exchangeID }) else {
            return
        }
        if !finalText.isEmpty {
            exchanges[idx].answer = finalText
        }
        exchanges[idx].durationSeconds = duration
        exchanges[idx].isStreaming = false
        onPreferredHeightChanged?()
    }

    private func failExchange(id exchangeID: UUID, message: String) {
        activeTask = nil
        guard let idx = exchanges.firstIndex(where: { $0.id == exchangeID }) else {
            return
        }
        exchanges[idx].errorMessage = message
        exchanges[idx].isStreaming = false
        onPreferredHeightChanged?()
    }
}
