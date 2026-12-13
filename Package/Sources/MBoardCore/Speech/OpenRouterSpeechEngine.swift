import Foundation

public struct OpenRouterSTTResponse: Decodable, Sendable {
    public let text: String?
    public let error: OpenRouterErrorEnvelope?
}

public struct OpenRouterErrorEnvelope: Decodable, Sendable {
    public let message: String?
    public let code: Int?
}

public actor OpenRouterSpeechEngine: SpeechEngine {
    public let kind: SpeechEngineKind = .openRouterSTT
    public let supportsLivePreview: Bool = false
    public let minimumPreviewIntervalSeconds: Double = 0

    private let modelID: String
    private let glossary: [String]
    private let keyResultProvider: @Sendable () -> Result<String?, KeychainError>
    private let session: URLSession
    private let endpoint: URL

    public init(
        modelID: String,
        glossary: [String] = [],
        apiKeyProvider: @escaping @Sendable () -> String?,
        session: URLSession = .shared,
        endpoint: URL = URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!
    ) {
        self.modelID = modelID
        self.glossary = glossary
        self.keyResultProvider = { .success(apiKeyProvider()) }
        self.session = session
        self.endpoint = endpoint
    }

    public init(
        modelID: String,
        glossary: [String] = [],
        keyResultProvider: @escaping @Sendable () -> Result<String?, KeychainError>,
        session: URLSession = .shared,
        endpoint: URL = URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!
    ) {
        self.modelID = modelID
        self.glossary = glossary
        self.keyResultProvider = keyResultProvider
        self.session = session
        self.endpoint = endpoint
    }

    public func readiness() async -> EngineReadiness {
        switch keyResultProvider() {
        case .failure(let err):
            return EngineReadiness(
                ready: false,
                summary: "Keychain read error",
                detail: err.localizedDescription
            )
        case .success(let raw):
            guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                return EngineReadiness(
                    ready: false,
                    summary: "API key required",
                    detail: "Add your OpenRouter API key in Settings → Enhancement."
                )
            }
            return EngineReadiness(ready: true, summary: "Ready (\(modelID))")
        }
    }

    public func warmUp() async throws {}

    public func transcribePreview(wavData: Data) async throws -> String {
        ""
    }

    public func transcribeFinal(wavData: Data, audioDurationSeconds: Double) async throws -> RawTranscript {
        let apiKey: String
        switch keyResultProvider() {
        case .failure(let err):
            throw SpeechEngineError.workerFailed(err.localizedDescription)
        case .success(let raw):
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                throw SpeechEngineError.apiKeyMissing
            }
            apiKey = trimmed
        }

        var body: [String: Any] = [
            "model": modelID,
            "input_audio": [
                "data": wavData.base64EncodedString(),
                "format": "wav",
            ],
            "temperature": 0,
        ]
        if !glossary.isEmpty {
            body["prompt"] = "Expected terms and names: " + glossary.joined(separator: ", ")
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://github.com/eimg/mboard", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("MBoard macOS", forHTTPHeaderField: "X-Title")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

        let started = ContinuousClock.now
        let (data, response) = try await session.data(for: request)
        let elapsed = started.duration(to: .now)
        let inferMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15

        guard let http = response as? HTTPURLResponse else {
            throw SpeechEngineError.invalidResponse("Unexpected non-HTTP response from OpenRouter.")
        }

        let decoded = try? JSONDecoder().decode(OpenRouterSTTResponse.self, from: data)
        if let envelopeError = decoded?.error?.message, !envelopeError.isEmpty {
            throw SpeechEngineError.apiError(statusCode: decoded?.error?.code ?? http.statusCode, message: envelopeError)
        }

        if !(200..<300).contains(http.statusCode) {
            let msg = String(data: data, encoding: .utf8)?.prefix(200).description
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw SpeechEngineError.apiError(statusCode: http.statusCode, message: msg)
        }

        guard let decoded else {
            throw SpeechEngineError.invalidResponse("Could not decode OpenRouter transcription JSON.")
        }
        let cleaned = ASRTextCleaner.cleanWorkerOutput(decoded.text ?? "")
        guard !cleaned.isEmpty else {
            throw SpeechEngineError.emptyTranscript
        }

        return RawTranscript(
            text: cleaned,
            engine: .openRouterSTT,
            audioDurationSeconds: audioDurationSeconds,
            inferenceMilliseconds: inferMs,
            isMixedLanguageCapable: true
        )
    }

    public func unload() async {}
}
