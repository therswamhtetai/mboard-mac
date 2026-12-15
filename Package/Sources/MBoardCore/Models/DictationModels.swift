import Foundation

public enum SpeechEngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case naraSAR = "nara_sar"
    case rajLocalMLX = "raj_local_mlx"
    case openRouterSTT = "openrouter_stt"
    case freococoBurmeseOnly = "freococo_burmese_only"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .naraSAR: return "Nara SAR (Local Mixed)"
        case .rajLocalMLX: return "Raj-0.6B (Local MLX)"
        case .openRouterSTT: return "OpenRouter Cloud STT"
        case .freococoBurmeseOnly: return "MBoard Original (freococo)"
        }
    }

    public var subtitle: String {
        switch self {
        case .naraSAR:
            return "Burmese + English CTC (~429 MB) · Audio stays on your Mac · Powered by Nara SAR"
        case .rajLocalMLX:
            return "Burmese + English Qwen3-ASR (~970 MB) · Metal GPU · Audio stays on your Mac"
        case .openRouterSTT:
            return "Cloud model · Sends audio to OpenRouter for transcription · No download required"
        case .freococoBurmeseOnly:
            return "Smallest local model (78 MB) · Burmese script only (no English words)"
        }
    }

    public var isLocal: Bool {
        self != .openRouterSTT
    }

    public var supportsMixedEnglish: Bool {
        self != .freococoBurmeseOnly
    }

    public var workerEngineName: String? {
        switch self {
        case .naraSAR: return "nara"
        case .rajLocalMLX: return "raj"
        case .freococoBurmeseOnly: return "freococo"
        case .openRouterSTT: return nil
        }
    }
}

public enum TriggerMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case toggle
    case pushToTalk = "push_to_talk"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .toggle: return "Toggle"
        case .pushToTalk: return "Push to Talk"
        }
    }

    public var description: String {
        switch self {
        case .toggle: return "Press once to start, press again to finish"
        case .pushToTalk: return "Hold shortcut while speaking, release to paste"
        }
    }
}

public enum SingleModifierTrigger: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case rightOption = "right_option"
    case rightCommand = "right_command"
    case fnGlobe = "fn_globe"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Disabled (Use Key Chord)"
        case .rightOption: return "Right Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        case .fnGlobe: return "Fn / Globe (🌐)"
        }
    }
}

public struct HotKeyBinding: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    /// Carbon modifier flags: cmdKey=256, shiftKey=512, optionKey=2048, controlKey=4096
    public var carbonModifiers: UInt32
    public var keyLabel: String

    public init(keyCode: UInt32, carbonModifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.keyLabel = keyLabel
    }

    /// Default chord: Option + Space
    public static let defaultBinding = HotKeyBinding(
        keyCode: 49,
        carbonModifiers: 2048,
        keyLabel: "Space"
    )

    public var displayTokens: [String] {
        var tokens: [String] = []
        if (carbonModifiers & 4096) != 0 { tokens.append("⌃") }
        if (carbonModifiers & 2048) != 0 { tokens.append("⌥") }
        if (carbonModifiers & 512) != 0 { tokens.append("⇧") }
        if (carbonModifiers & 256) != 0 { tokens.append("⌘") }
        tokens.append(keyLabel)
        return tokens
    }

    public var displayString: String {
        displayTokens.joined(separator: " ")
    }

    public var potentialSystemConflict: String? {
        // Common macOS reserved shortcuts
        if carbonModifiers == 256 && keyCode == 49 {
            return "⌘ Space typically opens Spotlight."
        }
        if carbonModifiers == 4096 && keyCode == 49 {
            return "⌃ Space typically switches macOS Input Sources."
        }
        if carbonModifiers == 256 && keyCode == 12 {
            return "⌘ Q quits the active app."
        }
        if carbonModifiers == 256 && keyCode == 13 {
            return "⌘ W closes the active window."
        }
        if carbonModifiers == 256 && keyCode == 9 {
            return "⌘ V conflicts with Paste."
        }
        if carbonModifiers == 256 && keyCode == 48 {
            return "⌘ Tab switches applications."
        }
        return nil
    }
}

public struct DictationSessionOverrides: Sendable {
    public let speechEngineOverride: SpeechEngineKind?
    public let disableRemoteEnhancement: Bool
    public let disableOfflineTranslation: Bool
    public let recordToHistory: Bool
    public let onSessionStarted: (@MainActor @Sendable (UUID) -> Void)?
    public let customDeliveryHandler: (@MainActor @Sendable (String) -> PasteOutcome)?

    public init(
        speechEngineOverride: SpeechEngineKind? = nil,
        disableRemoteEnhancement: Bool = false,
        disableOfflineTranslation: Bool = false,
        recordToHistory: Bool = true,
        onSessionStarted: (@MainActor @Sendable (UUID) -> Void)? = nil,
        customDeliveryHandler: (@MainActor @Sendable (String) -> PasteOutcome)? = nil
    ) {
        self.speechEngineOverride = speechEngineOverride
        self.disableRemoteEnhancement = disableRemoteEnhancement
        self.disableOfflineTranslation = disableOfflineTranslation
        self.recordToHistory = recordToHistory
        self.onSessionStarted = onSessionStarted
        self.customDeliveryHandler = customDeliveryHandler
    }
}

public enum CopyFallbackReason: String, Codable, Equatable, Sendable {
    case userPreference
    case focusChanged
    case unverifiableFocus
    case secureField
    case terminalMultiline
    case accessibilityDenied
    case clipboardProtected

    public var userMessage: String {
        switch self {
        case .userPreference: return "Copied"
        case .focusChanged: return "Copied · Focus changed"
        case .unverifiableFocus: return "Copied · Field unverified"
        case .secureField: return "Copied · Secure field"
        case .terminalMultiline: return "Copied · Multiline terminal"
        case .accessibilityDenied: return "Copied · Auto-paste unavailable"
        case .clipboardProtected: return "Clipboard protected"
        }
    }
}

public enum PasteOutcome: Codable, Equatable, Sendable {
    case pasted(appName: String?)
    case pasteSent(appName: String?)
    case copied(reason: CopyFallbackReason)
    case retained(reason: CopyFallbackReason)

    public var hudLabel: String {
        switch self {
        case .pasted:
            return "Pasted"
        case .pasteSent:
            return "Paste sent"
        case .copied(let reason):
            return reason.userMessage
        case .retained(let reason):
            switch reason {
            case .clipboardProtected: return "Clipboard protected"
            case .focusChanged: return "Focus changed"
            case .unverifiableFocus: return "Field unverified"
            case .secureField: return "Secure field"
            case .terminalMultiline: return "Multiline terminal"
            case .accessibilityDenied: return "Auto-paste unavailable"
            case .userPreference: return "Ready to copy"
            }
        }
    }

    public var shouldShowHUDToast: Bool {
        switch self {
        case .pasted, .pasteSent, .copied(.userPreference):
            return false
        case .copied, .retained:
            return true
        }
    }

    public var didAutoPaste: Bool {
        switch self {
        case .pasted, .pasteSent:
            return true
        case .copied, .retained:
            return false
        }
    }

    public var needsManualCopy: Bool {
        if case .retained = self { return true }
        return false
    }
}

public struct DictationErrorState: Equatable, Sendable {
    public let message: String
    public let rawTranscript: String?
    public let canRetryEnhancement: Bool

    public init(message: String, rawTranscript: String? = nil, canRetryEnhancement: Bool = false) {
        self.message = message
        self.rawTranscript = rawTranscript
        self.canRetryEnhancement = canRetryEnhancement
    }
}

public enum DictationPhase: Equatable, Sendable {
    case idle
    case recording(startedAt: Date)
    case transcribing
    case enhancing
    case translating
    case result(PasteOutcome)
    case noSpeech
    case error(DictationErrorState)

    public var isSessionActive: Bool {
        switch self {
        case .recording, .transcribing, .enhancing, .translating:
            return true
        case .idle, .result, .noSpeech, .error:
            return false
        }
    }
}

public struct RawTranscript: Equatable, Sendable {
    public let text: String
    public let engine: SpeechEngineKind
    public let audioDurationSeconds: Double
    public let inferenceMilliseconds: Double
    public let isMixedLanguageCapable: Bool

    public init(
        text: String,
        engine: SpeechEngineKind,
        audioDurationSeconds: Double,
        inferenceMilliseconds: Double,
        isMixedLanguageCapable: Bool
    ) {
        self.text = text
        self.engine = engine
        self.audioDurationSeconds = audioDurationSeconds
        self.inferenceMilliseconds = inferenceMilliseconds
        self.isMixedLanguageCapable = isMixedLanguageCapable
    }
}

public struct EnhancementResult: Equatable, Sendable {
    public let text: String
    public let modelUsed: String
    public let latencyMilliseconds: Double

    public init(text: String, modelUsed: String, latencyMilliseconds: Double) {
        self.text = text
        self.modelUsed = modelUsed
        self.latencyMilliseconds = latencyMilliseconds
    }
}

public struct FocusSnapshot: Equatable, Sendable {
    public let processID: Int32
    public let bundleIdentifier: String?
    public let appName: String?
    public let windowTitle: String?
    public let elementRole: String?
    public let isSecureField: Bool
    public let isTerminalApp: Bool
    public let hasVerifiedElement: Bool

    public init(
        processID: Int32,
        bundleIdentifier: String?,
        appName: String?,
        windowTitle: String? = nil,
        elementRole: String? = nil,
        isSecureField: Bool = false,
        isTerminalApp: Bool = false,
        hasVerifiedElement: Bool = true
    ) {
        self.processID = processID
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.windowTitle = windowTitle
        self.elementRole = elementRole
        self.isSecureField = isSecureField
        self.isTerminalApp = isTerminalApp
        self.hasVerifiedElement = hasVerifiedElement
    }
}

public struct AudioInputDevice: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isDefault: Bool

    public init(id: String, name: String, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

public struct EngineReadiness: Equatable, Sendable {
    public let ready: Bool
    public let summary: String
    public let detail: String?

    public init(ready: Bool, summary: String, detail: String? = nil) {
        self.ready = ready
        self.summary = summary
        self.detail = detail
    }
}

public struct DictationRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let rawText: String
    public let enhancedText: String
    public let durationSeconds: Double
    public let speechEngine: SpeechEngineKind
    public let enhancerModel: String?
    public let pasteOutcome: PasteOutcome
    public let targetAppName: String?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        rawText: String,
        enhancedText: String,
        durationSeconds: Double,
        speechEngine: SpeechEngineKind,
        enhancerModel: String?,
        pasteOutcome: PasteOutcome,
        targetAppName: String?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.rawText = rawText
        self.enhancedText = enhancedText
        self.durationSeconds = durationSeconds
        self.speechEngine = speechEngine
        self.enhancerModel = enhancerModel
        self.pasteOutcome = pasteOutcome
        self.targetAppName = targetAppName
    }
}
