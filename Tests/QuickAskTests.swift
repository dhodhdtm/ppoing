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
        print("ALL QuickAskTests PASSED (9/9)")
    }
}
