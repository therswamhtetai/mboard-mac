import Foundation

public actor WorkerBackedTranslationEngine: TextTranslating {
    private let client: LocalASRWorkerClient
    private let modelDirOverride: URL?
    private let displayName: String

    public init(
        client: LocalASRWorkerClient = .shared,
        modelDirOverride: URL? = nil,
        displayName: String = "MyanmarTranslator-210M-Pro"
    ) {
        self.client = client
        self.modelDirOverride = modelDirOverride
        self.displayName = displayName
    }

    public func readiness() async -> EngineReadiness {
        let paths = await client.currentPaths()
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: paths.pythonURL.path) else {
            return EngineReadiness(
                ready: false,
                summary: "Runtime not installed",
                detail: "Run setup to create the local Python MLX environment."
            )
        }

        let targetDir = modelDirOverride ?? paths.modelsRootURL.appendingPathComponent("myanmar-translator-210m-pro", isDirectory: true)
        let weightsURL = targetDir.appendingPathComponent("model.safetensors", isDirectory: false)
        let tokURL = targetDir.appendingPathComponent("tokenizer.model", isDirectory: false)
        let cfgURL = targetDir.appendingPathComponent("config.json", isDirectory: false)

        if fm.fileExists(atPath: weightsURL.path),
           fm.fileExists(atPath: tokURL.path),
           fm.fileExists(atPath: cfgURL.path) {
            return EngineReadiness(ready: true, summary: "Ready (\(displayName) · MLX)")
        }

        return EngineReadiness(
            ready: false,
            summary: "Not installed",
            detail: "Download freococo/MyanmarTranslator-210M-Pro in Models."
        )
    }

    public func warmUp() async throws {
        let paths = await client.currentPaths()
        let targetDir = modelDirOverride ?? paths.modelsRootURL.appendingPathComponent("myanmar-translator-210m-pro", isDirectory: true)
        _ = try await client.warmup(
            engine: "myanmar_translator",
            modelDir: targetDir.path
        )
    }

    public func translate(_ text: String, direction: TranslationDirection) async throws -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranslationError.emptyResult
        }

        let ready = await readiness()
        guard ready.ready else {
            throw TranslationError.notInstalled(ready.detail ?? ready.summary)
        }

        let paths = await client.currentPaths()
        let targetDir = modelDirOverride ?? paths.modelsRootURL.appendingPathComponent("myanmar-translator-210m-pro", isDirectory: true)

        let resp: WorkerResponse
        do {
            resp = try await client.translate(
                text: trimmed,
                direction: direction.rawValue,
                modelDir: targetDir.path,
                numBeams: 2,
                timeoutSeconds: 90
            )
        } catch {
            throw TranslationError.workerFailed(error.localizedDescription)
        }

        let output = (resp.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            throw TranslationError.emptyResult
        }

        return TranslationResult(
            text: output,
            directionUsed: resp.direction ?? direction.rawValue,
            modelUsed: displayName,
            latencyMilliseconds: resp.infer_ms ?? resp.elapsed_ms ?? 0
        )
    }
}

public enum TranslationEngineFactory {
    public static func makeTranslator(
        settings: AppSettings,
        workerClient: LocalASRWorkerClient = .shared
    ) -> any TextTranslating {
        if let custom = settings.activeCustomTranslationModel,
           let path = custom.localPath,
           !path.isEmpty {
            return WorkerBackedTranslationEngine(
                client: workerClient,
                modelDirOverride: URL(fileURLWithPath: path, isDirectory: true),
                displayName: custom.name
            )
        }
        return WorkerBackedTranslationEngine(
            client: workerClient,
            modelDirOverride: MBoardPaths.translatorModelDirectory,
            displayName: "MyanmarTranslator-210M-Pro"
        )
    }
}
