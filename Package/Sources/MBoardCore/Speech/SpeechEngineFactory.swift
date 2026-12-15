import Foundation

public enum SpeechEngineFactory {
    public static func makeEngine(
        settings: AppSettings,
        apiKeyProvider: @escaping @Sendable () -> String?,
        workerClient: LocalASRWorkerClient = .shared,
        session: URLSession = .shared
    ) -> any SpeechEngine {
        if let custom = settings.activeCustomSpeechModel {
            switch custom.format {
            case .mlxQwen3ASR:
                return WorkerBackedSpeechEngine(
                    kind: .rajLocalMLX,
                    client: workerClient,
                    supportsLivePreview: settings.livePreviewEnabled,
                    minimumPreviewIntervalSeconds: 1.5,
                    modelDirOverride: custom.localPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                    displayNameOverride: custom.name
                )
            case .naraSAR:
                return WorkerBackedSpeechEngine(
                    kind: .naraSAR,
                    client: workerClient,
                    supportsLivePreview: settings.livePreviewEnabled,
                    minimumPreviewIntervalSeconds: 1.1,
                    modelDirOverride: custom.localPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                    displayNameOverride: custom.name
                )
            case .ctcONNX:
                return WorkerBackedSpeechEngine(
                    kind: .freococoBurmeseOnly,
                    client: workerClient,
                    supportsLivePreview: settings.livePreviewEnabled,
                    minimumPreviewIntervalSeconds: 0.9,
                    modelDirOverride: custom.localPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                    displayNameOverride: custom.name
                )
            case .openRouterCloud:
                let slug: String
                if case .openRouter(let s) = custom.source {
                    slug = s
                } else {
                    slug = settings.openRouterSTTModel
                }
                return OpenRouterSpeechEngine(
                    modelID: slug,
                    glossary: settings.customGlossary,
                    apiKeyProvider: apiKeyProvider,
                    session: session
                )
            case .myanmarTranslatorMLX:
                break
            }
        }

        switch settings.speechEngine {
        case .naraSAR:
            return WorkerBackedSpeechEngine(
                kind: .naraSAR,
                client: workerClient,
                supportsLivePreview: settings.livePreviewEnabled,
                minimumPreviewIntervalSeconds: 1.1
            )
        case .rajLocalMLX:
            return WorkerBackedSpeechEngine(
                kind: .rajLocalMLX,
                client: workerClient,
                supportsLivePreview: settings.livePreviewEnabled,
                minimumPreviewIntervalSeconds: 1.5
            )
        case .freococoBurmeseOnly:
            return WorkerBackedSpeechEngine(
                kind: .freococoBurmeseOnly,
                client: workerClient,
                supportsLivePreview: settings.livePreviewEnabled,
                minimumPreviewIntervalSeconds: 0.9
            )
        case .openRouterSTT:
            return OpenRouterSpeechEngine(
                modelID: settings.openRouterSTTModel,
                glossary: settings.customGlossary,
                apiKeyProvider: apiKeyProvider,
                session: session
            )
        }
    }

    public static func makeEngine(
        settings: AppSettings,
        keyStore: any APIKeyStoring,
        workerClient: LocalASRWorkerClient = .shared,
        session: URLSession = .shared
    ) -> any SpeechEngine {
        if settings.activeCustomSpeechModel?.format == .openRouterCloud || settings.speechEngine == .openRouterSTT {
            if let custom = settings.activeCustomSpeechModel,
               case .openRouter(let slug) = custom.source {
                return OpenRouterSpeechEngine(
                    modelID: slug,
                    glossary: settings.customGlossary,
                    keyResultProvider: { keyStore.loadOpenRouterKeyResult() },
                    session: session
                )
            }
            if settings.activeCustomSpeechModel == nil && settings.speechEngine == .openRouterSTT {
                return OpenRouterSpeechEngine(
                    modelID: settings.openRouterSTTModel,
                    glossary: settings.customGlossary,
                    keyResultProvider: { keyStore.loadOpenRouterKeyResult() },
                    session: session
                )
            }
        }

        return makeEngine(
            settings: settings,
            apiKeyProvider: { keyStore.loadOpenRouterKey() },
            workerClient: workerClient,
            session: session
        )
    }
}
