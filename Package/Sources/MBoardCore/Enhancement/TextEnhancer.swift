import Foundation

public enum EnhancementError: LocalizedError, Equatable, Sendable {
    case apiKeyMissing
    case invalidResponse(String)
    case apiError(statusCode: Int, message: String)
    case emptyOutput

    public var errorDescription: String? {
        switch self {
        case .apiKeyMissing:
            return "OpenRouter API key missing"
        case .invalidResponse(let msg):
            return msg
        case .apiError(let code, let msg):
            return "OpenRouter (\(code)): \(msg)"
        case .emptyOutput:
            return "OpenRouter returned an empty response."
        }
    }
}

public struct ConnectionTestResult: Equatable, Sendable {
    public let ok: Bool
    public let latencyMs: Double
    public let message: String

    public init(ok: Bool, latencyMs: Double, message: String) {
        self.ok = ok
        self.latencyMs = latencyMs
        self.message = message
    }
}

public protocol TextEnhancer: Sendable {
    func enhance(rawTranscript: String, glossary: [String]) async throws -> EnhancementResult
    func enhance(
        rawTranscript: String,
        glossary: [String],
        customInstructions: String?
    ) async throws -> EnhancementResult
}

public extension TextEnhancer {
    func enhance(
        rawTranscript: String,
        glossary: [String],
        customInstructions: String?
    ) async throws -> EnhancementResult {
        try await enhance(rawTranscript: rawTranscript, glossary: glossary)
    }
}
