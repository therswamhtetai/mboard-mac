import Foundation

public enum SpeechEngineFactory {
    public static func makeEngine(
        settings: AppSettings,
        apiKeyProvider: @escaping @Sendable () -> String?,
        workerClient: LocalASRWorkerClient = .shared,
        session: URLSession = .shared
    ) -> any SpeechEngine {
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
        switch settings.speechEngine {
        case .naraSAR, .rajLocalMLX, .freococoBurmeseOnly:
            return makeEngine(
                settings: settings,
                apiKeyProvider: { keyStore.loadOpenRouterKey() },
                workerClient: workerClient,
                session: session
            )
        case .openRouterSTT:
            return OpenRouterSpeechEngine(
                modelID: settings.openRouterSTTModel,
                glossary: settings.customGlossary,
                keyResultProvider: { keyStore.loadOpenRouterKeyResult() },
                session: session
            )
        }
    }
}
