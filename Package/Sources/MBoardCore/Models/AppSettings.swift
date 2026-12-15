import Foundation

public struct ModelPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let note: String

    public init(id: String, label: String, note: String) {
        self.id = id
        self.label = label
        self.note = note
    }
}

public enum EnhancementFidelityMode: String, Codable, Equatable, Sendable {
    case strictCleanup
    case preserveContentWithFormatting
    case customInstructions
}

public enum EnhancementPreset: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case cleanup
    case paragraphs
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cleanup: return "Cleanup"
        case .paragraphs: return "Paragraphs"
        case .custom: return "Custom"
        }
    }

    public var subtitle: String {
        switch self {
        case .cleanup:
            return "Remove fillers and fix spacing while keeping your exact wording and mixed Burmese/English script."
        case .paragraphs:
            return "Clean fillers and break longer speech into readable paragraphs without translating or adding facts."
        case .custom:
            return "Apply your own enhancement instructions below to every transcript."
        }
    }

    public var fidelityMode: EnhancementFidelityMode {
        switch self {
        case .cleanup: return .strictCleanup
        case .paragraphs: return .preserveContentWithFormatting
        case .custom: return .customInstructions
        }
    }

    public var builtInInstructions: String? {
        switch self {
        case .cleanup:
            return nil
        case .paragraphs:
            return "Clean fillers and stutters, fix punctuation and spacing, and organize longer transcripts into clean, natural paragraphs separated by blank lines. Do not translate scripts or add new information."
        case .custom:
            return nil
        }
    }
}

public struct DisplayAnchor: Codable, Equatable, Sendable {
    public var xOffsetFromCenter: Double
    public var bottomInset: Double

    public init(xOffsetFromCenter: Double = 0, bottomInset: Double = 12) {
        self.xOffsetFromCenter = xOffsetFromCenter
        self.bottomInset = bottomInset
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 3
    public static let defaultCustomEnhancementInstructions =
        "Clean up Burmese and English filler words, fix punctuation and spacing, keep mixed Burmese and English naturally without translating, and format clearly for pasting."

    public var settingsSchemaVersion: Int
    public var triggerMode: TriggerMode
    public var hotKey: HotKeyBinding
    public var singleModifierTrigger: SingleModifierTrigger
    public var pushToTalkMinHoldMs: Int
    public var speechEngine: SpeechEngineKind
    public var livePreviewEnabled: Bool
    public var autoPasteEnabled: Bool
    public var terminalMultilineCopyOnly: Bool
    public var showIdleIndicator: Bool
    public var playFeedbackSounds: Bool
    public var selectedMicrophoneID: String?

    public var openRouterSTTModel: String
    public var enhancerEnabled: Bool
    public var openRouterEnhancerModel: String
    public var enhancerTimeoutSeconds: Double
    public var localRuleFallbackEnabled: Bool
    public var enhancementPreset: EnhancementPreset
    public var customEnhancementInstructions: String
    public var customGlossary: [String]
    public var displayAnchors: [String: DisplayAnchor]
    public var hasCompletedOnboarding: Bool

    public var offlineTranslationEnabled: Bool
    public var translationDirection: TranslationDirection
    public var customModels: [CustomModelEntry]
    public var activeCustomSpeechModelID: String?
    public var activeCustomTranslationModelID: String?

    public var activeCustomSpeechModel: CustomModelEntry? {
        guard let id = activeCustomSpeechModelID else { return nil }
        return customModels.first(where: { $0.id == id && $0.role == .speech })
    }

    public var activeCustomTranslationModel: CustomModelEntry? {
        guard let id = activeCustomTranslationModelID else { return nil }
        return customModels.first(where: { $0.id == id && $0.role == .translation })
    }

    public var activeSpeechDisplayName: String {
        activeCustomSpeechModel?.name ?? speechEngine.displayName
    }

    public var activeTranslationDisplayName: String {
        activeCustomTranslationModel?.name ?? "MyanmarTranslator-210M-Pro"
    }

    public var usesLocalSpeech: Bool {
        if let custom = activeCustomSpeechModel {
            return custom.format.isLocal
        }
        return speechEngine.isLocal
    }

    public var effectiveEnhancementInstructions: String? {
        switch enhancementPreset {
        case .cleanup:
            return nil
        case .paragraphs:
            return enhancementPreset.builtInInstructions
        case .custom:
            let trimmed = customEnhancementInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    public init(
        settingsSchemaVersion: Int = AppSettings.currentSchemaVersion,
        triggerMode: TriggerMode = .toggle,
        hotKey: HotKeyBinding = .defaultBinding,
        singleModifierTrigger: SingleModifierTrigger = .none,
        pushToTalkMinHoldMs: Int = 150,
        speechEngine: SpeechEngineKind = .naraSAR,
        livePreviewEnabled: Bool = true,
        autoPasteEnabled: Bool = true,
        terminalMultilineCopyOnly: Bool = true,
        showIdleIndicator: Bool = true,
        playFeedbackSounds: Bool = true,
        selectedMicrophoneID: String? = nil,
        openRouterSTTModel: String = "elevenlabs/scribe-v2",
        enhancerEnabled: Bool = false,
        openRouterEnhancerModel: String = "google/gemini-2.5-flash-lite",
        enhancerTimeoutSeconds: Double = 12.0,
        localRuleFallbackEnabled: Bool = true,
        enhancementPreset: EnhancementPreset = .cleanup,
        customEnhancementInstructions: String = AppSettings.defaultCustomEnhancementInstructions,
        customGlossary: [String] = [],
        displayAnchors: [String: DisplayAnchor] = [:],
        hasCompletedOnboarding: Bool = false,
        offlineTranslationEnabled: Bool = false,
        translationDirection: TranslationDirection = .burmeseToEnglish,
        customModels: [CustomModelEntry] = [],
        activeCustomSpeechModelID: String? = nil,
        activeCustomTranslationModelID: String? = nil
    ) {
        self.settingsSchemaVersion = settingsSchemaVersion
        self.triggerMode = triggerMode
        self.hotKey = hotKey
        self.singleModifierTrigger = singleModifierTrigger
        self.pushToTalkMinHoldMs = pushToTalkMinHoldMs
        self.speechEngine = speechEngine
        self.livePreviewEnabled = livePreviewEnabled
        self.autoPasteEnabled = autoPasteEnabled
        self.terminalMultilineCopyOnly = terminalMultilineCopyOnly
        self.showIdleIndicator = showIdleIndicator
        self.playFeedbackSounds = playFeedbackSounds
        self.selectedMicrophoneID = selectedMicrophoneID
        self.openRouterSTTModel = openRouterSTTModel
        self.enhancerEnabled = enhancerEnabled
        self.openRouterEnhancerModel = openRouterEnhancerModel
        self.enhancerTimeoutSeconds = enhancerTimeoutSeconds
        self.localRuleFallbackEnabled = localRuleFallbackEnabled
        self.enhancementPreset = enhancementPreset
        self.customEnhancementInstructions = customEnhancementInstructions
        self.customGlossary = customGlossary
        self.displayAnchors = displayAnchors
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.offlineTranslationEnabled = offlineTranslationEnabled
        self.translationDirection = translationDirection
        self.customModels = customModels
        self.activeCustomSpeechModelID = activeCustomSpeechModelID
        self.activeCustomTranslationModelID = activeCustomTranslationModelID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = (try? c.decodeIfPresent(Int.self, forKey: .settingsSchemaVersion)) ?? 1
        let defaults = AppSettings()

        self.triggerMode = (try? c.decodeIfPresent(TriggerMode.self, forKey: .triggerMode)) ?? defaults.triggerMode
        self.hotKey = (try? c.decodeIfPresent(HotKeyBinding.self, forKey: .hotKey)) ?? defaults.hotKey
        self.singleModifierTrigger = (try? c.decodeIfPresent(SingleModifierTrigger.self, forKey: .singleModifierTrigger)) ?? defaults.singleModifierTrigger
        self.pushToTalkMinHoldMs = (try? c.decodeIfPresent(Int.self, forKey: .pushToTalkMinHoldMs)) ?? defaults.pushToTalkMinHoldMs
        self.speechEngine = (try? c.decodeIfPresent(SpeechEngineKind.self, forKey: .speechEngine)) ?? defaults.speechEngine
        self.livePreviewEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .livePreviewEnabled)) ?? defaults.livePreviewEnabled
        self.autoPasteEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .autoPasteEnabled)) ?? defaults.autoPasteEnabled
        self.terminalMultilineCopyOnly = (try? c.decodeIfPresent(Bool.self, forKey: .terminalMultilineCopyOnly)) ?? defaults.terminalMultilineCopyOnly

        // v3 introduces the minimal monochrome home-bar idle indicator enabled by default.
        if decodedVersion < 3 {
            self.showIdleIndicator = true
        } else {
            self.showIdleIndicator = (try? c.decodeIfPresent(Bool.self, forKey: .showIdleIndicator)) ?? defaults.showIdleIndicator
        }

        self.playFeedbackSounds = (try? c.decodeIfPresent(Bool.self, forKey: .playFeedbackSounds)) ?? defaults.playFeedbackSounds
        self.selectedMicrophoneID = try? c.decodeIfPresent(String.self, forKey: .selectedMicrophoneID)
        self.openRouterSTTModel = (try? c.decodeIfPresent(String.self, forKey: .openRouterSTTModel)) ?? defaults.openRouterSTTModel

        // Legacy v1 settings defaulted enhancerEnabled=true before explicit consent was required;
        // reset to opt-in (false) on migration while preserving explicit opt-ins from v2+.
        if decodedVersion < 2 {
            self.enhancerEnabled = false
        } else {
            self.enhancerEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .enhancerEnabled)) ?? false
        }

        self.settingsSchemaVersion = decodedVersion
        self.openRouterEnhancerModel = (try? c.decodeIfPresent(String.self, forKey: .openRouterEnhancerModel)) ?? defaults.openRouterEnhancerModel
        self.enhancerTimeoutSeconds = (try? c.decodeIfPresent(Double.self, forKey: .enhancerTimeoutSeconds)) ?? defaults.enhancerTimeoutSeconds
        self.localRuleFallbackEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .localRuleFallbackEnabled)) ?? defaults.localRuleFallbackEnabled
        self.enhancementPreset = (try? c.decodeIfPresent(EnhancementPreset.self, forKey: .enhancementPreset)) ?? defaults.enhancementPreset
        self.customEnhancementInstructions = (try? c.decodeIfPresent(String.self, forKey: .customEnhancementInstructions)) ?? defaults.customEnhancementInstructions
        self.customGlossary = (try? c.decodeIfPresent([String].self, forKey: .customGlossary)) ?? defaults.customGlossary
        self.displayAnchors = (try? c.decodeIfPresent([String: DisplayAnchor].self, forKey: .displayAnchors)) ?? defaults.displayAnchors
        self.hasCompletedOnboarding = (try? c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding)) ?? false
        self.offlineTranslationEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .offlineTranslationEnabled)) ?? false
        self.translationDirection = (try? c.decodeIfPresent(TranslationDirection.self, forKey: .translationDirection)) ?? .burmeseToEnglish
        self.customModels = (try? c.decodeIfPresent([CustomModelEntry].self, forKey: .customModels)) ?? []
        self.activeCustomSpeechModelID = try? c.decodeIfPresent(String.self, forKey: .activeCustomSpeechModelID)
        self.activeCustomTranslationModelID = try? c.decodeIfPresent(String.self, forKey: .activeCustomTranslationModelID)
    }

    public static let curatedSTTModels: [ModelPreset] = [
        ModelPreset(id: "elevenlabs/scribe-v2", label: "ElevenLabs Scribe v2", note: "Explicit Burmese + English support"),
        ModelPreset(id: "google/gemini-3.5-transcribe", label: "Google Gemini 3.5 Transcribe", note: "Fast multilingual STT"),
        ModelPreset(id: "openai/gpt-4o-transcribe", label: "OpenAI GPT-4o Transcribe", note: "High-accuracy multilingual"),
        ModelPreset(id: "openai/whisper-large-v3-turbo", label: "Whisper Large v3 Turbo", note: "Low-cost multilingual baseline"),
    ]

    public static let curatedEnhancerModels: [ModelPreset] = [
        ModelPreset(id: "google/gemini-2.5-flash-lite", label: "Gemini 2.5 Flash Lite", note: "Fastest & lowest cost ($0.10/M in)"),
        ModelPreset(id: "google/gemini-3.5-flash-lite", label: "Gemini 3.5 Flash Lite", note: "Strong multilingual cleanup"),
        ModelPreset(id: "google/gemini-3-flash-preview", label: "Gemini 3 Flash Preview", note: "Higher reasoning fidelity"),
        ModelPreset(id: "openai/gpt-4o-mini", label: "GPT-4o Mini", note: "Reliable structured editing"),
        ModelPreset(id: "anthropic/claude-haiku-4.5", label: "Claude Haiku 4.5", note: "Careful instruction following"),
    ]
}

public enum MBoardPaths {
    public static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("MBoard", isDirectory: true)
    }

    public static var venvPythonURL: URL {
        applicationSupportDirectory
            .appendingPathComponent("asr-venv", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("python", isDirectory: false)
    }

    public static var modelsDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("models", isDirectory: true)
    }

    public static var naraModelDirectory: URL {
        modelsDirectory.appendingPathComponent("nara-sar", isDirectory: true)
    }

    public static var rajModelDirectory: URL {
        modelsDirectory.appendingPathComponent("raj-0.6b-mlx", isDirectory: true)
    }

    public static var freococoModelFileURL: URL {
        modelsDirectory
            .appendingPathComponent("freococo", isDirectory: true)
            .appendingPathComponent("freococo.onnx", isDirectory: false)
    }

    public static var translatorModelDirectory: URL {
        modelsDirectory.appendingPathComponent("myanmar-translator-210m-pro", isDirectory: true)
    }

    public static var customModelsDirectory: URL {
        modelsDirectory.appendingPathComponent("custom", isDirectory: true)
    }

    public static func customModelDirectory(id: String) -> URL {
        let safe = id
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let folderName = safe.isEmpty ? UUID().uuidString : safe
        return customModelsDirectory.appendingPathComponent(folderName, isDirectory: true)
    }

    public static func modelDirectory(for kind: SpeechEngineKind) -> URL? {
        switch kind {
        case .naraSAR: return naraModelDirectory
        case .rajLocalMLX: return rajModelDirectory
        case .freococoBurmeseOnly: return modelsDirectory.appendingPathComponent("freococo", isDirectory: true)
        case .openRouterSTT: return nil
        }
    }

    public static func directorySizeBytes(at url: URL) -> UInt64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }
            total += UInt64(max(0, size))
        }
        return total
    }

    public static var historyFileURL: URL {
        applicationSupportDirectory.appendingPathComponent("history.json", isDirectory: false)
    }
}

@MainActor
public final class SettingsStore {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "com.mboard.mac.settings.v1") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: key),
              var decoded = try? JSONDecoder().decode(AppSettings.self, from: data)
        else {
            return AppSettings()
        }
        if decoded.settingsSchemaVersion < AppSettings.currentSchemaVersion {
            decoded.settingsSchemaVersion = AppSettings.currentSchemaVersion
            save(decoded)
        }
        return decoded
    }

    public func save(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }
}
