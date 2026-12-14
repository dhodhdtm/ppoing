import Foundation

struct AgyRequest: Sendable {
    let prompt: String
    let modelName: String
    let agyPath: String
    let conversationID: String?
    let stripRouterBadge: Bool
}

protocol AgyStreamingTask: AnyObject, Sendable {
    func cancel()
}

final class AgyClient: @unchecked Sendable {
    private static let fallbackPaths: [String] = [
        "/opt/homebrew/bin/agy",
        "/usr/local/bin/agy",
    ]

    static func resolveExecutablePath(configuredPath: String) -> String? {
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: configuredPath) {
            return configuredPath
        }
        for candidate in fallbackPaths {
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func buildArguments(for request: AgyRequest) -> [String] {
        var args: [String] = [
            "--model",
            request.modelName,
            "--output-format",
            "stream-json",
            "--disable-slash-commands",
            "--settings",
            "{\"useG1Credits\":false}",
        ]
        if let conversationID = request.conversationID, !conversationID.isEmpty {
            args.append("--conversation")
            args.append(conversationID)
        }
        args.append("--print=\(request.prompt)")
        return args
    }

    func startStream(
        request: AgyRequest,
        onDelta: @escaping @Sendable (String) -> Void,
        onConversationID: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable (String, Double?) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) -> AgyStreamingTask {
        let task = RunningAgyTask(
            request: request,
            onDelta: onDelta,
            onConversationID: onConversationID,
            onComplete: onComplete,
            onError: onError
        )
        task.start()
        return task
    }
}

private final class RunningAgyTask: AgyStreamingTask, @unchecked Sendable {
    private let request: AgyRequest
    private let onDelta: @Sendable (String) -> Void
    private let onConversationID: @Sendable (String) -> Void
    private let onComplete: @Sendable (String, Double?) -> Void
    private let onError: @Sendable (String) -> Void

    private let queue = DispatchQueue(label: "com.local.QuickAsk.AgyTask")
    private var process: Process?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var badgeFilter: ResponseBadgeFilter
    private var accumulatedCleanText = ""
    private var finished = false
    private var cancelled = false

    init(
        request: AgyRequest,
        onDelta: @escaping @Sendable (String) -> Void,
        onConversationID: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable (String, Double?) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.request = request
        self.onDelta = onDelta
        self.onConversationID = onConversationID
        self.onComplete = onComplete
        self.onError = onError
        self.badgeFilter = ResponseBadgeFilter(enabled: request.stripRouterBadge)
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
        guard let executablePath = AgyClient.resolveExecutablePath(configuredPath: request.agyPath) else {
            finishWithErrorLocked("`agy` 실행 파일을 찾을 수 없습니다 (\(request.agyPath)). 설정에서 경로를 확인해 주세요.")
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = AgyClient.buildArguments(for: request)
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory

        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin"
        let prefix = "/opt/homebrew/bin:/usr/local/bin"
        if !existingPath.contains("/opt/homebrew/bin") {
            env["PATH"] = "\(prefix):\(existingPath)"
        }
        env["NO_COLOR"] = "1"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        proc.standardInput = stdinPipe
        try? stdinPipe.fileHandleForWriting.close()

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
            finishWithErrorLocked("`agy` 실행에 실패했습니다: \(error.localizedDescription)")
        }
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
        let event = AgyStreamParser.parseLine(line)
        switch event {
        case .initialized(let conversationID):
            onConversationID(conversationID)

        case .textDelta(let delta, let conversationID):
            if let conversationID, !conversationID.isEmpty {
                onConversationID(conversationID)
            }
            let filtered = badgeFilter.append(delta)
            if !filtered.isEmpty {
                accumulatedCleanText.append(filtered)
                onDelta(filtered)
            }

        case .completed(let fullResponse, let conversationID, let duration):
            if let conversationID, !conversationID.isEmpty {
                onConversationID(conversationID)
            }
            let tail = badgeFilter.finish()
            if !tail.isEmpty {
                accumulatedCleanText.append(tail)
                onDelta(tail)
            }
            let finalClean: String
            if !accumulatedCleanText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finalClean = accumulatedCleanText.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                finalClean = ResponseBadgeFilter.cleanFullResponse(
                    fullResponse,
                    enabled: request.stripRouterBadge
                )
            }
            finished = true
            onComplete(finalClean, duration)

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

        let tail = badgeFilter.finish()
        if !tail.isEmpty {
            accumulatedCleanText.append(tail)
            onDelta(tail)
        }

        let cleaned = accumulatedCleanText.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 0, !cleaned.isEmpty {
            finished = true
            onComplete(cleaned, nil)
            return
        }

        let stderrText =
            String(data: stderrBuffer, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stderrText.isEmpty {
            finishWithErrorLocked(stderrText)
        } else {
            finishWithErrorLocked("응답을 받지 못했습니다 (종료 코드 \(status)).")
        }
    }

    private func finishWithErrorLocked(_ message: String) {
        guard !cancelled, !finished else {
            return
        }
        finished = true
        onError(message)
    }
}
