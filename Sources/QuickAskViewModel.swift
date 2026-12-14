import AppKit
import Foundation

struct QAExchange: Identifiable, Equatable, Sendable {
    let id: UUID
    let question: String
    var answer: String
    var errorMessage: String?
    var durationSeconds: Double?
    var isStreaming: Bool

    init(
        id: UUID = UUID(),
        question: String,
        answer: String = "",
        errorMessage: String? = nil,
        durationSeconds: Double? = nil,
        isStreaming: Bool = true
    ) {
        self.id = id
        self.question = question
        self.answer = answer
        self.errorMessage = errorMessage
        self.durationSeconds = durationSeconds
        self.isStreaming = isStreaming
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
        keychainStore: KeychainStore = KeychainStore(),
        userDefaults: UserDefaults = .standard
    ) {
        self.config = config.sanitized()
        self.agyClient = agyClient
        self.geminiClient = geminiClient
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
            var turns: [GeminiTurn] = []
            for item in previousExchanges where item.errorMessage == nil {
                turns.append(GeminiTurn(role: "user", text: item.question))
                let trimmedAnswer = item.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedAnswer.isEmpty {
                    turns.append(GeminiTurn(role: "model", text: trimmedAnswer))
                }
            }
            turns.append(GeminiTurn(role: "user", text: question))

            let modelName =
                config.geminiModel == GeminiClient.defaultModel
                ? selectedPreset.geminiModelName
                : config.geminiModel
            let request = GeminiRequest(
                apiKey: apiKey,
                model: modelName,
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

        case .agyCLI:
            let isFollowUp = currentConversationID != nil && !previousExchanges.isEmpty
            let prompt = PromptBuilder.build(
                question: question,
                systemGuidance: config.systemGuidance,
                isFollowUp: isFollowUp
            )

            let request = AgyRequest(
                prompt: prompt,
                modelName: selectedPreset.agyModelName,
                agyPath: config.agyPath,
                conversationID: isFollowUp ? currentConversationID : nil,
                stripRouterBadge: config.stripRouterBadge
            )

            activeTask = agyClient.startStream(
                request: request,
                onDelta: { [weak self] delta in
                    Task { @MainActor [weak self] in
                        self?.appendDelta(delta, to: exchangeID)
                    }
                },
                onConversationID: { [weak self] conversationID in
                    Task { @MainActor [weak self] in
                        self?.currentConversationID = conversationID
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
