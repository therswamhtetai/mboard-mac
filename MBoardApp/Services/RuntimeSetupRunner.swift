import Foundation
import MBoardCore

@MainActor
public final class RuntimeSetupRunner: ObservableObject {
    @Published public private(set) var isRunning = false
    @Published public private(set) var isCancelling = false
    @Published public private(set) var activeEngine: SpeechEngineKind?
    @Published public private(set) var progress: Double = 0
    @Published public private(set) var phaseLabel: String = ""
    @Published public private(set) var statusText: String = ""
    @Published public private(set) var logLines: [String] = []
    @Published public private(set) var lastExitCode: Int32?
    @Published public private(set) var lastError: String?
    @Published public private(set) var uvAvailable: Bool = false

    private var process: Process?
    private var outputBuffer = ""
    private var wasCancelled = false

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
        runSetup(flags: flags, targetEngine: kind)
    }

    public func repairRuntime() {
        runSetup(flags: ["--runtime-only"], targetEngine: nil)
    }

    public func runSetup(flags: [String] = [], targetEngine: SpeechEngineKind? = nil) {
        guard !isRunning else { return }
        refreshEnvironment()
        guard let scriptURL = locateSetupScript() else {
            lastError = "Could not locate Scripts/setup-asr-runtime.sh."
            logLines = [lastError!]
            lastExitCode = 1
            return
        }

        isRunning = true
        isCancelling = false
        wasCancelled = false
        activeEngine = targetEngine
        progress = 0.03
        phaseLabel = "Preparing runtime"
        statusText = targetEngine.map { "Preparing \($0.displayName)…" } ?? "Preparing local runtime…"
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
                if self.wasCancelled {
                    self.phaseLabel = "Cancelled"
                    self.statusText = "Download cancelled."
                    self.lastError = nil
                } else if finished.terminationStatus == 0 {
                    self.progress = 1.0
                    self.phaseLabel = "Ready"
                    self.statusText = targetEngine.map { "\($0.displayName) installed and verified." } ?? "Setup complete."
                    self.lastError = nil
                } else {
                    let tail = self.logLines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
                    self.lastError = tail ?? "Download exited with status \(finished.terminationStatus)."
                    self.phaseLabel = "Failed"
                    self.statusText = "Download failed."
                }
                self.activeEngine = nil
                self.refreshEnvironment()
            }
        }

        do {
            try proc.run()
            process = proc
        } catch {
            isRunning = false
            isCancelling = false
            activeEngine = nil
            phaseLabel = "Failed"
            lastExitCode = 1
            lastError = "Failed to start setup: \(error.localizedDescription)"
            logLines.append(lastError!)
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
