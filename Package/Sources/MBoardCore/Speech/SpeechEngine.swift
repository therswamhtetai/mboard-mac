import Foundation

public enum SpeechEngineError: LocalizedError, Equatable, Sendable {
    case runtimeNotInstalled(String)
    case modelNotInstalled(String)
    case apiKeyMissing
    case invalidResponse(String)
    case apiError(statusCode: Int, message: String)
    case workerFailed(String)
    case workerTimedOut
    case emptyTranscript

    public var errorDescription: String? {
        switch self {
        case .runtimeNotInstalled(let msg):
            return msg
        case .modelNotInstalled(let msg):
            return msg
        case .apiKeyMissing:
            return "Add your OpenRouter API key in Enhancement."
        case .invalidResponse(let msg):
            return msg
        case .apiError(let code, let msg):
            return "OpenRouter (\(code)): \(msg)"
        case .workerFailed(let msg):
            return msg
        case .workerTimedOut:
            return "Local transcription timed out."
        case .emptyTranscript:
            return "No speech recognized."
        }
    }
}

public protocol SpeechEngine: Sendable {
    var kind: SpeechEngineKind { get }
    var supportsLivePreview: Bool { get }
    var minimumPreviewIntervalSeconds: Double { get }
    func readiness() async -> EngineReadiness
    func warmUp() async throws
    func transcribePreview(wavData: Data) async throws -> String
    func transcribeFinal(wavData: Data, audioDurationSeconds: Double) async throws -> RawTranscript
    func unload() async
}

public enum ASRTextCleaner {
    /// Strips any leading `language <lang><asr_text>` tag emitted by Qwen3-ASR / Raj models.
    public static func cleanWorkerOutput(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(
            of: #"^\s*language\s+[^<]*<asr_text>\s*"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            return String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }
}
