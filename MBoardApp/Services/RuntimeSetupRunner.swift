import Foundation
import MBoardCore

public enum DownloadTarget: Equatable, Sendable {
    case builtInSpeech(SpeechEngineKind)
    case builtInTranslator
    case customHuggingFace(id: String, name: String)
    case runtimeRepair
}

@MainActor
public final class RuntimeSetupRunner: ObservableObject {
    @Published public private(set) var isRunning = false
    @Published public private(set) var isCancelling = false
    @Published public private(set) var activeTarget: DownloadTarget?
    @Published public private(set) var progress: Double = 0
    @Published public private(set) var phaseLabel: String = ""
    @Published public private(set) var statusText: String = ""
    @Published public private(set) var logLines: [String] = []
    @Published public private(set) var lastExitCode: Int32?
    @Published public private(set) var lastError: String?
    @Published public private(set) var uvAvailable: Bool = false

    public var activeEngine: SpeechEngineKind? {
        if case .builtInSpeech(let kind) = activeTarget {
            return kind
        }
        return nil
    }

    private var process: Process?
    private var outputBuffer = ""
    private var wasCancelled = false
    private var completionHandler: (@MainActor (Bool) -> Void)?

    public init() {
        refreshEnvironment()
    }

    public func refreshEnvironment() {
        uvAvailable = Self.findUVBinary() != nil
    }

    public func downloadModel(_ kind: SpeechEngineKind, forceRuntimeReinstall: Bool = false) {
        guard kind.isLocal else { return }
        var flags: [String] = []
        switch kind {
        case .naraSAR: flags.append("--only-nara")
        case .rajLocalMLX: flags.append("--only-raj")
        case .freococoBurmeseOnly: flags.append("--only-freococo")
        case .openRouterSTT: return
        }
        if !forceRuntimeReinstall {
            flags.append("--fast-runtime-check")
        }
        runSetup(
            flags: flags,
            target: .builtInSpeech(kind),
            initialStatus: "Preparing \(kind.displayName)…",
            completionMessage: "\(kind.displayName) installed and verified."
        )
    }

    public func downloadTranslator(forceRuntimeReinstall: Bool = false) {
        var flags = ["--only-translator"]
        if !forceRuntimeReinstall {
            flags.append("--fast-runtime-check")
        }
        runSetup(
            flags: flags,
            target: .builtInTranslator,
            initialStatus: "Preparing MyanmarTranslator-210M-Pro…",
            completionMessage: "MyanmarTranslator-210M-Pro installed and verified."
        )
    }

    public func downloadCustomHuggingFaceModel(
        id: String,
        name: String,
        repoID: String,
        revision: String,
        format: CustomModelFormat,
        subdir: String? = nil,
        forceRuntimeReinstall: Bool = false,
        onFinish: (@MainActor @Sendable (Result<URL, Error>) -> Void)? = nil
    ) {
        guard format.isLocal else { return }
        let destURL = MBoardPaths.customModelDirectory(id: id)
        var flags = [
            "--custom-hf-repo", repoID,
            "--custom-hf-revision", revision,
            "--custom-hf-dest", destURL.path,
            "--custom-hf-format", format.rawValue,
        ]
        if let subdir, !subdir.isEmpty {
            flags.append(contentsOf: ["--custom-hf-subdir", subdir])
        }
        if !forceRuntimeReinstall {
            flags.append("--fast-runtime-check")
        }

        runSetup(
            flags: flags,
            target: .customHuggingFace(id: id, name: name),
            initialStatus: "Preparing \(name)…",
            completionMessage: "\(name) downloaded and ready.",
            onComplete: { [weak self] success in
                guard let onFinish else { return }
                if success {
                    onFinish(.success(destURL))
                } else {
                    let message = self?.lastError ?? "Download did not complete."
                    onFinish(.failure(NSError(domain: "MBoardSetup", code: 1, userInfo: [NSLocalizedDescriptionKey: message])))
                }
            }
        )
    }

    public func repairRuntime() {
        runSetup(
            flags: ["--runtime-only"],
            target: .runtimeRepair,
            initialStatus: "Preparing local runtime…",
            completionMessage: "Setup complete."
        )
    }

    public func runSetup(
        flags: [String] = [],
        targetEngine: SpeechEngineKind? = nil
    ) {
        let target: DownloadTarget = targetEngine.map { .builtInSpeech($0) } ?? .runtimeRepair
        let initial = targetEngine.map { "Preparing \($0.displayName)…" } ?? "Preparing local runtime…"
        let completed = targetEngine.map { "\($0.displayName) installed and verified." } ?? "Setup complete."
        runSetup(flags: flags, target: target, initialStatus: initial, completionMessage: completed)
    }

    private func runSetup(
        flags: [String],
        target: DownloadTarget,
        initialStatus: String,
        completionMessage: String,
        onComplete: (@MainActor (Bool) -> Void)? = nil
    ) {
        guard !isRunning else { return }
        refreshEnvironment()
        guard let scriptURL = locateSetupScript() else {
            lastError = "Could not locate Scripts/setup-asr-runtime.sh."
            logLines = [lastError!]
            lastExitCode = 1
            onComplete?(false)
            return
        }

        isRunning = true
        isCancelling = false
        wasCancelled = false
        activeTarget = target
        completionHandler = onComplete
        progress = 0.03
        phaseLabel = "Preparing runtime"
        statusText = initialStatus
        lastExitCode = nil
        lastError = nil
        outputBuffer = ""
        logLines = ["Running \(scriptURL.lastPathComponent) \(flags.joined(separator: " "))"]

        let proc = Process()
        // Run inside its own session / process group via setsid so cancelling terminates only the setup tree cleanly.
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = [
            "-MPOSIX",
            "-e",
            "POSIX::setsid(); exec @ARGV",
            "--",
            "/bin/bash",
            scriptURL.path,
        ] + flags

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8) {
                Task { @MainActor [weak self] in
                    self?.consumeOutputChunk(text)
                }
            }
        }

        proc.terminationHandler = { [weak self] finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.flushOutputBuffer()
                self.isRunning = false
                self.isCancelling = false
                self.lastExitCode = finished.terminationStatus
                self.process = nil
                let succeeded = !self.wasCancelled && finished.terminationStatus == 0
                if self.wasCancelled {
                    self.phaseLabel = "Cancelled"
                    self.statusText = "Download cancelled."
                    self.lastError = nil
                } else if succeeded {
                    self.progress = 1.0
                    self.phaseLabel = "Ready"
                    self.statusText = completionMessage
                    self.lastError = nil
                } else {
                    let tail = self.logLines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
                    self.lastError = tail ?? "Download exited with status \(finished.terminationStatus)."
                    self.phaseLabel = "Failed"
                    self.statusText = "Download failed."
                }
                self.activeTarget = nil
                self.refreshEnvironment()
                let handler = self.completionHandler
                self.completionHandler = nil
                handler?(succeeded)
            }
        }

        do {
            try proc.run()
            process = proc
        } catch {
            isRunning = false
            isCancelling = false
            activeTarget = nil
            phaseLabel = "Failed"
            lastExitCode = 1
            lastError = "Failed to start setup: \(error.localizedDescription)"
            logLines.append(lastError!)
            let handler = completionHandler
            completionHandler = nil
            handler?(false)
        }
    }

    public func cancel() {
        guard let proc = process, proc.isRunning, !wasCancelled else { return }
        wasCancelled = true
        isCancelling = true
        phaseLabel = "Cancelling…"
        statusText = "Cancelling…"
        _ = kill(-proc.processIdentifier, SIGTERM)
        proc.terminate()
    }

    public func deleteModel(_ kind: SpeechEngineKind) async throws {
        guard kind.isLocal, let dir = MBoardPaths.modelDirectory(for: kind) else { return }
        _ = await LocalASRWorkerClient.shared.unload(engine: kind.workerEngineName)
        try removeDirectoryAndTempArtifacts(dir)
    }

    public func deleteTranslator() async throws {
        _ = await LocalASRWorkerClient.shared.unload(engine: "myanmar_translator")
        try removeDirectoryAndTempArtifacts(MBoardPaths.translatorModelDirectory)
    }

    public func removeCustomModel(_ entry: CustomModelEntry, deleteManagedFiles: Bool) async throws {
        if let engineName = entry.format.workerEngineName {
            _ = await LocalASRWorkerClient.shared.unload(engine: engineName)
        }
        guard entry.isManagedByApp,
              deleteManagedFiles,
              let localPath = entry.localPath,
              !localPath.isEmpty
        else { return }

        let targetURL = URL(fileURLWithPath: localPath, isDirectory: true).standardizedFileURL
        let allowedRoot = MBoardPaths.customModelsDirectory.standardizedFileURL.path
        let prefix = allowedRoot.hasSuffix("/") ? allowedRoot : allowedRoot + "/"
        guard targetURL.path.hasPrefix(prefix) else {
            return
        }
        try removeDirectoryAndTempArtifacts(targetURL)
    }

    private func removeDirectoryAndTempArtifacts(_ dir: URL) throws {
        let fm = FileManager.default
        let staging = dir.deletingLastPathComponent().appendingPathComponent(dir.lastPathComponent + ".staging", isDirectory: true)
        let backup = dir.deletingLastPathComponent().appendingPathComponent(dir.lastPathComponent + ".old", isDirectory: true)
        for target in [dir, staging, backup] where fm.fileExists(atPath: target.path) {
            try fm.removeItem(at: target)
        }
    }

    private func consumeOutputChunk(_ chunk: String) {
        outputBuffer += chunk
        while let range = outputBuffer.range(of: "\n") {
            let line = String(outputBuffer[..<range.lowerBound]).trimmingCharacters(in: .newlines)
            outputBuffer.removeSubrange(..<range.upperBound)
            processLine(line)
        }
    }

    private func flushOutputBuffer() {
        let remaining = outputBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        outputBuffer = ""
        if !remaining.isEmpty {
            processLine(remaining)
        }
    }

    private func processLine(_ line: String) {
        if line.hasPrefix("MBOARD_PROGRESS|") {
            let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
            if parts.count == 4 {
                let stageKey = parts[1]
                let message = String(parts[3])
                if !wasCancelled {
                    if let val = Double(parts[2]) {
                        // Never regress progress backward across multi-file transfers, and reserve 1.0 for confirmed process exit.
                        let clamped = max(0.03, min(0.98, val))
                        progress = max(progress, clamped)
                    }
                    if stageKey == "runtime" {
                        phaseLabel = "Preparing runtime"
                    } else if message.localizedCaseInsensitiveContains("Verif") {
                        phaseLabel = "Verifying"
                    } else {
                        phaseLabel = "Downloading"
                    }
                    statusText = message
                }
            }
            return
        }
        guard !line.isEmpty else { return }
        logLines.append(line)
        if logLines.count > 200 {
            logLines.removeFirst(logLines.count - 200)
        }
    }

    private func locateSetupScript() -> URL? {
        if let bundled = Bundle.main.url(forResource: "setup-asr-runtime", withExtension: "sh") {
            return bundled
        }
        let cwdCandidate = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Scripts/setup-asr-runtime.sh")
        return FileManager.default.fileExists(atPath: cwdCandidate.path) ? cwdCandidate : nil
    }

    public static func findUVBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv",
            "\(home)/.local/bin/uv",
            "\(home)/.cargo/bin/uv",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let candidate = "\(dir)/uv"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }
}
