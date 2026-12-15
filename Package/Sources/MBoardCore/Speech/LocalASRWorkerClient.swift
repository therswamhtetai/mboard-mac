import Darwin
import Foundation

public struct WorkerPaths: Sendable {
    public let pythonURL: URL
    public let workerScriptURL: URL
    public let modelsRootURL: URL
    public let freococoVocabURL: URL?

    public init(
        pythonURL: URL = MBoardPaths.venvPythonURL,
        workerScriptURL: URL = WorkerPaths.defaultWorkerScriptURL(),
        modelsRootURL: URL = MBoardPaths.modelsDirectory,
        freococoVocabURL: URL? = WorkerPaths.defaultFreococoVocabURL()
    ) {
        self.pythonURL = pythonURL
        self.workerScriptURL = workerScriptURL
        self.modelsRootURL = modelsRootURL
        self.freococoVocabURL = freococoVocabURL
    }

    public static func defaultWorkerScriptURL() -> URL {
        if let bundled = Bundle.main.url(forResource: "asr_worker", withExtension: "py") {
            return bundled
        }
        return MBoardPaths.applicationSupportDirectory
            .appendingPathComponent("asr_worker.py", isDirectory: false)
    }

    public static func defaultFreococoVocabURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "freococo_vocab", withExtension: "json") {
            return bundled
        }
        let devFallback = MBoardPaths.applicationSupportDirectory
            .appendingPathComponent("freococo_vocab.json", isDirectory: false)
        return FileManager.default.fileExists(atPath: devFallback.path) ? devFallback : nil
    }
}

public struct WorkerResponse: Codable, Sendable {
    public let id: String?
    public let ok: Bool
    public let error: String?
    public let engine: String?
    public let active_engine: String?
    public let text: String?
    public let direction: String?
    public let loaded: Bool?
    public let did_load: Bool?
    public let audio_sec: Double?
    public let load_ms: Double?
    public let infer_ms: Double?
    public let elapsed_ms: Double?
    public let rss_mb: Double?
}

public enum WorkerCodec {
    public static func encodeRequest(_ dict: [String: Any]) throws -> Data {
        var jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
        jsonData.append(0x0A)
        return jsonData
    }

    public static func decodeResponse(from line: String) throws -> WorkerResponse {
        guard let data = line.data(using: .utf8) else {
            throw SpeechEngineError.invalidResponse("Non-UTF8 output from local ASR worker.")
        }
        return try JSONDecoder().decode(WorkerResponse.self, from: data)
    }
}

/// Manages a single long-lived Python worker process (`asr_worker.py`) over JSON-lines stdio.
/// Commands are serialized via a priority queue (`final > lifecycle > preview`), stdout chunks
/// and termination callbacks carry a generation token, and cancelling a preview never kills a live worker.
public actor LocalASRWorkerClient {
    public static let shared = LocalASRWorkerClient()

    private enum Priority: Int {
        case preview = 1
        case lifecycle = 5
        case finalTranscribe = 10
    }

    private struct SlotWaiter {
        let id: UUID
        let priority: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct LineWaiter {
        let id: UUID
        let generation: UInt64
        let continuation: CheckedContinuation<String?, Never>
    }

    private enum LineReadResult: Sendable {
        case line(String)
        case eof
        case timedOut
        case cancelled
    }

    private var paths: WorkerPaths
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutPipeReaderTask: Task<Void, Never>?
    private var stderrPipeDrainTask: Task<Void, Never>?
    private var stdoutContinuation: AsyncStream<Data>.Continuation?
    private var stdoutReaderTask: Task<Void, Never>?
    private var stdoutEOFReached = true
    private var workerGeneration: UInt64 = 0

    private var commandActive = false
    private var slotWaiters: [SlotWaiter] = []
    private var lineQueue: [String] = []
    private var lineWaiters: [LineWaiter] = []
    private var readBuffer = Data()

    private var idleUnloadTask: Task<Void, Never>?
    private let idleTimeoutSeconds: TimeInterval

    public init(
        paths: WorkerPaths = WorkerPaths(),
        idleTimeoutSeconds: TimeInterval = 300
    ) {
        self.paths = paths
        self.idleTimeoutSeconds = idleTimeoutSeconds
    }

    public func updatePaths(_ newPaths: WorkerPaths) {
        self.paths = newPaths
    }

    public func currentPaths() -> WorkerPaths {
        paths
    }

    public func warmup(
        engine: String,
        modelDir: String? = nil,
        modelPath: String? = nil,
        vocabPath: String? = nil
    ) async throws -> WorkerResponse {
        cancelIdleTimer()
        var payload: [String: Any] = [
            "cmd": "warmup",
            "engine": engine,
            "models_root": paths.modelsRootURL.path,
            "vocab_path": vocabPath ?? paths.freococoVocabURL?.path ?? "",
        ]
        if let modelDir, !modelDir.isEmpty {
            payload["model_dir"] = modelDir
        }
        if let modelPath, !modelPath.isEmpty {
            payload["model_path"] = modelPath
        }
        let resp = try await serializedCommand(
            priority: .lifecycle,
            payload: payload,
            timeoutSeconds: 90,
            drainWindowOnCancel: 0.5,
            terminateWorkerIfDrainFailsAfterDispatch: true
        )
        resetIdleTimer()
        return resp
    }

    public func transcribe(
        engine: String,
        wavData: Data,
        language: String? = nil,
        modelDir: String? = nil,
        modelPath: String? = nil,
        vocabPath: String? = nil,
        isPreview: Bool = false,
        timeoutSeconds: Double = 60
    ) async throws -> WorkerResponse {
        cancelIdleTimer()
        let acquired = await acquireSlot(priority: isPreview ? .preview : .finalTranscribe)
        guard acquired else {
            throw CancellationError()
        }
        defer { releaseSlot() }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-\(UUID().uuidString).wav")
        try wavData.write(to: tempURL, options: .atomic)

        var payload: [String: Any] = [
            "cmd": "transcribe",
            "engine": engine,
            "wav_path": tempURL.path,
            "models_root": paths.modelsRootURL.path,
            "vocab_path": vocabPath ?? paths.freococoVocabURL?.path ?? "",
        ]
        if let language, !language.isEmpty {
            payload["language"] = language
        }
        if let modelDir, !modelDir.isEmpty {
            payload["model_dir"] = modelDir
        }
        if let modelPath, !modelPath.isEmpty {
            payload["model_path"] = modelPath
        }

        do {
            let resp = try await executeOnActiveSlot(
                payload,
                timeoutSeconds: timeoutSeconds,
                drainWindowOnCancel: isPreview ? 4.0 : 0.6,
                terminateWorkerIfDrainFailsAfterDispatch: true,
                ownedTempURL: tempURL
            )
            try? FileManager.default.removeItem(at: tempURL)
            resetIdleTimer()
            return resp
        } catch {
            if isPreview, error is CancellationError {
                resetIdleTimer()
            }
            throw error
        }
    }

    public func translate(
        text: String,
        direction: String,
        modelDir: String? = nil,
        numBeams: Int = 2,
        timeoutSeconds: Double = 60
    ) async throws -> WorkerResponse {
        cancelIdleTimer()
        var payload: [String: Any] = [
            "cmd": "translate",
            "engine": "myanmar_translator",
            "text": text,
            "direction": direction,
            "models_root": paths.modelsRootURL.path,
            "num_beams": max(1, min(4, numBeams)),
        ]
        if let modelDir, !modelDir.isEmpty {
            payload["model_dir"] = modelDir
        }
        let resp = try await serializedCommand(
            priority: .finalTranscribe,
            payload: payload,
            timeoutSeconds: timeoutSeconds,
            drainWindowOnCancel: 0.6,
            terminateWorkerIfDrainFailsAfterDispatch: true
        )
        resetIdleTimer()
        return resp
    }

    private func scheduleTempCleanupAfterProcessExits(_ proc: Process, url: URL) {
        Task.detached { [weak self] in
            while proc.isRunning {
                try? await Task.sleep(for: .milliseconds(50))
            }
            try? FileManager.default.removeItem(at: url)
            _ = self
        }
    }

    /// Reaps the local worker process completely when `engine == nil`, or unloads a specific engine slot in-process.
    @discardableResult
    public func unload(engine: String? = nil) async -> Bool {
        if let engine, let proc = process, proc.isRunning {
            let resp = try? await serializedCommand(
                priority: .lifecycle,
                payload: [
                    "cmd": "unload",
                    "engine": engine,
                ],
                timeoutSeconds: 4.0,
                drainWindowOnCancel: 0,
                terminateWorkerIfDrainFailsAfterDispatch: false
            )
            if resp?.ok == true {
                resetIdleTimer()
                return true
            }
        }
        cancelIdleTimer()
        return await shutdownInternal(timeoutSeconds: 2.5)
    }

    public func shutdown() async {
        cancelIdleTimer()
        _ = await shutdownInternal(timeoutSeconds: 2.5)
    }

    @discardableResult
    private func shutdownInternal(timeoutSeconds: Double) async -> Bool {
        let acquired = await acquireSlot(priority: .lifecycle)
        guard acquired else { return false }
        defer { releaseSlot() }

        guard let proc = process else {
            cleanupProcessState(incrementGeneration: true)
            return true
        }

        if proc.isRunning {
            _ = try? await executeOnActiveSlot(
                ["cmd": "shutdown"],
                timeoutSeconds: min(1.5, timeoutSeconds),
                drainWindowOnCancel: 0,
                terminateWorkerIfDrainFailsAfterDispatch: false
            )
            _ = await waitForProcessExit(proc, timeoutSeconds: min(1.5, timeoutSeconds))
        }

        let exited = await forceTerminateAndReap(proc)
        if exited {
            cleanupProcessState(incrementGeneration: true)
        }
        return exited
    }

    @discardableResult
    private func forceTerminateAndReap(_ proc: Process?) async -> Bool {
        guard let proc else {
            cleanupProcessState(incrementGeneration: true)
            return true
        }
        if proc.isRunning {
            proc.terminate()
            _ = await waitForProcessExit(proc, timeoutSeconds: 1.5)
        }
        if proc.isRunning {
            let pid = proc.processIdentifier
            if pid > 0 {
                Darwin.kill(pid, SIGKILL)
            }
            _ = await waitForProcessExit(proc, timeoutSeconds: 1.0)
        }
        if !proc.isRunning {
            cleanupProcessState(incrementGeneration: true)
            return true
        }
        return false
    }

    private func waitForProcessExit(_ proc: Process, timeoutSeconds: Double) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeoutSeconds)
        while proc.isRunning {
            if clock.now >= deadline {
                return false
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    // MARK: - Priority Slot Serialization

    private func acquireSlot(priority: Priority) async -> Bool {
        if Task.isCancelled { return false }
        if !commandActive {
            commandActive = true
            return true
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if !commandActive {
                    commandActive = true
                    continuation.resume(returning: true)
                    return
                }
                slotWaiters.append(SlotWaiter(id: waiterID, priority: priority.rawValue, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelSlotWaiter(id: waiterID) }
        }
    }

    private func cancelSlotWaiter(id: UUID) {
        if let idx = slotWaiters.firstIndex(where: { $0.id == id }) {
            let entry = slotWaiters.remove(at: idx)
            entry.continuation.resume(returning: false)
        }
    }

    private func releaseSlot() {
        while !slotWaiters.isEmpty {
            // Wake highest-priority waiting command (FIFO within equal priority).
            var bestIdx = 0
            for idx in 1..<slotWaiters.count {
                if slotWaiters[idx].priority > slotWaiters[bestIdx].priority {
                    bestIdx = idx
                }
            }
            let next = slotWaiters.remove(at: bestIdx)
            next.continuation.resume(returning: true)
            return
        }
        commandActive = false
    }

    private func serializedCommand(
        priority: Priority,
        payload: [String: Any],
        timeoutSeconds: Double,
        drainWindowOnCancel: Double,
        terminateWorkerIfDrainFailsAfterDispatch: Bool
    ) async throws -> WorkerResponse {
        let acquired = await acquireSlot(priority: priority)
        guard acquired else {
            throw CancellationError()
        }
        defer { releaseSlot() }

        return try await executeOnActiveSlot(
            payload,
            timeoutSeconds: timeoutSeconds,
            drainWindowOnCancel: drainWindowOnCancel,
            terminateWorkerIfDrainFailsAfterDispatch: terminateWorkerIfDrainFailsAfterDispatch
        )
    }

    // MARK: - Process & IPC Execution

    private func executeOnActiveSlot(
        _ payload: [String: Any],
        timeoutSeconds: Double,
        drainWindowOnCancel: Double,
        terminateWorkerIfDrainFailsAfterDispatch: Bool,
        ownedTempURL: URL? = nil
    ) async throws -> WorkerResponse {
        do {
            try ensureRunning()
        } catch {
            if let ownedTempURL { try? FileManager.default.removeItem(at: ownedTempURL) }
            throw error
        }
        guard let stdinHandle else {
            if let ownedTempURL { try? FileManager.default.removeItem(at: ownedTempURL) }
            throw SpeechEngineError.workerFailed("Local ASR worker stdin unavailable.")
        }
        let expectedGen = workerGeneration
        let requestID = UUID().uuidString
        var fullPayload = payload
        fullPayload["id"] = requestID

        let lineData: Data
        do {
            lineData = try WorkerCodec.encodeRequest(fullPayload)
        } catch {
            if let ownedTempURL { try? FileManager.default.removeItem(at: ownedTempURL) }
            throw error
        }

        do {
            try stdinHandle.write(contentsOf: lineData)
        } catch {
            let capturedProc = process
            let reaped = await forceTerminateAndReap(capturedProc)
            if let ownedTempURL {
                if reaped || capturedProc == nil {
                    try? FileManager.default.removeItem(at: ownedTempURL)
                } else if let capturedProc {
                    scheduleTempCleanupAfterProcessExits(capturedProc, url: ownedTempURL)
                }
            }
            throw SpeechEngineError.workerFailed("Failed writing to local ASR worker: \(error.localizedDescription)")
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeoutSeconds)

        while true {
            let remaining = clock.now.duration(to: deadline)
            let remainingSec = Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
            if remainingSec <= 0 {
                let capturedProc = process
                let reaped = await forceTerminateAndReap(capturedProc)
                if let ownedTempURL {
                    if reaped || capturedProc == nil {
                        try? FileManager.default.removeItem(at: ownedTempURL)
                    } else if let capturedProc {
                        scheduleTempCleanupAfterProcessExits(capturedProc, url: ownedTempURL)
                    }
                }
                if !reaped {
                    throw SpeechEngineError.workerFailed("Local ASR worker timed out and did not exit cleanly.")
                }
                throw SpeechEngineError.workerTimedOut
            }

            let readResult = await nextLine(generation: expectedGen, timeoutSeconds: remainingSec)
            switch readResult {
            case .line(let line):
                guard let response = try? WorkerCodec.decodeResponse(from: line) else {
                    continue
                }
                if response.id != nil && response.id != requestID {
                    continue
                }
                if !response.ok {
                    if let ownedTempURL { try? FileManager.default.removeItem(at: ownedTempURL) }
                    throw SpeechEngineError.workerFailed(response.error ?? "Local ASR inference failed.")
                }
                return response

            case .cancelled:
                let drainSec = min(drainWindowOnCancel, max(0.0, remainingSec))
                let drained = drainSec > 0
                    ? await drainMatchingReplyUninterruptibly(
                        requestID: requestID,
                        generation: expectedGen,
                        timeoutSeconds: drainSec
                    )
                    : false
                if drained {
                    if let ownedTempURL { try? FileManager.default.removeItem(at: ownedTempURL) }
                    throw CancellationError()
                }
                if terminateWorkerIfDrainFailsAfterDispatch {
                    let capturedProc = process
                    let reaped = await forceTerminateAndReap(capturedProc)
                    if let ownedTempURL {
                        if reaped || capturedProc == nil {
                            try? FileManager.default.removeItem(at: ownedTempURL)
                        } else if let capturedProc {
                            scheduleTempCleanupAfterProcessExits(capturedProc, url: ownedTempURL)
                        }
                    }
                    if !reaped {
                        throw SpeechEngineError.workerFailed("Local ASR worker did not exit cleanly after cancellation.")
                    }
                } else if let ownedTempURL {
                    try? FileManager.default.removeItem(at: ownedTempURL)
                }
                throw CancellationError()

            case .timedOut:
                let capturedProc = process
                let reaped = await forceTerminateAndReap(capturedProc)
                if let ownedTempURL {
                    if reaped || capturedProc == nil {
                        try? FileManager.default.removeItem(at: ownedTempURL)
                    } else if let capturedProc {
                        scheduleTempCleanupAfterProcessExits(capturedProc, url: ownedTempURL)
                    }
                }
                if !reaped {
                    throw SpeechEngineError.workerFailed("Local ASR worker timed out and did not exit cleanly.")
                }
                throw SpeechEngineError.workerTimedOut

            case .eof:
                let capturedProc = process
                let reaped = await forceTerminateAndReap(capturedProc)
                if let ownedTempURL {
                    if reaped || capturedProc == nil {
                        try? FileManager.default.removeItem(at: ownedTempURL)
                    } else if let capturedProc {
                        scheduleTempCleanupAfterProcessExits(capturedProc, url: ownedTempURL)
                    }
                }
                throw SpeechEngineError.workerFailed("Local ASR worker exited unexpectedly.")
            }
        }
    }

    private func drainMatchingReplyUninterruptibly(
        requestID: String,
        generation: UInt64,
        timeoutSeconds: Double
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeoutSeconds)
        while workerGeneration == generation, (!lineQueue.isEmpty || !stdoutEOFReached || process?.isRunning == true) {
            let remaining = clock.now.duration(to: deadline)
            let sec = Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
            if sec <= 0 { return false }

            let result = await nextLineIgnoreTaskCancel(generation: generation, timeoutSeconds: sec)
            switch result {
            case .line(let line):
                if let resp = try? WorkerCodec.decodeResponse(from: line),
                   resp.id == nil || resp.id == requestID {
                    return true
                }
            case .eof, .timedOut, .cancelled:
                return false
            }
        }
        return false
    }

    private func ensureRunning() throws {
        if let proc = process, proc.isRunning {
            return
        }
        cleanupProcessState(incrementGeneration: true)

        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: paths.pythonURL.path) else {
            throw SpeechEngineError.runtimeNotInstalled(
                "Local ASR runtime is not set up yet. Open Settings → Speech Engine and click Download / Verify Local Models."
            )
        }
        guard fm.fileExists(atPath: paths.workerScriptURL.path) else {
            throw SpeechEngineError.runtimeNotInstalled(
                "Missing worker script at \(paths.workerScriptURL.path)."
            )
        }

        let proc = Process()
        proc.executableURL = paths.pythonURL
        proc.arguments = [paths.workerScriptURL.path]

        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let gen = workerGeneration
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        self.stdoutContinuation = continuation
        self.stdoutEOFReached = false
        self.stdoutReaderTask = Task { [weak self] in
            for await chunk in stream {
                await self?.handleStdoutChunk(chunk, generation: gen)
            }
            await self?.handleStdoutEOF(generation: gen)
        }

        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading

        do {
            try proc.run()
        } catch {
            continuation.finish()
            self.stdoutContinuation = nil
            self.stdoutReaderTask?.cancel()
            self.stdoutReaderTask = nil
            self.stdoutEOFReached = true
            throw SpeechEngineError.workerFailed("Could not launch local ASR worker: \(error.localizedDescription)")
        }

        // Read strictly until true kernel EOF (so all bytes flushed before exit are preserved, while returning each pipe chunk immediately).
        self.stdoutPipeReaderTask = Task.detached(priority: .userInitiated) {
            while !Task.isCancelled {
                let chunk = outHandle.availableData
                if chunk.isEmpty {
                    break
                }
                continuation.yield(chunk)
            }
            continuation.finish()
        }

        self.stderrPipeDrainTask = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let chunk = errHandle.availableData
                if chunk.isEmpty {
                    break
                }
            }
        }

        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
    }

    private func handleStdoutChunk(_ data: Data, generation: UInt64) {
        guard generation == workerGeneration else { return }
        readBuffer.append(data)
        while let newlineIndex = readBuffer.firstIndex(of: 0x0A) {
            let lineData = readBuffer.subdata(in: 0..<newlineIndex)
            readBuffer.removeSubrange(0...newlineIndex)
            if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .newlines),
               !line.isEmpty {
                enqueueLine(line)
            }
        }
    }

    private func handleStdoutEOF(generation: UInt64) {
        guard generation == workerGeneration else { return }
        // Flush any final unterminated JSON line before marking EOF.
        if !readBuffer.isEmpty {
            if let line = String(data: readBuffer, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !line.isEmpty {
                enqueueLine(line)
            }
            readBuffer.removeAll(keepingCapacity: false)
        }
        stdoutEOFReached = true
        finishAllLineWaiters(with: nil)
    }

    private func enqueueLine(_ line: String) {
        if !lineWaiters.isEmpty {
            let entry = lineWaiters.removeFirst()
            entry.continuation.resume(returning: line)
        } else {
            lineQueue.append(line)
        }
    }

    private func finishAllLineWaiters(with value: String?) {
        while !lineWaiters.isEmpty {
            let entry = lineWaiters.removeFirst()
            entry.continuation.resume(returning: value)
        }
    }

    private func cancelLineWaiter(id: UUID) {
        if let idx = lineWaiters.firstIndex(where: { $0.id == id }) {
            let entry = lineWaiters.remove(at: idx)
            entry.continuation.resume(returning: nil)
        }
    }

    private func nextLine(generation: UInt64, timeoutSeconds: Double) async -> LineReadResult {
        if Task.isCancelled { return .cancelled }
        if !lineQueue.isEmpty { return .line(lineQueue.removeFirst()) }
        guard generation == workerGeneration, !stdoutEOFReached else { return .eof }

        return await withTaskGroup(of: LineReadResult.self) { group in
            group.addTask {
                if let line = await self.awaitNextLineFromQueue(generation: generation) {
                    return .line(line)
                }
                return Task.isCancelled ? .cancelled : .eof
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return Task.isCancelled ? .cancelled : .timedOut
            }
            let first = await group.next() ?? .eof
            group.cancelAll()
            if Task.isCancelled {
                return .cancelled
            }
            return first
        }
    }

    private func nextLineIgnoreTaskCancel(generation: UInt64, timeoutSeconds: Double) async -> LineReadResult {
        if !lineQueue.isEmpty { return .line(lineQueue.removeFirst()) }
        guard generation == workerGeneration, !stdoutEOFReached else { return .eof }

        return await Task.detached {
            await withTaskGroup(of: LineReadResult.self) { group in
                group.addTask {
                    if let line = await self.awaitNextLineFromQueue(generation: generation) {
                        return .line(line)
                    }
                    return .eof
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    return .timedOut
                }
                let first = await group.next() ?? .eof
                group.cancelAll()
                return first
            }
        }.value
    }

    private func awaitNextLineFromQueue(generation: UInt64) async -> String? {
        if !lineQueue.isEmpty {
            return lineQueue.removeFirst()
        }
        guard generation == workerGeneration, !stdoutEOFReached else {
            return nil
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                if !lineQueue.isEmpty {
                    continuation.resume(returning: lineQueue.removeFirst())
                    return
                }
                guard generation == workerGeneration, !stdoutEOFReached else {
                    continuation.resume(returning: nil)
                    return
                }
                lineWaiters.append(LineWaiter(id: waiterID, generation: generation, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelLineWaiter(id: waiterID) }
        }
    }

    private func cleanupProcessState(incrementGeneration: Bool) {
        if incrementGeneration {
            workerGeneration &+= 1
        }
        stdoutPipeReaderTask?.cancel()
        stdoutPipeReaderTask = nil
        stderrPipeDrainTask?.cancel()
        stderrPipeDrainTask = nil
        stdoutContinuation?.finish()
        stdoutContinuation = nil
        stdoutReaderTask?.cancel()
        stdoutReaderTask = nil
        stdoutEOFReached = true
        try? stdinHandle?.close()
        stdinHandle = nil
        process = nil
        readBuffer.removeAll(keepingCapacity: false)
        lineQueue.removeAll(keepingCapacity: false)
        finishAllLineWaiters(with: nil)
    }

    private func cancelIdleTimer() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    private func resetIdleTimer() {
        cancelIdleTimer()
        let timeout = idleTimeoutSeconds
        guard timeout > 0 else { return }
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            await self?.runIdleEviction()
        }
    }

    private func runIdleEviction() async {
        // Clear timer reference without cancelling the currently executing task!
        idleUnloadTask = nil
        _ = await shutdownInternal(timeoutSeconds: 2.5)
    }
}
