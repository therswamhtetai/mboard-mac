import Combine
import Foundation

public enum FocusValidationResult: Equatable, Sendable {
    case verified
    case focusChanged
    case unverifiableFocus
    case secureField
    case accessibilityDenied
}

public protocol FocusCapturing: Sendable {
    @MainActor func captureSnapshot() -> FocusSnapshot?
    @MainActor func hasFocusChanged(since snapshot: FocusSnapshot?) -> Bool
    @MainActor func validateTargetForAutoPaste(since snapshot: FocusSnapshot?) -> FocusValidationResult
    @MainActor func captureFocusedValueFingerprint() -> String?
    @MainActor func didFocusedValueChange(since before: String?, insertedText: String) -> Bool
    @MainActor func endSession()
}

public extension FocusCapturing {
    @MainActor func validateTargetForAutoPaste(since snapshot: FocusSnapshot?) -> FocusValidationResult {
        guard let snapshot else { return .unverifiableFocus }
        if snapshot.isSecureField { return .secureField }
        if hasFocusChanged(since: snapshot) { return .focusChanged }
        return snapshot.hasVerifiedElement ? .verified : .unverifiableFocus
    }

    @MainActor func captureFocusedValueFingerprint() -> String? { nil }
    @MainActor func didFocusedValueChange(since before: String?, insertedText: String) -> Bool { false }
    @MainActor func endSession() {}
}

public protocol TextInserting: Sendable {
    @MainActor func insertText(
        _ text: String,
        initialFocus: FocusSnapshot?,
        focusValidation: @MainActor () -> FocusValidationResult,
        settings: AppSettings
    ) async -> PasteOutcome

    @MainActor func insertText(
        _ text: String,
        initialFocus: FocusSnapshot?,
        focusValidation: @MainActor () -> FocusValidationResult,
        beforePasteSnapshot: (@MainActor () -> String?)?,
        didValueChangeSince: (@MainActor (String?, String) -> Bool)?,
        settings: AppSettings
    ) async -> PasteOutcome

    @MainActor func copyToClipboard(_ text: String) -> Bool
}

public extension TextInserting {
    @MainActor func insertText(
        _ text: String,
        initialFocus: FocusSnapshot?,
        focusValidation: @MainActor () -> FocusValidationResult,
        beforePasteSnapshot: (@MainActor () -> String?)?,
        didValueChangeSince: (@MainActor (String?, String) -> Bool)?,
        settings: AppSettings
    ) async -> PasteOutcome {
        await insertText(
            text,
            initialFocus: initialFocus,
            focusValidation: focusValidation,
            settings: settings
        )
    }
}

public protocol SoundPlaying: Sendable {
    @MainActor func playStart()
    @MainActor func playStart(suppressForBluetoothInput: Bool)
    @MainActor func playStop()
    @MainActor func playSuccess()
    @MainActor func playError()
}

public extension SoundPlaying {
    @MainActor func playStart(suppressForBluetoothInput: Bool) {
        if !suppressForBluetoothInput {
            playStart()
        }
    }
}

public struct NoOpSoundPlayer: SoundPlaying {
    public init() {}
    public func playStart() {}
    public func playStop() {}
    public func playSuccess() {}
    public func playError() {}
}

@MainActor
public final class DictationCoordinator: ObservableObject {
    @Published public private(set) var phase: DictationPhase = .idle
    @Published public private(set) var elapsedSeconds: TimeInterval = 0
    @Published public private(set) var barLevels: [Float] = Array(repeating: 0, count: SpeechCapture.barCount)
    @Published public private(set) var committedPreview: String = ""
    @Published public private(set) var interimPreview: String = ""
    @Published public private(set) var statusNotice: String? = nil
    @Published public private(set) var lastDiagnosticNotice: String? = nil
    @Published public private(set) var lastCompletedOutcome: PasteOutcome? = nil
    @Published public private(set) var recentRecords: [DictationRecord] = []
    @Published public var settings: AppSettings {
        didSet {
            settingsStore.save(settings)
            if oldValue.speechEngine != settings.speechEngine
                || oldValue.activeCustomSpeechModelID != settings.activeCustomSpeechModelID
                || oldValue.offlineTranslationEnabled != settings.offlineTranslationEnabled {
                evictLocalWorkerIfSwitchedToCloud()
            }
        }
    }

    private let audioCapture: any AudioCapturing
    private let focusCapture: any FocusCapturing
    private let textInserter: any TextInserting
    private let keyStore: any APIKeyStoring
    private let settingsStore: SettingsStore
    private let historyStore: HistoryStore
    private let soundPlayer: any SoundPlaying
    private let speechEngineBuilder: @Sendable (AppSettings) -> any SpeechEngine
    private let textEnhancerBuilder: @Sendable (AppSettings) -> any TextEnhancer
    private let textTranslatorBuilder: @Sendable (AppSettings) -> any TextTranslating

    private var activeSessionID: UUID?
    private var pendingStartSessionID: UUID?
    private var sessionSettings: AppSettings?
    private var activeSessionOverrides: DictationSessionOverrides?
    private var lastNoSpeechOverrides: DictationSessionOverrides?
    private var sessionOverridesProviderID: UUID?
    private var sessionOverridesProvider: (@MainActor () -> DictationSessionOverrides?)?
    private var activeCaptureHandle: CaptureSessionHandle?
    private var activeCaptureBuffer: SpeechCapture?
    private var initialFocusSnapshot: FocusSnapshot?
    private var lastRawTranscript: RawTranscript?
    private var lastDeliveredText: String?
    private var deliveringSessionID: UUID?

    private var meterTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var processingTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?

    public init(
        audioCapture: any AudioCapturing,
        focusCapture: any FocusCapturing,
        textInserter: any TextInserting,
        keyStore: any APIKeyStoring,
        settingsStore: SettingsStore,
        historyStore: HistoryStore,
        soundPlayer: any SoundPlaying = NoOpSoundPlayer(),
        speechEngineBuilder: (@Sendable (AppSettings) -> any SpeechEngine)? = nil,
        textEnhancerBuilder: (@Sendable (AppSettings) -> any TextEnhancer)? = nil,
        textTranslatorBuilder: (@Sendable (AppSettings) -> any TextTranslating)? = nil
    ) {
        self.audioCapture = audioCapture
        self.focusCapture = focusCapture
        self.textInserter = textInserter
        self.keyStore = keyStore
        self.settingsStore = settingsStore
        self.historyStore = historyStore
        self.soundPlayer = soundPlayer
        self.settings = settingsStore.load()

        let resolvedKeyStore = keyStore
        self.speechEngineBuilder = speechEngineBuilder ?? { currentSettings in
            SpeechEngineFactory.makeEngine(
                settings: currentSettings,
                keyStore: resolvedKeyStore
            )
        }
        self.textEnhancerBuilder = textEnhancerBuilder ?? { currentSettings in
            OpenRouterTextEnhancer(
                modelID: currentSettings.openRouterEnhancerModel,
                timeoutSeconds: currentSettings.enhancerTimeoutSeconds,
                fidelityMode: currentSettings.enhancementPreset.fidelityMode,
                keyResultProvider: { resolvedKeyStore.loadOpenRouterKeyResult() }
            )
        }
        self.textTranslatorBuilder = textTranslatorBuilder ?? { currentSettings in
            TranslationEngineFactory.makeTranslator(settings: currentSettings)
        }

        Task {
            await self.refreshHistory()
        }
    }

    public func refreshHistory() async {
        recentRecords = await historyStore.allRecords()
    }

    public func deleteHistoryRecord(id: UUID) async {
        await historyStore.delete(id: id)
        await refreshHistory()
    }

    public func clearHistory() async {
        await historyStore.clearAll()
        await refreshHistory()
    }

    public func toggleDictation() {
        switch phase {
        case .recording:
            stopDictation()
        case .idle, .result, .noSpeech, .error:
            if pendingStartSessionID != nil {
                cancelDictation()
            } else {
                startDictation()
            }
        case .transcribing, .enhancing, .translating:
            break
        }
    }

    public func registerSessionOverridesProvider(
        id: UUID,
        provider: @escaping @MainActor () -> DictationSessionOverrides?
    ) {
        sessionOverridesProviderID = id
        sessionOverridesProvider = provider
    }

    public func clearSessionOverridesProvider(id: UUID) {
        guard sessionOverridesProviderID == id else { return }
        sessionOverridesProviderID = nil
        sessionOverridesProvider = nil
        lastNoSpeechOverrides = nil
    }

    @discardableResult
    public func retryAfterNoSpeech() -> UUID? {
        let retryOverrides = lastNoSpeechOverrides
        lastNoSpeechOverrides = nil
        return startDictation(overrides: retryOverrides)
    }

    @discardableResult
    public func startDictation(overrides: DictationSessionOverrides? = nil) -> UUID? {
        guard !phase.isSessionActive, pendingStartSessionID == nil else { return nil }

        let effectiveOverrides = overrides ?? sessionOverridesProvider?()
        lastNoSpeechOverrides = nil

        dismissTask?.cancel()
        dismissTask = nil
        processingTask?.cancel()
        processingTask = nil
        deliveringSessionID = nil
        statusNotice = nil
        lastDiagnosticNotice = nil

        let sessionID = UUID()
        var snapshotSettings = settings
        if let engineOverride = effectiveOverrides?.speechEngineOverride {
            snapshotSettings.speechEngine = engineOverride
            snapshotSettings.activeCustomSpeechModelID = nil
        }
        if effectiveOverrides?.disableRemoteEnhancement == true {
            snapshotSettings.enhancerEnabled = false
        }
        if effectiveOverrides?.disableOfflineTranslation == true {
            snapshotSettings.offlineTranslationEnabled = false
        }
        activeSessionID = sessionID
        pendingStartSessionID = sessionID
        sessionSettings = snapshotSettings
        activeSessionOverrides = effectiveOverrides
        effectiveOverrides?.onSessionStarted?(sessionID)

        Task { [weak self] in
            await self?.beginRecordingSession(
                sessionID: sessionID,
                snapshotSettings: snapshotSettings,
                overrides: effectiveOverrides
            )
        }
        return sessionID
    }

    private func beginRecordingSession(
        sessionID: UUID,
        snapshotSettings: AppSettings,
        overrides: DictationSessionOverrides?
    ) async {
        guard activeSessionID == sessionID, pendingStartSessionID == sessionID else { return }

        switch audioCapture.permissionStatus() {
        case .authorized:
            break
        case .notDetermined:
            let granted = await audioCapture.requestPermission()
            guard activeSessionID == sessionID, pendingStartSessionID == sessionID else { return }
            guard granted else {
                pendingStartSessionID = nil
                activeSessionID = nil
                activeSessionOverrides = nil
                phase = .error(DictationErrorState(message: AudioCaptureError.permissionDenied.localizedDescription))
                evictLocalWorkerIfSwitchedToCloud()
                return
            }
        case .deniedOrRestricted:
            pendingStartSessionID = nil
            activeSessionID = nil
            activeSessionOverrides = nil
            phase = .error(DictationErrorState(message: AudioCaptureError.permissionDenied.localizedDescription))
            evictLocalWorkerIfSwitchedToCloud()
            return
        }

        let focus = overrides?.customDeliveryHandler == nil ? focusCapture.captureSnapshot() : nil
        let startResult: CaptureStartResult
        do {
            startResult = try audioCapture.startCapture(
                preferredDeviceID: snapshotSettings.selectedMicrophoneID,
                onMaxDuration: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeSessionID == sessionID else { return }
                        self.stopDictation(expectedSessionID: sessionID)
                    }
                },
                onConfigurationInterrupted: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeSessionID == sessionID else { return }
                        self.handleAudioRouteInterruption(sessionID: sessionID)
                    }
                }
            )
        } catch {
            guard activeSessionID == sessionID, pendingStartSessionID == sessionID else {
                if overrides?.customDeliveryHandler == nil { focusCapture.endSession() }
                return
            }
            pendingStartSessionID = nil
            activeSessionID = nil
            activeSessionOverrides = nil
            if overrides?.customDeliveryHandler == nil { focusCapture.endSession() }
            phase = .error(DictationErrorState(message: error.localizedDescription))
            evictLocalWorkerIfSwitchedToCloud()
            return
        }

        guard activeSessionID == sessionID, pendingStartSessionID == sessionID else {
            audioCapture.cancelCapture(handle: startResult.handle)
            if overrides?.customDeliveryHandler == nil { focusCapture.endSession() }
            return
        }

        pendingStartSessionID = nil
        initialFocusSnapshot = focus
        activeCaptureHandle = startResult.handle
        activeCaptureBuffer = startResult.capture
        lastRawTranscript = nil
        lastDeliveredText = nil
        committedPreview = ""
        interimPreview = ""
        statusNotice = startResult.deviceFallbackNotice
        if let fallback = startResult.deviceFallbackNotice {
            lastDiagnosticNotice = fallback
        }
        elapsedSeconds = 0
        barLevels = Array(repeating: 0, count: SpeechCapture.barCount)
        let startedAt = Date()
        phase = .recording(startedAt: startedAt)
        if snapshotSettings.playFeedbackSounds {
            soundPlayer.playStart(suppressForBluetoothInput: startResult.isBluetoothInput)
        }

        startMeterLoop(sessionID: sessionID, capture: startResult.capture, startedAt: startedAt)

        let engine = speechEngineBuilder(snapshotSettings)
        if engine.supportsLivePreview && snapshotSettings.livePreviewEnabled {
            startLivePreviewLoop(
                sessionID: sessionID,
                capture: startResult.capture,
                engine: engine
            )
        }
    }

    public func stopDictation(
        expectedSessionID: UUID? = nil,
        heldSeconds: Double? = nil,
        minimumHoldSeconds: Double? = nil
    ) {
        if let expectedSessionID {
            let matchesPending = (pendingStartSessionID == expectedSessionID)
            let matchesActive = (activeSessionID == expectedSessionID)
            guard matchesPending || matchesActive else { return }
        }

        // If Push-to-Talk was released while waiting on permission or startup, cancel cleanly!
        if pendingStartSessionID != nil {
            cancelDictation(expectedSessionID: expectedSessionID)
            return
        }

        guard case .recording = phase,
              let sessionID = activeSessionID,
              let handle = activeCaptureHandle
        else { return }

        meterTask?.cancel()
        meterTask = nil
        previewTask?.cancel()
        previewTask = nil
        // Hide live transcription preview the instant recording stops.
        committedPreview = ""
        interimPreview = ""

        let captureDuration = activeCaptureBuffer?.currentDurationSeconds ?? elapsedSeconds
        let utterance = audioCapture.stopCapture(handle: handle)
        activeCaptureHandle = nil
        activeCaptureBuffer = nil

        let currentSettings = sessionSettings ?? settings
        let currentOverrides = activeSessionOverrides

        // Handle short accidental Push-to-Talk taps cleanly
        if let held = heldSeconds, let minHold = minimumHoldSeconds, held < minHold {
            if utterance == nil || captureDuration < minHold {
                cancelDictation(expectedSessionID: sessionID)
                return
            }
        }

        guard let utterance, utterance.hasSpeech else {
            if currentOverrides?.customDeliveryHandler == nil { focusCapture.endSession() }
            if currentSettings.playFeedbackSounds { soundPlayer.playStop() }
            lastNoSpeechOverrides = currentOverrides
            phase = .noSpeech
            evictLocalWorkerIfSwitchedToCloud()
            scheduleAutoDismiss(for: sessionID, afterSeconds: 2.5)
            return
        }

        let minimumAudioSeconds: Double = currentSettings.speechEngine == .freococoBurmeseOnly ? 0.45 : 0.25
        if utterance.durationSeconds < minimumAudioSeconds {
            if currentOverrides?.customDeliveryHandler == nil { focusCapture.endSession() }
            if currentSettings.playFeedbackSounds { soundPlayer.playStop() }
            lastNoSpeechOverrides = currentOverrides
            phase = .noSpeech
            evictLocalWorkerIfSwitchedToCloud()
            scheduleAutoDismiss(for: sessionID, afterSeconds: 2.5)
            return
        }

        if currentSettings.playFeedbackSounds { soundPlayer.playStop() }
        phase = .transcribing
        let initialFocus = initialFocusSnapshot

        processingTask = Task { [weak self] in
            await self?.runRecognitionAndEnhancement(
                sessionID: sessionID,
                utterance: utterance,
                settings: currentSettings,
                overrides: currentOverrides,
                initialFocus: initialFocus
            )
        }
    }

    private func handleAudioRouteInterruption(sessionID: UUID) {
        guard activeSessionID == sessionID, case .recording = phase else { return }
        if let capture = activeCaptureBuffer, capture.hasSpeech {
            let notice = "Microphone changed — finishing captured speech…"
            statusNotice = notice
            lastDiagnosticNotice = notice
            stopDictation(expectedSessionID: sessionID)
        } else {
            cancelDictation(expectedSessionID: sessionID)
            phase = .error(DictationErrorState(message: "Microphone disconnected or changed."))
        }
    }

    public func cancelDictation(expectedSessionID: UUID? = nil) {
        if let expectedSessionID {
            let matchesPending = (pendingStartSessionID == expectedSessionID)
            let matchesActive = (activeSessionID == expectedSessionID)
            guard matchesPending || matchesActive else { return }
        }
        activeSessionID = nil
        pendingStartSessionID = nil
        deliveringSessionID = nil
        activeSessionOverrides = nil
        lastNoSpeechOverrides = nil
        meterTask?.cancel()
        meterTask = nil
        previewTask?.cancel()
        previewTask = nil
        processingTask?.cancel()
        processingTask = nil
        dismissTask?.cancel()
        dismissTask = nil

        if let handle = activeCaptureHandle {
            audioCapture.cancelCapture(handle: handle)
        }
        activeCaptureHandle = nil
        activeCaptureBuffer = nil
        focusCapture.endSession()
        initialFocusSnapshot = nil
        sessionSettings = nil
        lastRawTranscript = nil
        lastDeliveredText = nil
        committedPreview = ""
        interimPreview = ""
        statusNotice = nil
        elapsedSeconds = 0
        barLevels = Array(repeating: 0, count: SpeechCapture.barCount)
        phase = .idle
        evictLocalWorkerIfSwitchedToCloud()
    }

    public func retryEnhancement() {
        guard deliveringSessionID == nil, let raw = lastRawTranscript else { return }
        let sessionID = UUID()
        activeSessionID = sessionID
        let currentSettings = sessionSettings ?? settings
        let currentOverrides = activeSessionOverrides
        let initialFocus = initialFocusSnapshot

        processingTask?.cancel()
        dismissTask?.cancel()

        if currentSettings.enhancerEnabled {
            phase = .enhancing
            processingTask = Task { [weak self] in
                await self?.enhanceAndDeliver(
                    sessionID: sessionID,
                    raw: raw,
                    settings: currentSettings,
                    overrides: currentOverrides,
                    initialFocus: initialFocus
                )
            }
        } else {
            let postProcessed = currentSettings.localRuleFallbackEnabled
                ? RuleBasedTextEnhancer.clean(raw.text)
                : raw.text
            let modelUsed = currentSettings.localRuleFallbackEnabled ? "local-rules" : nil
            processingTask = Task { [weak self] in
                await self?.maybeTranslateAndDeliver(
                    sessionID: sessionID,
                    raw: raw,
                    text: postProcessed,
                    enhancerModel: modelUsed,
                    settings: currentSettings,
                    overrides: currentOverrides,
                    initialFocus: initialFocus
                )
            }
        }
    }

    public func pasteRawTranscript() {
        guard deliveringSessionID == nil, let raw = lastRawTranscript else { return }
        let sessionID = UUID()
        activeSessionID = sessionID
        let currentSettings = sessionSettings ?? settings
        let currentOverrides = activeSessionOverrides
        let initialFocus = initialFocusSnapshot

        let fallbackText = currentSettings.localRuleFallbackEnabled
            ? RuleBasedTextEnhancer.clean(raw.text)
            : raw.text

        processingTask?.cancel()
        dismissTask?.cancel()
        processingTask = Task { [weak self] in
            await self?.deliverFinalText(
                sessionID: sessionID,
                raw: raw,
                finalText: fallbackText,
                enhancerModel: currentSettings.localRuleFallbackEnabled ? "local-rules" : nil,
                settings: currentSettings,
                overrides: currentOverrides,
                initialFocus: initialFocus
            )
        }
    }

    public func copyLastTextAndDismiss() {
        let text: String?
        if let delivered = lastDeliveredText, !delivered.isEmpty {
            text = delivered
        } else if case .error(let err) = phase, let raw = err.rawTranscript {
            text = raw
        } else if let raw = lastRawTranscript {
            text = raw.text
        } else {
            text = nil
        }
        guard let text, !text.isEmpty else { return }
        guard textInserter.copyToClipboard(text) else {
            statusNotice = "Could not write to clipboard — try again"
            return
        }
        if activeSessionOverrides?.customDeliveryHandler == nil {
            focusCapture.endSession()
        }
        resetToIdle()
        evictLocalWorkerIfSwitchedToCloud()
    }

    // MARK: - Loops & Pipeline

    private func startMeterLoop(sessionID: UUID, capture: SpeechCapture, startedAt: Date) {
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeSessionID == sessionID else { return }
                self.barLevels = capture.takeBarLevels()
                self.elapsedSeconds = Date().timeIntervalSince(startedAt)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func startLivePreviewLoop(
        sessionID: UUID,
        capture: SpeechCapture,
        engine: any SpeechEngine
    ) {
        let baseInterval = max(0.75, engine.minimumPreviewIntervalSeconds)
        previewTask = Task { [weak self] in
            var adaptiveInterval = baseInterval
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(adaptiveInterval))
                guard !Task.isCancelled, let self, self.activeSessionID == sessionID else { return }
                guard let window = capture.nextPreviewWindow() else { continue }

                let started = ContinuousClock.now
                do {
                    let wavData = try await Task.detached(priority: .userInitiated) {
                        try WAVEncoder.encodePCM16Mono16kHz(
                            samples: window.utterance.monoSamples,
                            sampleRate: window.utterance.sampleRate
                        )
                    }.value
                    let partial = try await engine.transcribePreview(wavData: wavData)
                    guard !Task.isCancelled,
                          self.activeSessionID == sessionID,
                          case .recording = self.phase
                    else { return }
                    let cleaned = ASRTextCleaner.cleanWorkerOutput(partial)
                    if window.isPauseBoundary {
                        if !cleaned.isEmpty {
                            capture.markPreviewSucceeded(endIndex: window.endIndex, wasPauseBoundary: true)
                            self.committedPreview = Self.joinSegments(self.committedPreview, cleaned)
                            self.interimPreview = ""
                        } else {
                            // Do not drop short pauses; only advance past full max-window split segments to prevent looping.
                            capture.markPreviewBoundaryDeferred(
                                endIndex: window.endIndex,
                                wasMaxWindowSplit: window.isMaxWindowSplit
                            )
                        }
                    } else {
                        capture.markPreviewSucceeded(endIndex: window.endIndex, wasPauseBoundary: false)
                        self.interimPreview = cleaned
                    }
                    let elapsed = started.duration(to: .now)
                    let sec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                    adaptiveInterval = max(baseInterval, min(3.5, sec * 1.4))
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled,
                          self.activeSessionID == sessionID,
                          case .recording = self.phase
                    else { return }
                    capture.markPreviewFailed(
                        endIndex: window.endIndex,
                        wasPauseBoundary: window.isPauseBoundary,
                        wasMaxWindowSplit: window.isMaxWindowSplit
                    )
                    if !window.isPauseBoundary {
                        self.interimPreview = ""
                    }
                }
            }
        }
    }

    private func runRecognitionAndEnhancement(
        sessionID: UUID,
        utterance: CapturedUtterance,
        settings: AppSettings,
        overrides: DictationSessionOverrides?,
        initialFocus: FocusSnapshot?
    ) async {
        let wavData: Data
        do {
            wavData = try await Task.detached(priority: .userInitiated) {
                try WAVEncoder.encodePCM16Mono16kHz(
                    samples: utterance.monoSamples,
                    sampleRate: utterance.sampleRate
                )
            }.value
        } catch {
            guard activeSessionID == sessionID else { return }
            if overrides?.customDeliveryHandler == nil { focusCapture.endSession() }
            phase = .error(DictationErrorState(message: error.localizedDescription))
            return
        }

        guard activeSessionID == sessionID else { return }

        let engine = speechEngineBuilder(settings)
        let raw: RawTranscript
        do {
            raw = try await engine.transcribeFinal(
                wavData: wavData,
                audioDurationSeconds: utterance.durationSeconds
            )
        } catch {
            guard activeSessionID == sessionID else { return }
            if overrides?.customDeliveryHandler == nil { focusCapture.endSession() }
            if case SpeechEngineError.emptyTranscript = error {
                lastNoSpeechOverrides = overrides
                phase = .noSpeech
                evictLocalWorkerIfSwitchedToCloud()
                scheduleAutoDismiss(for: sessionID, afterSeconds: 2.5)
            } else {
                phase = .error(DictationErrorState(message: error.localizedDescription))
                evictLocalWorkerIfSwitchedToCloud()
            }
            return
        }

        guard activeSessionID == sessionID else { return }
        lastRawTranscript = raw

        if settings.enhancerEnabled {
            phase = .enhancing
            await enhanceAndDeliver(
                sessionID: sessionID,
                raw: raw,
                settings: settings,
                overrides: overrides,
                initialFocus: initialFocus
            )
        } else {
            let finalText = settings.localRuleFallbackEnabled
                ? RuleBasedTextEnhancer.clean(raw.text)
                : raw.text
            let modelUsed = settings.localRuleFallbackEnabled ? "local-rules" : nil
            await maybeTranslateAndDeliver(
                sessionID: sessionID,
                raw: raw,
                text: finalText,
                enhancerModel: modelUsed,
                settings: settings,
                overrides: overrides,
                initialFocus: initialFocus
            )
        }
    }

    private func enhanceAndDeliver(
        sessionID: UUID,
        raw: RawTranscript,
        settings: AppSettings,
        overrides: DictationSessionOverrides?,
        initialFocus: FocusSnapshot?
    ) async {
        let enhancer = textEnhancerBuilder(settings)
        do {
            let enhanced = try await enhancer.enhance(
                rawTranscript: raw.text,
                glossary: settings.customGlossary,
                customInstructions: settings.effectiveEnhancementInstructions
            )
            guard activeSessionID == sessionID else { return }
            await maybeTranslateAndDeliver(
                sessionID: sessionID,
                raw: raw,
                text: enhanced.text,
                enhancerModel: enhanced.modelUsed,
                settings: settings,
                overrides: overrides,
                initialFocus: initialFocus
            )
        } catch {
            guard activeSessionID == sessionID else { return }
            if case EnhancementError.apiKeyMissing = error, settings.localRuleFallbackEnabled {
                let fallbackText = RuleBasedTextEnhancer.clean(raw.text)
                let notice = "OpenRouter key missing — used local cleanup"
                statusNotice = notice
                lastDiagnosticNotice = notice
                await maybeTranslateAndDeliver(
                    sessionID: sessionID,
                    raw: raw,
                    text: fallbackText,
                    enhancerModel: "local-rules-fallback",
                    settings: settings,
                    overrides: overrides,
                    initialFocus: initialFocus
                )
                return
            }
            // Keep focus session alive so user can click "Paste raw" or "Retry" if still in same field.
            phase = .error(
                DictationErrorState(
                    message: error.localizedDescription,
                    rawTranscript: raw.text,
                    canRetryEnhancement: true
                )
            )
            evictLocalWorkerIfSwitchedToCloud()
        }
    }

    private func maybeTranslateAndDeliver(
        sessionID: UUID,
        raw: RawTranscript,
        text: String,
        enhancerModel: String?,
        settings: AppSettings,
        overrides: DictationSessionOverrides?,
        initialFocus: FocusSnapshot?
    ) async {
        guard settings.offlineTranslationEnabled,
              !(overrides?.disableOfflineTranslation ?? false)
        else {
            await deliverFinalText(
                sessionID: sessionID,
                raw: raw,
                finalText: text,
                enhancerModel: enhancerModel,
                settings: settings,
                overrides: overrides,
                initialFocus: initialFocus
            )
            return
        }

        phase = .translating
        let translator = textTranslatorBuilder(settings)
        do {
            let translated = try await translator.translate(text, direction: settings.translationDirection)
            guard activeSessionID == sessionID else { return }
            let combinedTag = [enhancerModel, "\(translated.modelUsed) (\(translated.directionUsed))"]
                .compactMap { $0 }
                .joined(separator: " + ")
            await deliverFinalText(
                sessionID: sessionID,
                raw: raw,
                finalText: translated.text,
                enhancerModel: combinedTag,
                settings: settings,
                overrides: overrides,
                initialFocus: initialFocus
            )
        } catch {
            guard activeSessionID == sessionID else { return }
            phase = .error(
                DictationErrorState(
                    message: error.localizedDescription,
                    rawTranscript: text,
                    canRetryEnhancement: true
                )
            )
            evictLocalWorkerIfSwitchedToCloud()
        }
    }

    public func translateText(_ text: String, direction: TranslationDirection? = nil) async throws -> TranslationResult {
        let translator = textTranslatorBuilder(settings)
        return try await translator.translate(text, direction: direction ?? settings.translationDirection)
    }

    private func deliverFinalText(
        sessionID: UUID,
        raw: RawTranscript,
        finalText: String,
        enhancerModel: String?,
        settings: AppSettings,
        overrides: DictationSessionOverrides?,
        initialFocus: FocusSnapshot?
    ) async {
        guard activeSessionID == sessionID, deliveringSessionID == nil else { return }
        deliveringSessionID = sessionID
        defer {
            if self.deliveringSessionID == sessionID {
                self.deliveringSessionID = nil
            }
        }

        lastDeliveredText = finalText
        let outcome: PasteOutcome
        if let customHandler = overrides?.customDeliveryHandler {
            outcome = customHandler(finalText)
        } else {
            let focusCaptureRef = self.focusCapture
            outcome = await textInserter.insertText(
                finalText,
                initialFocus: initialFocus,
                focusValidation: {
                    focusCaptureRef.validateTargetForAutoPaste(since: initialFocus)
                },
                beforePasteSnapshot: {
                    focusCaptureRef.captureFocusedValueFingerprint()
                },
                didValueChangeSince: { before, inserted in
                    focusCaptureRef.didFocusedValueChange(since: before, insertedText: inserted)
                },
                settings: settings
            )
        }

        guard activeSessionID == sessionID else { return }
        if overrides?.customDeliveryHandler == nil {
            focusCapture.endSession()
        }
        lastCompletedOutcome = outcome

        if overrides?.recordToHistory ?? true {
            let record = DictationRecord(
                rawText: raw.text,
                enhancedText: finalText,
                durationSeconds: raw.audioDurationSeconds,
                speechEngine: raw.engine,
                enhancerModel: enhancerModel,
                pasteOutcome: outcome,
                targetAppName: initialFocus?.appName
            )
            await historyStore.append(record)
            await refreshHistory()
        }

        guard activeSessionID == sessionID else { return }

        if !outcome.shouldShowHUDToast {
            resetToIdle()
            evictLocalWorkerIfSwitchedToCloud()
            return
        }

        phase = .result(outcome)
        evictLocalWorkerIfSwitchedToCloud()

        switch outcome {
        case .copied:
            scheduleAutoDismiss(for: sessionID, afterSeconds: 2.5)
        case .retained:
            // Keep manual recovery pill visible until copied, dismissed, or replaced by a new session.
            dismissTask?.cancel()
            dismissTask = nil
        case .pasted, .pasteSent:
            resetToIdle()
        }
    }

    private func resetToIdle() {
        dismissTask?.cancel()
        dismissTask = nil
        activeSessionID = nil
        pendingStartSessionID = nil
        deliveringSessionID = nil
        sessionSettings = nil
        activeSessionOverrides = nil
        lastNoSpeechOverrides = nil
        initialFocusSnapshot = nil
        lastRawTranscript = nil
        lastDeliveredText = nil
        committedPreview = ""
        interimPreview = ""
        statusNotice = nil
        elapsedSeconds = 0
        barLevels = Array(repeating: 0, count: SpeechCapture.barCount)
        phase = .idle
    }

    private func scheduleAutoDismiss(for sessionID: UUID, afterSeconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(afterSeconds))
            guard !Task.isCancelled, let self, self.activeSessionID == sessionID else { return }
            self.resetToIdle()
        }
    }

    private func evictLocalWorkerIfSwitchedToCloud() {
        if !settings.usesLocalSpeech && !settings.offlineTranslationEnabled && !phase.isSessionActive {
            Task { await LocalASRWorkerClient.shared.shutdown() }
        }
    }

    public static func joinSegments(_ existing: String, _ addition: String) -> String {
        let a = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return "\(a) \(b)"
    }
}
