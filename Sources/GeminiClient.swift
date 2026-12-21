import Foundation

struct GeminiTurn: Equatable, Sendable {
    let role: String
    let text: String
}

struct GeminiRequest: Sendable {
    let apiKey: String
    let model: String
    let systemGuidance: String
    let turns: [GeminiTurn]
    let thinkingBudget: Int?

    init(
        apiKey: String,
        model: String,
        systemGuidance: String,
        turns: [GeminiTurn],
        thinkingBudget: Int? = 0
    ) {
        self.apiKey = apiKey
        self.model = model
        self.systemGuidance = systemGuidance
        self.turns = turns
        self.thinkingBudget = thinkingBudget
    }
}

enum GeminiSSEEvent: Equatable, Sendable {
    case textDelta(String)
    case error(String)
    case ignored
}

enum GeminiSSEParser {
    static func parseDataLine(_ rawLine: String) -> GeminiSSEEvent {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else {
            return .ignored
        }
        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != "[DONE]", let data = payload.data(using: .utf8) else {
            return .ignored
        }
        return parseJSONData(data)
    }

    static func parseJSONData(_ data: Data) -> GeminiSSEEvent {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .ignored
        }
        if let errorObj = json["error"] as? [String: Any],
            let message = errorObj["message"] as? String,
            !message.isEmpty
        {
            return .error(message)
        }
        guard let candidates = json["candidates"] as? [[String: Any]],
            let first = candidates.first,
            let content = first["content"] as? [String: Any],
            let parts = content["parts"] as? [[String: Any]]
        else {
            return .ignored
        }

        var combined = ""
        for part in parts {
            if let text = part["text"] as? String {
                combined.append(text)
            }
        }
        return combined.isEmpty ? .ignored : .textDelta(combined)
    }

    static func extractErrorMessage(from data: Data, statusCode: Int) -> String {
        if case .error(let message) = parseJSONData(data) {
            return friendlyErrorMessage(raw: message, statusCode: statusCode)
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        {
            return friendlyErrorMessage(raw: raw, statusCode: statusCode)
        }
        return "Gemini API 요청 실패 (HTTP \(statusCode))"
    }

    private static func friendlyErrorMessage(raw: String, statusCode: Int) -> String {
        if statusCode == 400 || statusCode == 401 || statusCode == 403 {
            if raw.localizedCaseInsensitiveContains("API_KEY_INVALID")
                || raw.localizedCaseInsensitiveContains("API key not valid")
            {
                return "Gemini API 키가 유효하지 않습니다. 설정(⌘,)에서 키를 다시 확인해 주세요."
            }
        }
        if statusCode == 429 {
            return "무료 API 호출 한도에 잠시 도달했습니다. 잠시 후 다시 시도해 주세요."
        }
        return "Gemini API 오류 (\(statusCode)): \(raw)"
    }

    static func friendlyNetworkErrorMessage(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed:
                return "인터넷에 연결되어 있지 않습니다. 네트워크 연결을 확인해 주세요."
            case .timedOut:
                return "응답 시간이 초과되었습니다. 잠시 후 다시 시도해 주세요."
            case .networkConnectionLost:
                return "응답 도중 네트워크 연결이 끊겼습니다. 다시 시도해 주세요."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "Gemini 서버에 연결할 수 없습니다. 네트워크나 방화벽 설정을 확인해 주세요."
            default:
                break
            }
        }
        return "네트워크 오류: \(error.localizedDescription)"
    }
}

final class GeminiClient: @unchecked Sendable {
    static let defaultModel = "gemini-3.1-flash-lite"
    /// Shut down on the Gemini API on 2026-12-01; saved configs pointing at these are migrated to `defaultModel`.
    static let retiredModels: Set<String> = ["gemini-2.5-flash", "gemini-2.5-pro"]
    static let studioAPIKeyURL = URL(string: "https://aistudio.google.com/apikey")!

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    static func buildEndpointURL(model: String, streaming: Bool) -> URL? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeModel = trimmed.isEmpty ? defaultModel : trimmed
        let encoded = safeModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? defaultModel
        let action = streaming ? "streamGenerateContent?alt=sse" : "generateContent"
        return URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):\(action)")
    }

    static func buildRequestBody(for request: GeminiRequest) throws -> Data {
        let contents: [[String: Any]] = request.turns.map { turn in
            [
                "role": turn.role,
                "parts": [["text": turn.text]],
            ]
        }
        var payload: [String: Any] = [
            "contents": contents
        ]
        let guidance = request.systemGuidance.trimmingCharacters(in: .whitespacesAndNewlines)
        if !guidance.isEmpty {
            payload["system_instruction"] = [
                "parts": [["text": guidance]]
            ]
        }
        // Apply thinking budget on Gemini 2.5 Flash models (0 = instant ~0.4s TTFT).
        let lowerModel = request.model.lowercased()
        if lowerModel.contains("2.5-flash"), let budget = request.thinkingBudget {
            payload["generationConfig"] = [
                "thinkingConfig": [
                    "thinkingBudget": budget
                ]
            ]
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    func startStream(
        request: GeminiRequest,
        onDelta: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable (String, Double?) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) -> AgyStreamingTask {
        let running = RunningGeminiTask(
            session: session,
            request: request,
            onDelta: onDelta,
            onComplete: onComplete,
            onError: onError
        )
        running.start()
        return running
    }

    func testConnection(apiKey: String, model: String = GeminiClient.defaultModel) async -> Result<String, Error> {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return .failure(
                NSError(
                    domain: "QuickAsk.Gemini",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "API 키를 먼저 입력해 주세요."]
                )
            )
        }
        guard let url = Self.buildEndpointURL(model: model, streaming: false) else {
            return .failure(
                NSError(
                    domain: "QuickAsk.Gemini",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "잘못된 Gemini 모델 이름입니다."]
                )
            )
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 15
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(trimmedKey, forHTTPHeaderField: "x-goog-api-key")

        let probe = GeminiRequest(
            apiKey: trimmedKey,
            model: model,
            systemGuidance: "",
            turns: [GeminiTurn(role: "user", text: "OK 한 단어만 답해줘.")]
        )

        do {
            urlRequest.httpBody = try Self.buildRequestBody(for: probe)
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                return .failure(
                    NSError(
                        domain: "QuickAsk.Gemini",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "응답 형식을 확인할 수 없습니다."]
                    )
                )
            }
            guard (200..<300).contains(http.statusCode) else {
                let message = GeminiSSEParser.extractErrorMessage(from: data, statusCode: http.statusCode)
                return .failure(
                    NSError(
                        domain: "QuickAsk.Gemini",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: message]
                    )
                )
            }
            return .success("연결 확인 완료 (\(model))")
        } catch {
            return .failure(
                NSError(
                    domain: "QuickAsk.Gemini",
                    code: -4,
                    userInfo: [NSLocalizedDescriptionKey: GeminiSSEParser.friendlyNetworkErrorMessage(error)]
                )
            )
        }
    }
}

private final class RunningGeminiTask: AgyStreamingTask, @unchecked Sendable {
    private let session: URLSession
    private let request: GeminiRequest
    private let onDelta: @Sendable (String) -> Void
    private let onComplete: @Sendable (String, Double?) -> Void
    private let onError: @Sendable (String) -> Void

    private let lock = NSLock()
    private var asyncTask: Task<Void, Never>?
    private var cancelled = false

    init(
        session: URLSession,
        request: GeminiRequest,
        onDelta: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable (String, Double?) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.session = session
        self.request = request
        self.onDelta = onDelta
        self.onComplete = onComplete
        self.onError = onError
    }

    func start() {
        let task = Task<Void, Never> { [weak self] in
            guard let self else {
                return
            }
            await self.run()
        }
        lock.lock()
        asyncTask = task
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            task.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = asyncTask
        lock.unlock()
        task?.cancel()
    }

    private func isCancelled() -> Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value || Task.isCancelled
    }

    private func run() async {
        let startedAt = Date()
        guard let url = GeminiClient.buildEndpointURL(model: request.model, streaming: true) else {
            onError("잘못된 Gemini 모델 이름입니다: \(request.model)")
            return
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 45
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(request.apiKey, forHTTPHeaderField: "x-goog-api-key")

        do {
            urlRequest.httpBody = try GeminiClient.buildRequestBody(for: request)
        } catch {
            onError("요청 생성에 실패했습니다: \(error.localizedDescription)")
            return
        }

        do {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            guard !isCancelled() else {
                return
            }
            guard let http = response as? HTTPURLResponse else {
                onError("Gemini 서버 응답을 해석할 수 없습니다.")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                var errorData = Data()
                for try await byte in bytes {
                    errorData.append(byte)
                    if errorData.count > 16_384 {
                        break
                    }
                }
                guard !isCancelled() else {
                    return
                }
                let message = GeminiSSEParser.extractErrorMessage(from: errorData, statusCode: http.statusCode)
                onError(message)
                return
            }

            var accumulated = ""
            for try await line in bytes.lines {
                guard !isCancelled() else {
                    return
                }
                switch GeminiSSEParser.parseDataLine(line) {
                case .textDelta(let delta):
                    accumulated.append(delta)
                    onDelta(delta)
                case .error(let message):
                    onError(message)
                    return
                case .ignored:
                    break
                }
            }

            guard !isCancelled() else {
                return
            }
            let finalText = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
            if finalText.isEmpty {
                onError("Gemini로부터 빈 응답을 받았습니다.")
            } else {
                let elapsed = Date().timeIntervalSince(startedAt)
                onComplete(finalText, elapsed)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !isCancelled() else {
                return
            }
            onError(GeminiSSEParser.friendlyNetworkErrorMessage(error))
        }
    }
}
