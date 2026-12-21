import Foundation

/// Locally signed-in CLIs Ppoing can answer through. Each one bills its own subscription,
/// so when one runs out of quota the next can still answer — no API keys, no Keychain.
enum AnswerEngine: String, CaseIterable, Sendable {
    case claudeCode
    case agy
    case codex

    /// Order tried after the primary engine fails before its first token
    /// (fastest first: Claude Code ~1.4s, AGY ~6s, Codex ~8s to first text on 2026-12-21).
    static let fallbackOrder: [AnswerEngine] = [.claudeCode, .agy, .codex]

    static func chain(startingWith primary: AnswerEngine) -> [AnswerEngine] {
        return [primary] + fallbackOrder.filter { $0 != primary }
    }

    var displayName: String {
        switch self {
        case .claudeCode:
            return "Claude Code"
        case .agy:
            return "AGY"
        case .codex:
            return "Codex"
        }
    }

    var executableName: String {
        switch self {
        case .claudeCode:
            return "claude"
        case .agy:
            return "agy"
        case .codex:
            return "codex"
        }
    }

    static func resolveExecutable(named name: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/.local/bin/\(name)",
            "\(home)/.claude/local/\(name)",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Recognizes account-quota errors across engines, e.g. AGY
/// `Individual quota reached. ... Resets in 73h51m19s.` or Claude Code `usage limit reached`.
enum EngineQuota {
    static func isExhausted(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("quota reached")
            || lower.contains("quota exceeded")
            || lower.contains("resource_exhausted")
            || lower.contains("usage limit")
            || lower.contains("hit your limit")
            || lower.contains("rate limit")
    }

    /// Seconds until reset parsed from `Resets in 2d3h4m5s`, or nil when absent.
    static func resetInterval(from message: String) -> TimeInterval? {
        guard let range = message.range(of: "Resets in ", options: .caseInsensitive) else {
            return nil
        }
        let units: [Character: TimeInterval] = ["d": 86_400, "h": 3_600, "m": 60, "s": 1]
        var total: TimeInterval = 0
        var digits = ""
        var matched = false
        for ch in message[range.upperBound...] {
            if ch.isNumber {
                digits.append(ch)
            } else if let unit = units[ch], let value = Double(digits) {
                total += value * unit
                digits = ""
                matched = true
            } else {
                break
            }
        }
        return matched ? total : nil
    }

    /// AGY meters quota per model family ("Gemini Models" vs "Claude and GPT models").
    /// Accepts IDs (`gemini-4-carbon-low`) and display names (`Gemini Carbon (Low)`).
    static func agyGroup(forModel modelName: String) -> String {
        return modelName.split(whereSeparator: { $0 == " " || $0 == "-" }).first.map { $0.lowercased() }
            ?? modelName
    }
}

enum CLIStreamEvent: Equatable, Sendable {
    case textDelta(String)
    case completed(String)
    case failed(String)
    case ignored
}

/// `claude -p --output-format stream-json --include-partial-messages`
enum ClaudeCodeStreamParser {
    static func parseLine(_ rawLine: String) -> CLIStreamEvent {
        guard let json = jsonObject(rawLine), let type = json["type"] as? String else {
            return .ignored
        }
        switch type {
        case "stream_event":
            guard let event = json["event"] as? [String: Any],
                event["type"] as? String == "content_block_delta",
                let delta = event["delta"] as? [String: Any],
                delta["type"] as? String == "text_delta",
                let text = delta["text"] as? String,
                !text.isEmpty
            else {
                return .ignored
            }
            return .textDelta(text)

        case "result":
            let result = (json["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isError = json["is_error"] as? Bool ?? false
            let subtype = json["subtype"] as? String ?? ""
            if isError || subtype != "success" {
                return .failed(result.isEmpty ? "Claude Code 오류 (\(subtype))" : result)
            }
            return .completed(result)

        default:
            return .ignored
        }
    }
}

/// `codex exec --json`
enum CodexStreamParser {
    static func parseLine(_ rawLine: String) -> CLIStreamEvent {
        guard let json = jsonObject(rawLine), let type = json["type"] as? String else {
            return .ignored
        }
        switch type {
        case "item.completed":
            guard let item = json["item"] as? [String: Any],
                item["type"] as? String == "agent_message",
                let text = item["text"] as? String,
                !text.isEmpty
            else {
                return .ignored
            }
            return .textDelta(text)

        case "turn.completed":
            return .completed("")

        case "turn.failed":
            let error = json["error"] as? [String: Any]
            return .failed(error?["message"] as? String ?? "Codex 응답에 실패했습니다.")

        case "error":
            return .failed(json["message"] as? String ?? "Codex 오류가 발생했습니다.")

        default:
            return .ignored
        }
    }
}

private func jsonObject(_ rawLine: String) -> [String: Any]? {
    let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else {
        return nil
    }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

struct CLIEngineRequest: Sendable {
    let executablePath: String
    let arguments: [String]
    let stdinText: String
    let parseLine: @Sendable (String) -> CLIStreamEvent
}

final class CLIEngineClient: @unchecked Sendable {
    func startStream(
        request: CLIEngineRequest,
        onDelta: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable (String, Double?) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) -> AgyStreamingTask {
        let task = RunningCLITask(request: request, onDelta: onDelta, onComplete: onComplete, onError: onError)
        task.start()
        return task
    }
}

private final class RunningCLITask: AgyStreamingTask, @unchecked Sendable {
    private let request: CLIEngineRequest
    private let onDelta: @Sendable (String) -> Void
    private let onComplete: @Sendable (String, Double?) -> Void
    private let onError: @Sendable (String) -> Void

    private let queue = DispatchQueue(label: "com.local.QuickAsk.CLITask")
    private let startedAt = Date()
    private var process: Process?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var accumulated = ""
    private var finished = false
    private var cancelled = false

    init(
        request: CLIEngineRequest,
        onDelta: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable (String, Double?) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.request = request
        self.onDelta = onDelta
        self.onComplete = onComplete
        self.onError = onError
    }

    func start() {
        queue.async { [weak self] in
            self?.launchLocked()
        }
    }

    func cancel() {
        queue.async { [weak self] in
            guard let self, !self.cancelled else {
                return
            }
            self.cancelled = true
            self.finished = true
            if let process = self.process, process.isRunning {
                process.terminate()
            }
        }
    }

    private func launchLocked() {
        guard !cancelled else {
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: request.executablePath)
        proc.arguments = request.arguments
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory

        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin"
        if !existingPath.contains("/opt/homebrew/bin") {
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        }
        env["NO_COLOR"] = "1"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        proc.standardInput = stdinPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.queue.async {
                self?.consumeStdoutLocked(chunk)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.queue.async {
                self?.stderrBuffer.append(chunk)
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            self?.queue.async {
                if !tailOut.isEmpty {
                    self?.consumeStdoutLocked(tailOut)
                }
                if !tailErr.isEmpty {
                    self?.stderrBuffer.append(tailErr)
                }
                self?.handleTerminationLocked(status: terminated.terminationStatus)
            }
        }

        self.process = proc

        do {
            try proc.run()
        } catch {
            finishWithErrorLocked("`\(request.executablePath)` 실행에 실패했습니다: \(error.localizedDescription)")
            return
        }
        let input = stdinPipe.fileHandleForWriting
        try? input.write(contentsOf: Data(request.stdinText.utf8))
        try? input.close()
    }

    private func consumeStdoutLocked(_ chunk: Data) {
        guard !cancelled else {
            return
        }
        stdoutBuffer.append(chunk)
        let newlineByte = UInt8(ascii: "\n")
        while let newlineIndex = stdoutBuffer.firstIndex(of: newlineByte) {
            let lineData = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<newlineIndex)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newlineIndex)
            if let line = String(data: lineData, encoding: .utf8) {
                processLineLocked(line)
            }
        }
    }

    private func processLineLocked(_ line: String) {
        guard !cancelled, !finished else {
            return
        }
        switch request.parseLine(line) {
        case .textDelta(let delta):
            accumulated.append(delta)
            onDelta(delta)

        case .completed(let fullResponse):
            let streamed = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalText = streamed.isEmpty ? fullResponse : streamed
            guard !finalText.isEmpty else {
                finishWithErrorLocked("빈 응답을 받았습니다.")
                return
            }
            finished = true
            onComplete(finalText, Date().timeIntervalSince(startedAt))

        case .failed(let message):
            finishWithErrorLocked(message)

        case .ignored:
            break
        }
    }

    private func handleTerminationLocked(status: Int32) {
        if !stdoutBuffer.isEmpty, let line = String(data: stdoutBuffer, encoding: .utf8) {
            stdoutBuffer.removeAll()
            processLineLocked(line)
        }
        guard !cancelled, !finished else {
            return
        }
        let cleaned = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 0, !cleaned.isEmpty {
            finished = true
            onComplete(cleaned, Date().timeIntervalSince(startedAt))
            return
        }
        let stderrText =
            String(data: stderrBuffer, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lastLines = stderrText.split(separator: "\n").suffix(3).joined(separator: "\n")
        finishWithErrorLocked(lastLines.isEmpty ? "응답을 받지 못했습니다 (종료 코드 \(status))." : lastLines)
    }

    private func finishWithErrorLocked(_ message: String) {
        guard !cancelled, !finished else {
            return
        }
        finished = true
        onError(message)
    }
}
