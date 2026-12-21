import Foundation

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    if actual != expected {
        fputs("FAIL [\(label)]: expected=\(expected), actual=\(actual)\n", stderr)
        exit(1)
    }
}

private func assertTrue(_ condition: Bool, _ label: String) {
    if !condition {
        fputs("FAIL [\(label)]: condition was false\n", stderr)
        exit(1)
    }
}

private func testKeyCodeMap() {
    assertEqual(KeyCodeMap.normalizedLabel("?"), "/", "Slash alias")
    assertEqual(KeyCodeMap.normalizedLabel("space"), "Space", "Space normalization")
    assertEqual(
        KeyCodeMap.displayCombo(modifiers: [.command, .option], key: "/"),
        "⌥⌘/",
        "Modifier canonical order"
    )
    assertTrue(KeyCodeMap.keyCode(for: "/") != nil, "Slash keyCode exists")
    assertTrue(KeyCodeMap.keyCode(for: "space") != nil, "Space keyCode exists")
    print("PASS: testKeyCodeMap")
}

private func testConfigSanitizationAndRoundTrip() throws {
    let invalid = QuickAskConfig(
        version: 99,
        hotKey: HotKeySpec(key: "invalid-key", modifiers: []),
        defaultPreset: .fast,
        agyPath: "   ",
        autoResetSeconds: 5,
        systemGuidance: "  ",
        stripRouterBadge: true
    ).sanitized()

    assertEqual(invalid.version, QuickAskConfig.currentVersion, "Version clamped")
    assertEqual(invalid.hotKey, .defaultSpec, "Invalid hotkey falls back to default ⌥Space")
    assertEqual(invalid.hotKey.displayCombo, "⌥Space", "Default hotkey is ⌥Space")
    assertEqual(invalid.defaultPreset, .fast, "Preset is locked to Gemini 4 Carbon (Low)")
    assertEqual(invalid.agyPath, "/opt/homebrew/bin/agy", "Empty agyPath fallback")
    assertEqual(invalid.autoResetSeconds, 30, "Min autoResetSeconds clamped")
    assertEqual(invalid.systemGuidance, QuickAskConfig.defaultSystemGuidance, "Guidance fallback")

    var legacyGuidanceCfg = QuickAskConfig.defaultConfig()
    legacyGuidanceCfg.systemGuidance = QuickAskConfig.legacyDefaultSystemGuidance
    assertEqual(
        legacyGuidanceCfg.sanitized().systemGuidance,
        QuickAskConfig.defaultSystemGuidance,
        "Legacy default guidance auto-upgrades to Adaptive 3-Beat harness"
    )

    var customGuidanceCfg = QuickAskConfig.defaultConfig()
    customGuidanceCfg.systemGuidance = "나만의 커스텀 지침"
    assertEqual(
        customGuidanceCfg.sanitized().systemGuidance,
        "나만의 커스텀 지침",
        "Custom user guidance is preserved"
    )

    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fileURL = tmpDir.appendingPathComponent("quickask.json")
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let store = QuickAskConfigStore(fileURL: fileURL)
    var custom = QuickAskConfig.defaultConfig()
    custom.hotKey = HotKeySpec(key: "space", modifiers: [.option, .shift])
    custom.defaultPreset = .standard
    try store.save(custom)

    let reloaded = store.load()
    assertEqual(reloaded.hotKey.displayCombo, "⌥⇧Space", "Reloaded custom hotkey")
    assertEqual(reloaded.defaultPreset, .standard, "Preserves user-selected preset")
    assertEqual(reloaded.provider, .geminiAPI, "Default new config uses geminiAPI")

    // Legacy v1 JSON without `provider` key must default to agyCLI for seamless migration.
    let legacyJSON = """
        {"version":1,"hotKey":{"key":"Space","modifiers":["option"]},"defaultPreset":"standard","agyPath":"/opt/homebrew/bin/agy","autoResetSeconds":180,"systemGuidance":"요약","stripRouterBadge":true}
        """
    let legacyData = Data(legacyJSON.utf8)
    let decodedLegacy = try JSONDecoder().decode(QuickAskConfig.self, from: legacyData).sanitized()
    assertEqual(decodedLegacy.provider, .agyCLI, "Legacy JSON migrates to agyCLI")
    assertEqual(decodedLegacy.geminiModel, GeminiClient.defaultModel, "Legacy JSON gets default Gemini model")
    print("PASS: testConfigSanitizationAndRoundTrip")
}

private func testAgyStreamParser() {
    let initLine = "{\"event\":\"init\",\"conversation_id\":\"conv-123\"}"
    assertEqual(AgyStreamParser.parseLine(initLine), .initialized(conversationID: "conv-123"), "Init event")

    let deltaLine =
        "{\"event\":\"step_update\",\"step_update\":{\"conversation_id\":\"conv-123\",\"step_type\":\"agent_response\",\"text_delta\":\"안녕\"}}"
    assertEqual(
        AgyStreamParser.parseLine(deltaLine),
        .textDelta("안녕", conversationID: "conv-123"),
        "Agent delta event"
    )

    let userStep =
        "{\"event\":\"step_update\",\"step_update\":{\"conversation_id\":\"conv-123\",\"step_type\":\"user_input\"}}"
    assertEqual(AgyStreamParser.parseLine(userStep), .ignored, "Non-agent step ignored")

    let resultLine =
        "{\"event\":\"result\",\"result\":{\"conversation_id\":\"conv-123\",\"status\":\"SUCCESS\",\"response\":\"최종 답\",\"duration_seconds\":2.5}}"
    assertEqual(
        AgyStreamParser.parseLine(resultLine),
        .completed(response: "최종 답", conversationID: "conv-123", durationSeconds: 2.5),
        "Success result event"
    )

    let errorLine =
        "{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"invalid model\"}}"
    assertEqual(AgyStreamParser.parseLine(errorLine), .failed(message: "invalid model"), "Error result event")
    print("PASS: testAgyStreamParser")
}

private func testResponseBadgeFilter() {
    var filter = ResponseBadgeFilter(enabled: true)
    let chunks = [
        "[추론 수",
        "준: `low` · 사유: 기본]",
        "\n\n- **훅**은 자동",
        " 방아쇠입니다.",
    ]
    var collected = ""
    for chunk in chunks {
        collected.append(filter.append(chunk))
    }
    collected.append(filter.finish())
    assertEqual(collected, "- **훅**은 자동 방아쇠입니다.", "Strips split router badge line")

    var normalFilter = ResponseBadgeFilter(enabled: true)
    let normal1 = normalFilter.append("일반 답변입니다.")
    let normal2 = normalFilter.append(" 이어서 설명합니다.")
    let normalEnd = normalFilter.finish()
    assertEqual(normal1 + normal2 + normalEnd, "일반 답변입니다. 이어서 설명합니다.", "Keeps normal text untouched")

    let financeCleaned = ResponseBadgeFilter.cleanFullResponse(
        "> [Finance] 적용 추론 수준: low\n\n계좌 요약입니다.",
        enabled: true
    )
    assertEqual(financeCleaned, "계좌 요약입니다.", "Strips finance badge")
    print("PASS: testResponseBadgeFilter")
}

private func testPromptAndArgumentsBuilder() {
    let first = PromptBuilder.build(question: "훅이 뭐야?", systemGuidance: "3줄 요약", isFollowUp: false)
    assertTrue(first.contains("3줄 요약"), "First turn includes guidance")
    assertTrue(first.contains("훅이 뭐야?"), "First turn includes question")

    let followUp = PromptBuilder.build(question: "비유 하나만 더", systemGuidance: "3줄 요약", isFollowUp: true)
    assertEqual(followUp, "비유 하나만 더", "Follow-up omits repeated guidance")

    let request = AgyRequest(
        prompt: followUp,
        modelName: ModelPreset.standard.agyModelName,
        agyPath: "/opt/homebrew/bin/agy",
        conversationID: "conv-999",
        stripRouterBadge: true
    )
    let args = AgyClient.buildArguments(for: request)
    assertTrue(args.contains("{\"useG1Credits\":false}"), "Enforces useG1Credits=false")
    assertTrue(args.contains("--disable-slash-commands"), "Disables slash commands")
    assertTrue(args.contains("--conversation"), "Passes conversation ID on follow-up")
    assertTrue(args.contains("conv-999"), "Includes conversation ID value")
    assertTrue(args.contains("--print=비유 하나만 더"), "Attaches prompt directly to --print=")
    print("PASS: testPromptAndArgumentsBuilder")
}

private func testGeminiSSEParserAndPayload() throws {
    let deltaLine = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"훅은 \"},{\"text\":\"자동 방아쇠입니다.\"}]}}]}"
    assertEqual(
        GeminiSSEParser.parseDataLine(deltaLine),
        .textDelta("훅은 자동 방아쇠입니다."),
        "Parses Gemini SSE text delta"
    )
    assertEqual(GeminiSSEParser.parseDataLine("data: [DONE]"), .ignored, "Ignores DONE sentinel")
    assertEqual(GeminiSSEParser.parseDataLine("event: message"), .ignored, "Ignores non-data SSE line")

    let errorLine = "data: {\"error\":{\"message\":\"API key not valid.\"}}"
    assertEqual(
        GeminiSSEParser.parseDataLine(errorLine),
        .error("API key not valid."),
        "Parses Gemini SSE error payload"
    )

    let request = GeminiRequest(
        apiKey: "test-key",
        model: "gemini-2.5-flash",
        systemGuidance: "3줄 요약",
        turns: [
            GeminiTurn(role: "user", text: "훅이 뭐야?"),
            GeminiTurn(role: "model", text: "자동 방아쇠입니다."),
            GeminiTurn(role: "user", text: "예시 하나만"),
        ]
    )
    let bodyData = try GeminiClient.buildRequestBody(for: request)
    let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
    let contents = json?["contents"] as? [[String: Any]]
    assertEqual(contents?.count ?? 0, 3, "Includes full multi-turn conversation history")
    assertTrue(json?["system_instruction"] != nil, "Includes system_instruction when guidance is set")

    let genConfig = json?["generationConfig"] as? [String: Any]
    let thinkingConfig = genConfig?["thinkingConfig"] as? [String: Any]
    assertEqual(thinkingConfig?["thinkingBudget"] as? Int, 0, "Disables thinking budget on Gemini 2.5 Flash")

    let legacyModelReq = GeminiRequest(
        apiKey: "test-key",
        model: "gemini-2.0-flash",
        systemGuidance: "",
        turns: [GeminiTurn(role: "user", text: "hi")]
    )
    let legacyBody = try GeminiClient.buildRequestBody(for: legacyModelReq)
    let legacyJson = try JSONSerialization.jsonObject(with: legacyBody) as? [String: Any]
    assertTrue(legacyJson?["generationConfig"] == nil, "Omits thinkingConfig for non-2.5-flash models")

    let streamURL = GeminiClient.buildEndpointURL(model: "gemini-2.5-flash", streaming: true)
    assertEqual(
        streamURL?.absoluteString,
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse",
        "Builds Gemini SSE endpoint URL"
    )

    let rateLimitMsg = GeminiSSEParser.extractErrorMessage(
        from: Data("{\"error\":{\"message\":\"Quota exceeded\"}}".utf8),
        statusCode: 429
    )
    assertTrue(rateLimitMsg.contains("한도"), "Maps HTTP 429 to friendly rate-limit message")

    let invalidKeyMsg = GeminiSSEParser.extractErrorMessage(
        from: Data("{\"error\":{\"message\":\"API key not valid. Please pass a valid API key.\"}}".utf8),
        statusCode: 400
    )
    assertTrue(invalidKeyMsg.contains("유효하지 않습니다"), "Maps invalid API key to friendly Korean message")

    let offlineMsg = GeminiSSEParser.friendlyNetworkErrorMessage(URLError(.notConnectedToInternet))
    assertTrue(offlineMsg.contains("인터넷에 연결되어 있지 않습니다"), "Maps offline URLError cleanly")

    let timeoutMsg = GeminiSSEParser.friendlyNetworkErrorMessage(URLError(.timedOut))
    assertTrue(timeoutMsg.contains("시간이 초과"), "Maps timeout URLError cleanly")
    print("PASS: testGeminiSSEParserAndPayload")
}

@MainActor
private func testProviderSwitchResetsConversation() {
    let base = QuickAskConfig(
        version: 1,
        provider: .agyCLI,
        hotKey: HotKeySpec(key: "space", modifiers: [.option]),
        defaultPreset: .fast,
        agyPath: "/usr/local/bin/agy",
        autoResetSeconds: 300,
        systemGuidance: "",
        stripRouterBadge: true
    )
    let viewModel = QuickAskViewModel(config: base)
    viewModel.exchanges = [QAExchange(question: "q", answer: "a", isStreaming: false)]

    viewModel.applyConfig(base)
    assertEqual(viewModel.exchanges.count, 1, "Same provider keeps conversation")

    var switched = base
    switched.provider = .geminiAPI
    viewModel.applyConfig(switched)
    assertTrue(viewModel.exchanges.isEmpty, "Provider switch clears conversation")
    print("PASS: testProviderSwitchResetsConversation")
}

@MainActor
private func testThreadModeDismissalBehavior() {
    let viewModel = QuickAskViewModel(config: .defaultConfig())
    assertEqual(viewModel.isThreadMode, false, "Defaults to ephemeral one-shot mode")

    viewModel.exchanges = [QAExchange(question: "q1", answer: "a1", isStreaming: false)]
    viewModel.recordDismissal()
    assertTrue(viewModel.exchanges.isEmpty, "Ephemeral mode clears conversation immediately on dismiss")

    viewModel.toggleThreadMode()
    assertEqual(viewModel.isThreadMode, true, "Thread mode toggles on")
    viewModel.exchanges = [QAExchange(question: "q2", answer: "a2", isStreaming: false)]
    viewModel.recordDismissal()
    viewModel.prepareForPresentation()
    assertEqual(viewModel.exchanges.count, 1, "Thread mode preserves conversation across dismiss and reopen")
    print("PASS: testThreadModeDismissalBehavior")
}

@MainActor
private func testOneTimeFirstRunCoachPersistence() {
    let suiteName = "com.local.Ppoing.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let vm1 = QuickAskViewModel(config: .defaultConfig(), userDefaults: defaults)
    assertEqual(vm1.showFirstRunCoach, false, "First-run coach starts hidden")
    vm1.presentFirstRunCoachIfNeeded()
    assertEqual(vm1.showFirstRunCoach, true, "First-run coach appears on first launch")

    vm1.dismissFirstRunCoach()
    assertEqual(vm1.showFirstRunCoach, false, "First-run coach hides on dismiss")

    let vm2 = QuickAskViewModel(config: .defaultConfig(), userDefaults: defaults)
    vm2.presentFirstRunCoachIfNeeded()
    assertEqual(vm2.showFirstRunCoach, false, "First-run coach never shows again after first dismissal")
    print("PASS: testOneTimeFirstRunCoachPersistence")
}

private let agyQuotaMessage =
    "Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 73h51m19s."

private func testEngineQuotaDetection() {
    assertTrue(EngineQuota.isExhausted(agyQuotaMessage), "Detects AGY individual quota error")
    assertTrue(EngineQuota.isExhausted("RESOURCE_EXHAUSTED (code 429): x"), "Detects RESOURCE_EXHAUSTED")
    assertTrue(EngineQuota.isExhausted("Claude AI usage limit reached|1797829200"), "Detects Claude usage limit")
    assertTrue(!EngineQuota.isExhausted("invalid model selection"), "Ignores unrelated errors")
    assertEqual(EngineQuota.resetInterval(from: agyQuotaMessage), 73 * 3_600 + 51 * 60 + 19, "Parses hms reset")
    assertEqual(EngineQuota.resetInterval(from: "Resets in 2d4h."), 2 * 86_400 + 4 * 3_600, "Parses day reset")
    assertTrue(EngineQuota.resetInterval(from: "quota reached") == nil, "No reset hint → nil")
    assertEqual(EngineQuota.agyGroup(forModel: "Gemini Carbon (Low)"), "gemini", "Gemini group from name")
    assertEqual(EngineQuota.agyGroup(forModel: "gemini-4-carbon-low"), "gemini", "Gemini group from ID")
    assertEqual(EngineQuota.agyGroup(forModel: "claude-sonnet-5-5-medium"), "claude", "Claude group from ID")
    for preset in ModelPreset.allCases {
        assertTrue(!preset.agyModelName.contains(" "), "Preset \(preset) uses a stable agy model ID")
    }
    assertEqual(AnswerEngine.chain(startingWith: .agy), [.agy, .claudeCode, .codex], "AGY-first chain")
    assertEqual(AnswerEngine.chain(startingWith: .codex), [.codex, .claudeCode, .agy], "Codex-first chain")

    let now = Date()
    assertEqual(
        QuickAskViewModel.resetDescription(until: now.addingTimeInterval(73 * 3_600 + 51 * 60), now: now),
        "약 3일",
        "Describes multi-day reset"
    )
    let otherBlock = EngineBlock(failureMessage: "invalid model selection\nAvailable models:", now: now)
    assertEqual(otherBlock.until, now.addingTimeInterval(120), "Non-quota failure retries after 2 min")
    assertTrue(otherBlock.reason.contains("invalid model selection"), "Keeps first error line")
    print("PASS: testEngineQuotaDetection")
}

private func testCLIStreamParsers() {
    let delta =
        "{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"안녕\"}}}"
    assertEqual(ClaudeCodeStreamParser.parseLine(delta), .textDelta("안녕"), "Claude text delta")
    let ok = "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"Hello!\"}"
    assertEqual(ClaudeCodeStreamParser.parseLine(ok), .completed("Hello!"), "Claude success result")
    let limit =
        "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"result\":\"Claude AI usage limit reached\"}"
    assertEqual(
        ClaudeCodeStreamParser.parseLine(limit), .failed("Claude AI usage limit reached"), "Claude error result")
    assertEqual(
        ClaudeCodeStreamParser.parseLine("{\"type\":\"system\",\"subtype\":\"init\"}"), .ignored, "Claude system")

    let message =
        "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_0\",\"type\":\"agent_message\",\"text\":\"hi\"}}"
    assertEqual(CodexStreamParser.parseLine(message), .textDelta("hi"), "Codex agent message")
    assertEqual(CodexStreamParser.parseLine("{\"type\":\"turn.completed\",\"usage\":{}}"), .completed(""), "Codex done")
    assertEqual(
        CodexStreamParser.parseLine("{\"type\":\"turn.failed\",\"error\":{\"message\":\"usage limit\"}}"),
        .failed("usage limit"),
        "Codex turn failure"
    )

    let history = PromptBuilder.withHistory(
        question: "예시는?",
        previousExchanges: [
            QAExchange(question: "훅이 뭐야?", answer: "자동 방아쇠", isStreaming: false),
            QAExchange(question: "실패", errorMessage: "x", isStreaming: false),
        ]
    )
    assertTrue(history.contains("Q: 훅이 뭐야?\nA: 자동 방아쇠"), "Inlines earlier answered turns")
    assertTrue(!history.contains("실패"), "Skips failed turns")
    assertEqual(PromptBuilder.withHistory(question: " 질문 ", previousExchanges: []), "질문", "No history → bare question")
    print("PASS: testCLIStreamParsers")
}

private func testRetiredGeminiModelMigration() {
    for preset in ModelPreset.allCases {
        assertTrue(
            !GeminiClient.retiredModels.contains(preset.geminiModelName),
            "Preset \(preset) avoids shut-down Gemini models"
        )
    }
    var config = QuickAskConfig.defaultConfig()
    config.geminiModel = "gemini-2.5-flash"
    assertEqual(config.sanitized().geminiModel, GeminiClient.defaultModel, "Migrates retired 2.5 Flash")
    config.geminiModel = "gemini-2.5-pro"
    assertEqual(config.sanitized().geminiModel, GeminiClient.defaultModel, "Migrates retired 2.5 Pro")
    config.geminiModel = "gemini-3.8-flash"
    assertEqual(config.sanitized().geminiModel, "gemini-3.8-flash", "Keeps a custom live model")
    print("PASS: testRetiredGeminiModelMigration")
}

@MainActor
private func spinMainRunLoop(until condition: () -> Bool, timeout: TimeInterval = 15) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}

private func writeScript(_ url: URL, _ body: String) throws {
    try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

@MainActor
private func testEngineFallbackChain() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ppoing-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let agyLog = dir.appendingPathComponent("agy.log")
    let claudeLog = dir.appendingPathComponent("claude.log")
    let claudeStdin = dir.appendingPathComponent("claude.stdin")
    let fakeAgy = dir.appendingPathComponent("agy")
    let fakeClaude = dir.appendingPathComponent("claude")
    let failingClaude = dir.appendingPathComponent("claude-limit")
    try writeScript(
        fakeAgy,
        """
        echo launched >> '\(agyLog.path)'
        echo '{"event":"init","conversation_id":"c1"}'
        echo '{"event":"result","result":{"conversation_id":"c1","status":"ERROR","response":"","error":"\(agyQuotaMessage)"}}'
        exit 3
        """)
    try writeScript(
        fakeClaude,
        """
        echo "$@" >> '\(claudeLog.path)'
        cat > '\(claudeStdin.path)'
        echo '{"type":"system","subtype":"init"}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"안"}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"녕"}}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"안녕"}'
        """)
    try writeScript(
        failingClaude,
        """
        cat > /dev/null
        echo '{"type":"result","subtype":"success","is_error":true,"result":"Claude AI usage limit reached"}'
        exit 1
        """)
    func lines(_ url: URL) -> [String] {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    let suiteName = "com.local.Ppoing.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    var config = QuickAskConfig.defaultConfig()
    config.provider = .agyCLI
    config.systemGuidance = "테스트 지침"
    let keychain = KeychainStore(service: "com.local.Ppoing.test.\(UUID().uuidString)")
    let missing = dir.appendingPathComponent("not-installed").path

    let viewModel = QuickAskViewModel(
        config: config,
        keychainStore: keychain,
        userDefaults: defaults,
        executableOverrides: [.agy: fakeAgy.path, .claudeCode: fakeClaude.path, .codex: missing]
    )
    viewModel.isThreadMode = true
    viewModel.inputText = "첫 질문"
    viewModel.submitCurrentInput()
    assertTrue(spinMainRunLoop(until: { !viewModel.isStreaming }), "First question finishes")
    let first = viewModel.exchanges[0]
    assertEqual(first.answer, "안녕", "Claude Code answers after AGY quota")
    assertTrue(first.errorMessage == nil, "No error after fallback")
    let notice = first.notice ?? ""
    assertTrue(notice.contains("AGY 한도 소진") && notice.contains("Claude Code로 답변"), "Explains the fallback")
    assertEqual(lines(agyLog).count, 1, "Tried AGY once")
    let args = lines(claudeLog).first ?? ""
    assertTrue(args.contains("--model sonnet") && args.contains("--effort low"), "Fast preset → Sonnet low")
    assertTrue(args.contains("--system-prompt 테스트 지침"), "Passes Ppoing guidance as system prompt")

    viewModel.inputText = "꼬리 질문"
    viewModel.submitCurrentInput()
    assertTrue(spinMainRunLoop(until: { !viewModel.isStreaming }), "Follow-up finishes")
    assertEqual(lines(agyLog).count, 1, "Skips AGY while its quota is exhausted")
    assertEqual(lines(claudeLog).filter { $0.hasPrefix("-p ") }.count, 2, "Goes straight to Claude Code")
    let stdin = (try? String(contentsOf: claudeStdin, encoding: .utf8)) ?? ""
    assertTrue(stdin.contains("Q: 첫 질문\nA: 안녕") && stdin.hasSuffix("꼬리 질문"), "Follow-up carries history")

    let allFail = QuickAskViewModel(
        config: config,
        keychainStore: keychain,
        userDefaults: defaults,
        executableOverrides: [.agy: fakeAgy.path, .claudeCode: failingClaude.path, .codex: missing]
    )
    allFail.inputText = "질문"
    allFail.submitCurrentInput()
    assertTrue(spinMainRunLoop(until: { !allFail.isStreaming }), "All-fail question finishes")
    let error = allFail.exchanges[0].errorMessage ?? ""
    assertTrue(error.contains("AGY: 한도 소진"), "Lists AGY quota")
    assertTrue(error.contains("Claude Code: 한도 소진"), "Lists Claude Code quota")
    assertTrue(error.contains("Codex: 설치되어 있지 않음"), "Lists missing Codex")
    print("PASS: testEngineFallbackChain")
}

@main
enum QuickAskTestRunner {
    @MainActor
    static func main() throws {
        testKeyCodeMap()
        try testConfigSanitizationAndRoundTrip()
        testAgyStreamParser()
        testResponseBadgeFilter()
        testPromptAndArgumentsBuilder()
        try testGeminiSSEParserAndPayload()
        testProviderSwitchResetsConversation()
        testThreadModeDismissalBehavior()
        testOneTimeFirstRunCoachPersistence()
        testEngineQuotaDetection()
        testCLIStreamParsers()
        testRetiredGeminiModelMigration()
        try testEngineFallbackChain()
        print("ALL QuickAskTests PASSED (13/13)")
    }
}
