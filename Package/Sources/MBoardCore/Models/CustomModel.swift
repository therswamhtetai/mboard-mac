import Foundation

public enum CustomModelRole: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case speech
    case translation
    case enhancement

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .speech: return "Speech-to-Text"
        case .translation: return "Translation"
        case .enhancement: return "Enhancement"
        }
    }
}

public enum CustomModelFormat: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case myanmarTranslatorMLX = "myanmar_translator_mlx"
    case mlxQwen3ASR = "mlx_qwen3_asr"
    case naraSAR = "nara_sar"
    case ctcONNX = "ctc_onnx"
    case openRouterCloud = "openrouter_cloud"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .myanmarTranslatorMLX: return "MyanmarTranslator (MLX)"
        case .mlxQwen3ASR: return "Qwen3-ASR (MLX)"
        case .naraSAR: return "Nara SAR (ONNX)"
        case .ctcONNX: return "Burmese CTC (ONNX)"
        case .openRouterCloud: return "OpenRouter Cloud"
        }
    }

    public var defaultRole: CustomModelRole {
        switch self {
        case .myanmarTranslatorMLX: return .translation
        case .mlxQwen3ASR, .naraSAR, .ctcONNX: return .speech
        case .openRouterCloud: return .speech
        }
    }

    public var workerEngineName: String? {
        switch self {
        case .myanmarTranslatorMLX: return "myanmar_translator"
        case .mlxQwen3ASR: return "raj"
        case .naraSAR: return "nara"
        case .ctcONNX: return "freococo"
        case .openRouterCloud: return nil
        }
    }

    public var isLocal: Bool {
        self != .openRouterCloud
    }

    public var supportsMixedEnglish: Bool {
        self != .ctcONNX
    }
}

public enum CustomModelSource: Codable, Equatable, Sendable {
    case huggingFace(repoID: String, revision: String, subdir: String?)
    case localFolder(path: String)
    case openRouter(slug: String)

    public var summaryLabel: String {
        switch self {
        case .huggingFace(let repoID, _, let subdir):
            if let subdir, !subdir.isEmpty {
                return "\(repoID)/\(subdir)"
            }
            return repoID
        case .localFolder(let path):
            return URL(fileURLWithPath: path).lastPathComponent
        case .openRouter(let slug):
            return slug
        }
    }
}

public struct CustomModelEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var role: CustomModelRole
    public var format: CustomModelFormat
    public var source: CustomModelSource
    public var localPath: String?
    public var sizeBytes: UInt64?
    public var addedAt: Date
    public var isManagedByApp: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        role: CustomModelRole,
        format: CustomModelFormat,
        source: CustomModelSource,
        localPath: String? = nil,
        sizeBytes: UInt64? = nil,
        addedAt: Date = Date(),
        isManagedByApp: Bool = false
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.format = format
        self.source = source
        self.localPath = localPath
        self.sizeBytes = sizeBytes
        self.addedAt = addedAt
        self.isManagedByApp = isManagedByApp
    }
}

public enum TranslationDirection: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case burmeseToEnglish = "my2en"
    case englishToBurmese = "en2my"
    case auto = "auto"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .burmeseToEnglish: return "Burmese → English"
        case .englishToBurmese: return "English → Burmese"
        case .auto: return "Auto-Detect"
        }
    }

    public var shortLabel: String {
        switch self {
        case .burmeseToEnglish: return "MY → EN"
        case .englishToBurmese: return "EN → MY"
        case .auto: return "Auto"
        }
    }
}

public struct TranslationResult: Equatable, Sendable {
    public let text: String
    public let directionUsed: String
    public let modelUsed: String
    public let latencyMilliseconds: Double

    public init(
        text: String,
        directionUsed: String,
        modelUsed: String,
        latencyMilliseconds: Double
    ) {
        self.text = text
        self.directionUsed = directionUsed
        self.modelUsed = modelUsed
        self.latencyMilliseconds = latencyMilliseconds
    }
}

public enum TranslationError: LocalizedError, Equatable, Sendable {
    case notInstalled(String)
    case workerFailed(String)
    case emptyResult

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let msg):
            return msg
        case .workerFailed(let msg):
            return "Translation failed: \(msg)"
        case .emptyResult:
            return "Translator returned no text."
        }
    }
}

public protocol TextTranslating: Sendable {
    func readiness() async -> EngineReadiness
    func warmUp() async throws
    func translate(_ text: String, direction: TranslationDirection) async throws -> TranslationResult
}
