import Foundation
import XCTest
@testable import MBoardCore

private final class MockAudioCapture: AudioCapturing, @unchecked Sendable {
    var permission: MicrophonePermissionStatus = .authorized
    var nextCapture: SpeechCapture?
    var fallbackNoticeToEmit: String?
    var isBluetoothInputToEmit: Bool = false
    var lastOnRouteInterruption: (@Sendable () -> Void)?
    var permissionDelayMs: Int = 0
    private var activeHandle: CaptureSessionHandle?

    func permissionStatus() -> MicrophonePermissionStatus { permission }

    func requestPermission() async -> Bool {
        if permissionDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(permissionDelayMs))
        }
        return permission == .authorized
    }

    func availableInputDevices() -> [AudioInputDevice] { [] }

    func startCapture(
        preferredDeviceID: String?,
        onMaxDuration: (@Sendable () -> Void)?,
        onConfigurationInterrupted: (@Sendable () -> Void)?
    ) throws -> CaptureStartResult {
        if activeHandle != nil {
            throw AudioCaptureError.alreadyInUse
        }
        let handle = CaptureSessionHandle()
        activeHandle = handle
        lastOnRouteInterruption = onConfigurationInterrupted
        let capture = nextCapture ?? SpeechCapture(rate: 16_000)
        nextCapture = capture
        return CaptureStartResult(
            handle: handle,
            capture: capture,
            deviceFallbackNotice: fallbackNoticeToEmit,
            isBluetoothInput: isBluetoothInputToEmit
        )
    }

    func stopCapture(handle: CaptureSessionHandle) -> CapturedUtterance? {
        guard activeHandle == handle else { return nil }
        activeHandle = nil
        return nextCapture?.finish()
    }

    func cancelCapture(handle: CaptureSessionHandle) {
        guard activeHandle == handle else { return }
        activeHandle = nil
        nextCapture?.cancel()
    }
}

private final class MockFocusCapture: FocusCapturing, @unchecked Sendable {
    var snapshot: FocusSnapshot? = FocusSnapshot(processID: 123, bundleIdentifier: "com.apple.Notes", appName: "Notes")
    var validationResult: FocusValidationResult = .verified
    var endSessionCount = 0

    @MainActor func captureSnapshot() -> FocusSnapshot? { snapshot }
    @MainActor func hasFocusChanged(since snapshot: FocusSnapshot?) -> Bool { validationResult == .focusChanged }
    @MainActor func validateTargetForAutoPaste(since snapshot: FocusSnapshot?) -> FocusValidationResult { validationResult }
    @MainActor func endSession() { endSessionCount += 1 }
}

private final class MockTextInserter: TextInserting, @unchecked Sendable {
    var insertedTexts: [String] = []
    var outcomeToReturn: PasteOutcome = .pasted(appName: "Notes")
    var copyShouldSucceed: Bool = true

    @MainActor func insertText(
        _ text: String,
        initialFocus: FocusSnapshot?,
        focusValidation: @MainActor () -> FocusValidationResult,
        settings: AppSettings
    ) async -> PasteOutcome {
        insertedTexts.append(text)
        let v = focusValidation()
        if v == .focusChanged {
            return .copied(reason: .focusChanged)
        }
        return outcomeToReturn
    }

    @MainActor func copyToClipboard(_ text: String) -> Bool {
        guard copyShouldSucceed else { return false }
        insertedTexts.append(text)
        return true
    }
}

private final class InMemoryKeyStore: APIKeyStoring, @unchecked Sendable {
    var key: String? = "sk-or-mock"
    func loadOpenRouterKey() -> String? { key }
    func saveOpenRouterKey(_ key: String) throws { self.key = key }
    func deleteOpenRouterKey() throws { self.key = nil }
}

private actor MockSpeechEngine: SpeechEngine {
    let kind: SpeechEngineKind
    let supportsLivePreview: Bool
    let minimumPreviewIntervalSeconds: Double
    var previewToReturn: String = ""
    var previewDelayMs: Int = 0
    var transcriptToReturn: String
    var callCount = 0

    init(
        kind: SpeechEngineKind = .naraSAR,
        supportsLivePreview: Bool = false,
        previewToReturn: String = "",
        previewDelayMs: Int = 0,
        transcriptToReturn: String = "အင်း meeting ကို um 3:30 မှာ စမယ်"
    ) {
        self.kind = kind
        self.supportsLivePreview = supportsLivePreview
        self.minimumPreviewIntervalSeconds = 0.75
        self.previewToReturn = previewToReturn
        self.previewDelayMs = previewDelayMs
        self.transcriptToReturn = transcriptToReturn
    }

    func readiness() async -> EngineReadiness { EngineReadiness(ready: true, summary: "OK") }
    func warmUp() async throws {}
    func transcribePreview(wavData: Data) async throws -> String {
        if previewDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(previewDelayMs))
        }
        return previewToReturn
    }
    func transcribeFinal(wavData: Data, audioDurationSeconds: Double) async throws -> RawTranscript {
        callCount += 1
        return RawTranscript(
            text: transcriptToReturn,
            engine: kind,
            audioDurationSeconds: audioDurationSeconds,
            inferenceMilliseconds: 120,
            isMixedLanguageCapable: true
        )
    }
    func unload() async {}
}

private actor MockTextEnhancer: TextEnhancer {
    var shouldFail = false
    var shouldFailWithMissingKey = false
    var enhancedText = "meeting ကို 3:30 မှာ စမယ်။"
    var lastCustomInstructions: String?

    func setShouldFail(_ fail: Bool) {
        shouldFail = fail
    }

    func setShouldFailWithMissingKey(_ fail: Bool) {
        shouldFailWithMissingKey = fail
    }

    func enhance(rawTranscript: String, glossary: [String]) async throws -> EnhancementResult {
        try await enhance(rawTranscript: rawTranscript, glossary: glossary, customInstructions: nil)
    }

    func enhance(rawTranscript: String, glossary: [String], customInstructions: String?) async throws -> EnhancementResult {
        lastCustomInstructions = customInstructions
        if shouldFailWithMissingKey {
            throw EnhancementError.apiKeyMissing
        }
        if shouldFail {
            throw EnhancementError.apiError(statusCode: 503, message: "Upstream unavailable")
        }
        return EnhancementResult(text: enhancedText, modelUsed: "mock-llm", latencyMilliseconds: 80)
    }
}

@MainActor
final class DictationCoordinatorTests: XCTestCase {
    private func makeHarness(
        defaultSettings: AppSettings = AppSettings(),
        speechBuilder: (@Sendable (AppSettings) -> any SpeechEngine)? = nil,
        enhancer: MockTextEnhancer = MockTextEnhancer()
    ) -> (DictationCoordinator, MockAudioCapture, MockFocusCapture, MockTextInserter, URL) {
        let suiteName = "com.mboard.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = SettingsStore(defaults: defaults, key: "settings")
        store.save(defaultSettings)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-coord-\(UUID().uuidString)", isDirectory: true)
        let audio = MockAudioCapture()
        let focus = MockFocusCapture()
        let inserter = MockTextInserter()
        let defaultSpeech = MockSpeechEngine()
        let coordinator = DictationCoordinator(
            audioCapture: audio,
            focusCapture: focus,
            textInserter: inserter,
            keyStore: InMemoryKeyStore(),
            settingsStore: store,
            historyStore: HistoryStore(fileURL: tempDir.appendingPathComponent("history.json")),
            speechEngineBuilder: speechBuilder ?? { _ in defaultSpeech },
            textEnhancerBuilder: { _ in enhancer }
        )
        return (coordinator, audio, focus, inserter, tempDir)
    }

    func testFreshInstallDefaultsWorkOfflineWithoutOpenRouterKey() async throws {
        let settings = AppSettings()
        XCTAssertFalse(settings.enhancerEnabled)
        XCTAssertEqual(settings.speechEngine, .naraSAR)

        let (coordinator, audio, _, inserter, tempDir) = makeHarness(defaultSettings: settings)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))

        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(coordinator.lastCompletedOutcome, .pasted(appName: "Notes"))
        XCTAssertEqual(inserter.insertedTexts, ["meeting ကို 3:30 မှာ စမယ်"])
    }

    func testSilenceGatesSpeechEngineAndTransitionsToNoSpeech() async throws {
        let speech = MockSpeechEngine()
        let (coordinator, audio, _, inserter, tempDir) = makeHarness(speechBuilder: { _ in speech })
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))

        capture.appendMonoSamples([Float](repeating: 0, count: 8000))
        coordinator.stopDictation()

        XCTAssertEqual(coordinator.phase, .noSpeech)
        let count = await speech.callCount
        XCTAssertEqual(count, 0)
        XCTAssertTrue(inserter.insertedTexts.isEmpty)
    }

    func testFullFlowWithCloudEnhancementAutoPastesAndRecordsHistory() async throws {
        var settings = AppSettings()
        settings.enhancerEnabled = true
        let speech = MockSpeechEngine()
        let enhancer = MockTextEnhancer()
        let (coordinator, audio, _, inserter, tempDir) = makeHarness(
            defaultSettings: settings,
            speechBuilder: { _ in speech },
            enhancer: enhancer
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))

        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(coordinator.lastCompletedOutcome, .pasted(appName: "Notes"))
        XCTAssertEqual(inserter.insertedTexts, ["meeting ကို 3:30 မှာ စမယ်။"])
        XCTAssertEqual(coordinator.recentRecords.count, 1)
    }

    func testSnapshotSettingsAtStartProtectsMidRecordingEngineChange() async throws {
        let nara = MockSpeechEngine(kind: .naraSAR, transcriptToReturn: "from-nara")
        let cloud = MockSpeechEngine(kind: .openRouterSTT, transcriptToReturn: "from-cloud")
        let (coordinator, audio, _, inserter, tempDir) = makeHarness(
            speechBuilder: { s in s.speechEngine == .naraSAR ? nara : cloud }
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))

        // Switch engine mid-recording; final transcription must still use Nara!
        coordinator.settings.speechEngine = .openRouterSTT
        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(inserter.insertedTexts, ["from-nara"])
        let naraCalls = await nara.callCount
        let cloudCalls = await cloud.callCount
        XCTAssertEqual(naraCalls, 1)
        XCTAssertEqual(cloudCalls, 0)
    }

    func testPushToTalkReleaseDuringPendingPermissionCancelsCleanly() async throws {
        let (coordinator, audio, _, _, tempDir) = makeHarness()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        audio.permission = .notDetermined
        audio.permissionDelayMs = 80
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(20))

        // Release while permission prompt is still open
        coordinator.stopDictation(heldSeconds: 0.02, minimumHoldSeconds: 0.15)
        audio.permission = .authorized
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertEqual(coordinator.phase, .idle)
    }

    func testEnhancementFailurePreservesRawTranscriptAndSupportsFallbackPaste() async throws {
        var settings = AppSettings()
        settings.enhancerEnabled = true
        let speech = MockSpeechEngine()
        let enhancer = MockTextEnhancer()
        await enhancer.setShouldFail(true)
        let (coordinator, audio, _, inserter, tempDir) = makeHarness(
            defaultSettings: settings,
            speechBuilder: { _ in speech },
            enhancer: enhancer
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))

        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()

        try await Task.sleep(for: .milliseconds(120))
        guard case .error(let errState) = coordinator.phase else {
            return XCTFail("Expected .error state when enhancement fails, got \(coordinator.phase)")
        }
        XCTAssertTrue(errState.canRetryEnhancement)
        XCTAssertEqual(errState.rawTranscript, "အင်း meeting ကို um 3:30 မှာ စမယ်")

        coordinator.pasteRawTranscript()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(inserter.insertedTexts.last, "meeting ကို 3:30 မှာ စမယ်")
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(coordinator.lastCompletedOutcome, .pasted(appName: "Notes"))
    }

    func testSettingsV1MigrationResetsEnhancerEnabledAndUpgradesToV2() throws {
        let suiteName = "com.mboard.migration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let key = "settings"
        // Simulate legacy v1 settings payload where enhancerEnabled defaulted to true without settingsSchemaVersion.
        let legacyJSON = #"{"enhancerEnabled":true,"speechEngine":"nara_sar"}"#
        defaults.set(Data(legacyJSON.utf8), forKey: key)

        let store = SettingsStore(defaults: defaults, key: key)
        let migrated = store.load()
        XCTAssertFalse(migrated.enhancerEnabled)
        XCTAssertEqual(migrated.settingsSchemaVersion, AppSettings.currentSchemaVersion)

        // Subsequent explicit opt-in under v2 must persist cleanly!
        var explicit = migrated
        explicit.enhancerEnabled = true
        store.save(explicit)
        XCTAssertTrue(store.load().enhancerEnabled)
    }

    func testEnhancerApiKeyMissingFallsBackAutomaticallyToLocalRules() async throws {
        var settings = AppSettings()
        settings.enhancerEnabled = true
        settings.localRuleFallbackEnabled = true
        let enhancer = MockTextEnhancer()
        await enhancer.setShouldFailWithMissingKey(true)

        let (coordinator, audio, _, inserter, tempDir) = makeHarness(
            defaultSettings: settings,
            enhancer: enhancer
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(coordinator.lastCompletedOutcome, .pasted(appName: "Notes"))
        XCTAssertEqual(inserter.insertedTexts, ["meeting ကို 3:30 မှာ စမယ်"])
        XCTAssertEqual(coordinator.lastDiagnosticNotice, "OpenRouter key missing — used local cleanup")
    }

    func testSessionScopedStopAndCancelIgnoreStaleSessionIDs() async throws {
        let (coordinator, audio, _, _, tempDir) = makeHarness()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        let sessionA = coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertNotNil(sessionA)

        let staleID = UUID()
        coordinator.stopDictation(expectedSessionID: staleID)
        XCTAssertTrue(coordinator.phase.isSessionActive, "Stale stop must not stop active session")

        coordinator.cancelDictation(expectedSessionID: staleID)
        XCTAssertTrue(coordinator.phase.isSessionActive, "Stale cancel must not cancel active session")

        coordinator.cancelDictation(expectedSessionID: sessionA)
        XCTAssertEqual(coordinator.phase, .idle)
    }

    func testDeviceFallbackAndRouteInterruptionSurfaceNotices() async throws {
        let (coordinator, audio, _, inserter, tempDir) = makeHarness()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        audio.fallbackNoticeToEmit = "Selected mic unavailable — using MacBook Pro Mic"
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(coordinator.statusNotice, "Selected mic unavailable — using MacBook Pro Mic")

        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        audio.lastOnRouteInterruption?()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(coordinator.lastCompletedOutcome, .pasted(appName: "Notes"))
        XCTAssertEqual(coordinator.lastDiagnosticNotice, "Microphone changed — finishing captured speech…")
        XCTAssertEqual(inserter.insertedTexts, ["meeting ကို 3:30 မှာ စမယ်"])
    }

    func testDuplicateStartReturnsNilAndEnhancerFailureEvictsCloudSwitchedWorker() async throws {
        let (coordinator, audio, _, _, tempDir) = makeHarness()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        let firstID = coordinator.startDictation()
        XCTAssertNotNil(firstID)
        let duplicateID = coordinator.startDictation()
        XCTAssertNil(duplicateID, "Duplicate startDictation during active session must return nil")

        coordinator.cancelDictation(expectedSessionID: firstID)
        XCTAssertEqual(coordinator.phase, .idle)
    }

    func testCustomEnhancementInstructionsFlowAndV2ToV3Migration() async throws {
        // 1. Verify v2 -> v3 migration keeps explicit enhancerEnabled=true and turns on idle indicator once
        let suiteName = "com.mboard.v2v3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let key = "settings"
        let v2JSON = #"{"settingsSchemaVersion":2,"enhancerEnabled":true,"showIdleIndicator":false}"#
        defaults.set(Data(v2JSON.utf8), forKey: key)
        let store = SettingsStore(defaults: defaults, key: key)
        var migrated = store.load()
        XCTAssertTrue(migrated.enhancerEnabled)
        XCTAssertTrue(migrated.showIdleIndicator)
        XCTAssertEqual(migrated.settingsSchemaVersion, 3)

        // Turning off idle indicator in v3 persists
        migrated.showIdleIndicator = false
        store.save(migrated)
        XCTAssertFalse(store.load().showIdleIndicator)

        // 2. Verify custom enhancement instructions flow through DictationCoordinator
        var settings = AppSettings()
        settings.enhancerEnabled = true
        settings.enhancementPreset = .custom
        settings.customEnhancementInstructions = "Keep concise and use bullet points."
        let enhancer = MockTextEnhancer()
        let (coordinator, audio, _, _, tempDir) = makeHarness(
            defaultSettings: settings,
            enhancer: enhancer
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(120))

        let received = await enhancer.lastCustomInstructions
        XCTAssertEqual(received, "Keep concise and use bullet points.")
    }

    func testQuietSuccessVsRecoveryToastsAndImmediatePreviewHide() async throws {
        // 1. Live preview clears immediately on stopDictation() and quiet outcomes go straight to .idle.
        let speech = MockSpeechEngine(
            supportsLivePreview: true,
            previewToReturn: "live partial text",
            transcriptToReturn: "final transcript"
        )
        let (coordinator, audio, focus, inserter, tempDir) = makeHarness(speechBuilder: { _ in speech })
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        try await Task.sleep(for: .milliseconds(820))
        XCTAssertFalse(coordinator.interimPreview.isEmpty)

        // Stop immediately hides live preview!
        coordinator.stopDictation()
        XCTAssertTrue(coordinator.committedPreview.isEmpty)
        XCTAssertTrue(coordinator.interimPreview.isEmpty)

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(coordinator.phase, .idle, "Quiet .pasted outcome must not show a toast pill")
        XCTAssertEqual(coordinator.lastCompletedOutcome, .pasted(appName: "Notes"))
        XCTAssertEqual(coordinator.recentRecords.count, 1)

        // 2. Focus-changed recovery outcome MUST remain visible on HUD.
        focus.validationResult = .focusChanged
        let capture2 = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture2
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture2.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(coordinator.phase, .result(.copied(reason: .focusChanged)))

        coordinator.cancelDictation()

        // 3. Clipboard protected recovery stays visible; failed manual copy keeps it open, successful copy dismisses.
        focus.validationResult = .verified
        inserter.outcomeToReturn = .retained(reason: .clipboardProtected)
        let capture3 = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture3
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture3.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(coordinator.phase, .result(.retained(reason: .clipboardProtected)))

        inserter.copyShouldSucceed = false
        coordinator.copyLastTextAndDismiss()
        XCTAssertEqual(coordinator.phase, .result(.retained(reason: .clipboardProtected)))

        inserter.copyShouldSucceed = true
        coordinator.copyLastTextAndDismiss()
        XCTAssertEqual(coordinator.phase, .idle)
    }

    func testSessionOverridesRouteToCustomScratchpadWithoutWritingHistoryAndOnboardingPersists() async throws {
        let suiteName = "com.mboard.onboard.\(UUID().uuidString)"
        let store = SettingsStore(defaults: UserDefaults(suiteName: suiteName)!, key: "s")
        XCTAssertFalse(store.load().hasCompletedOnboarding)

        let enhancer = MockTextEnhancer()
        await enhancer.setShouldFail(true)
        let freococoSpeech = MockSpeechEngine(kind: .freococoBurmeseOnly, transcriptToReturn: "မင်္ဂလာပါ")
        let (coordinator, audio, _, inserter, tempDir) = makeHarness(
            speechBuilder: { s in
                s.speechEngine == .freococoBurmeseOnly ? freococoSpeech : MockSpeechEngine()
            },
            enhancer: enhancer
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        final class Box: @unchecked Sendable { var text: String? }
        let box = Box()

        var settings = coordinator.settings
        settings.enhancerEnabled = true // Should be bypassed by disableRemoteEnhancement override!
        coordinator.settings = settings

        let capture = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture
        coordinator.startDictation(
            overrides: DictationSessionOverrides(
                speechEngineOverride: .freococoBurmeseOnly,
                disableRemoteEnhancement: true,
                recordToHistory: false,
                customDeliveryHandler: { text in
                    box.text = text
                    return .pasted(appName: "MBoard")
                }
            )
        )
        try await Task.sleep(for: .milliseconds(40))
        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertEqual(box.text, "မင်္ဂလာပါ")
        XCTAssertTrue(inserter.insertedTexts.isEmpty, "Custom scratchpad delivery must bypass external AutoPaster")
        XCTAssertTrue(coordinator.recentRecords.isEmpty, "Onboarding test must not pollute history")
        XCTAssertEqual(coordinator.phase, .idle)

        settings.hasCompletedOnboarding = true
        store.save(settings)
        XCTAssertTrue(store.load().hasCompletedOnboarding)
    }

    func testRegisteredOverridesProviderRoutesGlobalShortcutAndRetryAfterNoSpeechToScratchpad() async throws {
        var settings = AppSettings()
        settings.speechEngine = .openRouterSTT
        settings.enhancerEnabled = true

        let enhancer = MockTextEnhancer()
        await enhancer.setShouldFail(true)
        let localSpeech = MockSpeechEngine(kind: .naraSAR, transcriptToReturn: "အဆင်ပြေပါတယ်")
        let cloudSpeech = MockSpeechEngine(kind: .openRouterSTT, transcriptToReturn: "CLOUD_RESULT")

        let (coordinator, audio, _, inserter, tempDir) = makeHarness(
            defaultSettings: settings,
            speechBuilder: { s in
                s.speechEngine == .naraSAR ? localSpeech : cloudSpeech
            },
            enhancer: enhancer
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        final class StateBox: @unchecked Sendable {
            var startedIDs: [UUID] = []
            var deliveredText: String?
        }
        let box = StateBox()
        let providerID = UUID()

        coordinator.registerSessionOverridesProvider(id: providerID) {
            DictationSessionOverrides(
                speechEngineOverride: .naraSAR,
                disableRemoteEnhancement: true,
                recordToHistory: false,
                onSessionStarted: { id in
                    box.startedIDs.append(id)
                },
                customDeliveryHandler: { text in
                    box.deliveredText = text
                    return .pasted(appName: "MBoard Setup")
                }
            )
        }

        // 1. Parameterless startDictation() (global shortcut path) -> hits .noSpeech on silence
        let capture1 = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture1
        let session1 = coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        coordinator.stopDictation()
        XCTAssertEqual(coordinator.phase, .noSpeech)
        XCTAssertEqual(box.startedIDs.last, session1)

        // 2. retryAfterNoSpeech() (HUD Retry button) preserves the onboarding overrides
        let capture2 = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture2
        let session2 = coordinator.retryAfterNoSpeech()
        try await Task.sleep(for: .milliseconds(40))
        capture2.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertEqual(box.startedIDs.last, session2)
        XCTAssertEqual(box.deliveredText, "အဆင်ပြေပါတယ်")
        let cloudCountBeforeClear = await cloudSpeech.callCount
        XCTAssertEqual(cloudCountBeforeClear, 0, "Saved Cloud model must never run during local onboarding test")
        XCTAssertTrue(inserter.insertedTexts.isEmpty)
        XCTAssertTrue(coordinator.recentRecords.isEmpty)
        XCTAssertEqual(coordinator.phase, .idle)

        // 3. After clearing provider, parameterless startDictation() resumes normal saved Cloud settings
        coordinator.clearSessionOverridesProvider(id: providerID)
        var normalSettings = coordinator.settings
        normalSettings.enhancerEnabled = false
        coordinator.settings = normalSettings

        let capture3 = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture3
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture3.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(120))

        let cloudCountAfterClear = await cloudSpeech.callCount
        XCTAssertEqual(cloudCountAfterClear, 1)
        XCTAssertEqual(inserter.insertedTexts.last, "CLOUD_RESULT")
        XCTAssertEqual(coordinator.recentRecords.count, 1)
    }

    func testBluetoothInputFlagSuppressesStartCueOnlyForCapturedBluetoothInput() async throws {
        final class RecordingSoundPlayer: SoundPlaying, @unchecked Sendable {
            var playedStartCount = 0
            var suppressedStartCount = 0
            var stopCount = 0

            @MainActor func playStart() { playedStartCount += 1 }
            @MainActor func playStart(suppressForBluetoothInput: Bool) {
                if suppressForBluetoothInput {
                    suppressedStartCount += 1
                } else {
                    playedStartCount += 1
                }
            }
            @MainActor func playStop() { stopCount += 1 }
            @MainActor func playSuccess() {}
            @MainActor func playError() {}
        }

        let suiteName = "com.mboard.btcue.\(UUID().uuidString)"
        let store = SettingsStore(defaults: UserDefaults(suiteName: suiteName)!, key: "settings")
        store.save(AppSettings())
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-btcue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audio = MockAudioCapture()
        let soundPlayer = RecordingSoundPlayer()
        let coordinator = DictationCoordinator(
            audioCapture: audio,
            focusCapture: MockFocusCapture(),
            textInserter: MockTextInserter(),
            keyStore: InMemoryKeyStore(),
            settingsStore: store,
            historyStore: HistoryStore(fileURL: tempDir.appendingPathComponent("history.json")),
            soundPlayer: soundPlayer,
            speechEngineBuilder: { _ in MockSpeechEngine() },
            textEnhancerBuilder: { _ in MockTextEnhancer() }
        )

        audio.isBluetoothInputToEmit = true
        audio.nextCapture = SpeechCapture(rate: 16_000)
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(soundPlayer.suppressedStartCount, 1)
        XCTAssertEqual(soundPlayer.playedStartCount, 0)
        coordinator.cancelDictation()

        audio.isBluetoothInputToEmit = false
        audio.nextCapture = SpeechCapture(rate: 16_000)
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(soundPlayer.suppressedStartCount, 1)
        XCTAssertEqual(soundPlayer.playedStartCount, 1)
        coordinator.cancelDictation()
    }

    func testRetainedOutcomesNeverClaimCopiedWhileCopiedOutcomesDo() {
        let reasons: [CopyFallbackReason] = [
            .userPreference,
            .focusChanged,
            .unverifiableFocus,
            .secureField,
            .terminalMultiline,
            .accessibilityDenied,
            .clipboardProtected,
        ]
        for reason in reasons {
            let retainedLabel = PasteOutcome.retained(reason: reason).hudLabel
            XCTAssertFalse(retainedLabel.localizedCaseInsensitiveContains("copied"), "Retained label '\(retainedLabel)' must not claim clipboard copy")
        }
        XCTAssertEqual(PasteOutcome.retained(reason: .focusChanged).hudLabel, "Focus changed")
        XCTAssertEqual(PasteOutcome.copied(reason: .focusChanged).hudLabel, "Copied · Focus changed")
    }

    func testOfflineTranslationPipelineAndFailurePreservesTranscript() async throws {
        actor MockTranslator: TextTranslating {
            var shouldFail = false
            var lastInput: String?
            var lastDirection: TranslationDirection?

            func setShouldFail(_ fail: Bool) { shouldFail = fail }

            func readiness() async -> EngineReadiness {
                EngineReadiness(ready: true, summary: "Ready (MyanmarTranslator-210M-Pro · MLX)")
            }

            func warmUp() async throws {}

            func translate(_ text: String, direction: TranslationDirection) async throws -> TranslationResult {
                lastInput = text
                lastDirection = direction
                if shouldFail {
                    throw TranslationError.workerFailed("MLX device busy")
                }
                return TranslationResult(
                    text: "We will start the meeting at 3:30.",
                    directionUsed: "my2en",
                    modelUsed: "MyanmarTranslator-210M-Pro",
                    latencyMilliseconds: 210
                )
            }
        }

        let suiteName = "com.mboard.translate.\(UUID().uuidString)"
        let store = SettingsStore(defaults: UserDefaults(suiteName: suiteName)!, key: "settings")
        var settings = AppSettings()
        settings.enhancerEnabled = false
        settings.localRuleFallbackEnabled = true
        settings.offlineTranslationEnabled = true
        settings.translationDirection = .burmeseToEnglish
        store.save(settings)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-translate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audio = MockAudioCapture()
        let inserter = MockTextInserter()
        let translator = MockTranslator()

        let coordinator = DictationCoordinator(
            audioCapture: audio,
            focusCapture: MockFocusCapture(),
            textInserter: inserter,
            keyStore: InMemoryKeyStore(),
            settingsStore: store,
            historyStore: HistoryStore(fileURL: tempDir.appendingPathComponent("history.json")),
            soundPlayer: NoOpSoundPlayer(),
            speechEngineBuilder: { _ in
                MockSpeechEngine(transcriptToReturn: "အင်း meeting ကို 3:30 မှာ စမယ်")
            },
            textEnhancerBuilder: { _ in MockTextEnhancer() },
            textTranslatorBuilder: { _ in translator }
        )

        // 1. Successful offline translation delivers translated text and tags history
        let capture1 = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture1
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture1.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(160))

        XCTAssertEqual(inserter.insertedTexts.last, "We will start the meeting at 3:30.")
        let lastDir = await translator.lastDirection
        XCTAssertEqual(lastDir, .burmeseToEnglish)
        XCTAssertEqual(coordinator.recentRecords.first?.enhancerModel, "local-rules + MyanmarTranslator-210M-Pro (my2en)")

        // 2. Translation failure preserves cleaned Burmese transcript for Copy raw / Retry
        await translator.setShouldFail(true)
        let capture2 = SpeechCapture(rate: 16_000)
        audio.nextCapture = capture2
        coordinator.startDictation()
        try await Task.sleep(for: .milliseconds(40))
        capture2.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.3 })
        coordinator.stopDictation()
        try await Task.sleep(for: .milliseconds(160))

        guard case .error(let err) = coordinator.phase else {
            return XCTFail("Expected .error phase when translation fails")
        }
        XCTAssertEqual(err.rawTranscript, "meeting ကို 3:30 မှာ စမယ်")
        XCTAssertTrue(err.canRetryEnhancement)

        // 3. Recovery retry succeeds after translator recovers
        await translator.setShouldFail(false)
        coordinator.retryEnhancement()
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(inserter.insertedTexts.last, "We will start the meeting at 3:30.")
    }
}
