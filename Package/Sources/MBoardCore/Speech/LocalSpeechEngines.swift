import Foundation

/// Shared local engine implementation backed by `LocalASRWorkerClient`.
public actor WorkerBackedSpeechEngine: SpeechEngine {
    public let kind: SpeechEngineKind
    public let supportsLivePreview: Bool
    public let minimumPreviewIntervalSeconds: Double

    private let client: LocalASRWorkerClient
    private let engineKey: String
    private let modelDirOverride: URL?
    private let displayNameOverride: String?
    private var previewInFlight = false

    public init(
        kind: SpeechEngineKind,
        client: LocalASRWorkerClient = .shared,
        supportsLivePreview: Bool = true,
        minimumPreviewIntervalSeconds: Double = 1.25,
        modelDirOverride: URL? = nil,
        displayNameOverride: String? = nil
    ) {
        self.kind = kind
        self.client = client
        self.engineKey = kind.workerEngineName ?? "nara"
        self.supportsLivePreview = supportsLivePreview
        self.minimumPreviewIntervalSeconds = minimumPreviewIntervalSeconds
        self.modelDirOverride = modelDirOverride
        self.displayNameOverride = displayNameOverride
    }

    public func readiness() async -> EngineReadiness {
        let paths = await client.currentPaths()
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: paths.pythonURL.path) else {
            return EngineReadiness(
                ready: false,
                summary: "Runtime not installed",
                detail: "Run setup to create the local Python ASR environment."
            )
        }

        switch kind {
        case .naraSAR:
            let baseDir = modelDirOverride ?? paths.modelsRootURL.appendingPathComponent("nara-sar", isDirectory: true)
            let modelFile = baseDir
                .appendingPathComponent("onnx", isDirectory: true)
                .appendingPathComponent("acoustic.onnx")
            let lmFile = baseDir.appendingPathComponent("language.lm")
            if fm.fileExists(atPath: modelFile.path), fm.fileExists(atPath: lmFile.path) {
                let label = displayNameOverride ?? "Nara SAR · ~429 MB"
                return EngineReadiness(ready: true, summary: "Ready (\(label))")
            }
            return EngineReadiness(
                ready: false,
                summary: "Not installed",
                detail: modelDirOverride == nil ? "Download YeeNyunn/nara-sar in Models." : "Missing Nara SAR files in \(baseDir.lastPathComponent)."
            )

        case .rajLocalMLX:
            let baseDir = modelDirOverride ?? paths.modelsRootURL.appendingPathComponent("raj-0.6b-mlx", isDirectory: true)
            let hasSafetensors: Bool = {
                if fm.fileExists(atPath: baseDir.appendingPathComponent("model.safetensors").path) {
                    return true
                }
                let contents = (try? fm.contentsOfDirectory(atPath: baseDir.path)) ?? []
                return contents.contains { $0.hasSuffix(".safetensors") }
            }()
            if hasSafetensors {
                let label = displayNameOverride ?? "Raj-0.6B MLX · ~970 MB"
                return EngineReadiness(ready: true, summary: "Ready (\(label))")
            }
            return EngineReadiness(
                ready: false,
                summary: "Not installed",
                detail: modelDirOverride == nil ? "Download aungzaythant/Raj-0.6B in Models." : "Missing MLX safetensors in \(baseDir.lastPathComponent)."
            )

        case .freococoBurmeseOnly:
            if let overrideDir = modelDirOverride {
                let contents = (try? fm.contentsOfDirectory(atPath: overrideDir.path)) ?? []
                guard contents.contains(where: { $0.hasSuffix(".onnx") }) else {
                    return EngineReadiness(
                        ready: false,
                        summary: "Not installed",
                        detail: "Missing .onnx weights in \(overrideDir.lastPathComponent)."
                    )
                }
                let hasCustomVocab = contents.contains(where: { $0.contains("vocab") && $0.hasSuffix(".json") })
                let hasBundledVocab = paths.freococoVocabURL.map { fm.fileExists(atPath: $0.path) } ?? false
                guard hasCustomVocab || hasBundledVocab else {
                    return EngineReadiness(
                        ready: false,
                        summary: "Vocab missing",
                        detail: "Vocabulary JSON missing for \(overrideDir.lastPathComponent)."
                    )
                }
                return EngineReadiness(ready: true, summary: "Ready (\(displayNameOverride ?? overrideDir.lastPathComponent))")
            }

            let onnxFile = paths.modelsRootURL
                .appendingPathComponent("freococo", isDirectory: true)
                .appendingPathComponent("freococo.onnx")
            guard fm.fileExists(atPath: onnxFile.path) else {
                return EngineReadiness(
                    ready: false,
                    summary: "Not installed",
                    detail: "Download freococo.onnx in Models."
                )
            }
            guard let vocab = paths.freococoVocabURL, fm.fileExists(atPath: vocab.path) else {
                return EngineReadiness(
                    ready: false,
                    summary: "Vocab missing",
                    detail: "freococo_vocab.json missing from bundle."
                )
            }
            return EngineReadiness(ready: true, summary: "Ready (MBoard Original · 78 MB)")

        case .openRouterSTT:
            return EngineReadiness(ready: true, summary: "Cloud")
        }
    }

    public func warmUp() async throws {
        _ = try await client.warmup(
            engine: engineKey,
            modelDir: modelDirOverride?.path
        )
    }

    public func transcribePreview(wavData: Data) async throws -> String {
        guard !previewInFlight else { return "" }
        previewInFlight = true
        defer { previewInFlight = false }

        let resp = try await client.transcribe(
            engine: engineKey,
            wavData: wavData,
            modelDir: modelDirOverride?.path,
            isPreview: true,
            timeoutSeconds: 20
        )
        return ASRTextCleaner.cleanWorkerOutput(resp.text ?? "")
    }

    public func transcribeFinal(wavData: Data, audioDurationSeconds: Double) async throws -> RawTranscript {
        let resp = try await client.transcribe(
            engine: engineKey,
            wavData: wavData,
            modelDir: modelDirOverride?.path,
            timeoutSeconds: 90
        )
        let cleaned = ASRTextCleaner.cleanWorkerOutput(resp.text ?? "")
        guard !cleaned.isEmpty else {
            throw SpeechEngineError.emptyTranscript
        }
        return RawTranscript(
            text: cleaned,
            engine: kind,
            audioDurationSeconds: audioDurationSeconds,
            inferenceMilliseconds: resp.infer_ms ?? resp.elapsed_ms ?? 0,
            isMixedLanguageCapable: kind.supportsMixedEnglish
        )
    }

    public func unload() async {
        _ = await client.unload(engine: engineKey)
    }
}
