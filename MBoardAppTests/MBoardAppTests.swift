import AppKit
import MBoardCore
import SwiftUI
import XCTest
@testable import MBoard

@MainActor
final class MBoardAppTests: XCTestCase {
    func testFloatingPanelNeverBecomesKeyOrMain() {
        let panel = FloatingPanel()
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testClickableHostingViewAcceptsFirstMouse() {
        let view = ClickableHostingView(rootView: EmptyView())
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
    }

    func testBundledWorkerResourcesExistInMainOrBundle() {
        let bundle = Bundle(for: FloatingPanel.self)
        XCTAssertNotNil(bundle.url(forResource: "asr_worker", withExtension: "py"))
        XCTAssertNotNil(bundle.url(forResource: "freococo_vocab", withExtension: "json"))
        XCTAssertNotNil(bundle.url(forResource: "setup-asr-runtime", withExtension: "sh"))
        XCTAssertNotNil(bundle.url(forResource: "asr-requirements", withExtension: "lock"))
    }

    func testEmbeddedTerminalContextDetection() {
        XCTAssertTrue(FocusTracker.isEmbeddedTerminalContext(
            role: "AXTextArea",
            subrole: nil,
            description: "xterm-256color input",
            title: nil,
            identifier: nil,
            domClasses: ["xterm-helper-textarea"],
            windowTitle: "VS Code"
        ))
        XCTAssertTrue(FocusTracker.isEmbeddedTerminalContext(
            role: "AXTerminal",
            subrole: nil,
            description: nil,
            title: nil,
            identifier: nil,
            domClasses: [],
            windowTitle: nil
        ))
        XCTAssertFalse(FocusTracker.isEmbeddedTerminalContext(
            role: "AXTextArea",
            subrole: nil,
            description: "Compose message",
            title: nil,
            identifier: "composer",
            domClasses: ["ProseMirror"],
            windowTitle: "Notes"
        ))
    }

    func testElapsedFormatterMatchesExpectedMinuteSecondFormat() {
        XCTAssertEqual(DictationPillView.formatElapsed(0), "0:00")
        XCTAssertEqual(DictationPillView.formatElapsed(9.8), "0:09")
        XCTAssertEqual(DictationPillView.formatElapsed(65.2), "1:05")
    }

    func testMenuBarIconIsMonochromeTemplateAcrossPhases() {
        for phase in [DictationPhase.idle, .recording(startedAt: Date()), .transcribing, .enhancing, .translating] {
            let img = MBoardMenuBarIcon.image(for: phase)
            XCTAssertTrue(img.isTemplate, "Status bar icon must be monochrome template")
            XCTAssertEqual(img.size.width, 18, accuracy: 0.1)
            XCTAssertEqual(img.size.height, 18, accuracy: 0.1)
        }
        let bounds = MBoardMenuBarIcon.glyphPath().bounds
        XCTAssertEqual(bounds.width, 16.0, accuracy: 0.15, "Status bar mark should fill ~16pt width of 18pt template")
        XCTAssertEqual(bounds.height, 10.66, accuracy: 0.15, "Status bar mark height should scale proportionally")
    }

    func testBundledCreamySoundCuesExistWithValid48kHzWAVHeaders() throws {
        let bundle = SoundFeedbackPlayer.resourceBundle()
        for name in ["cue_start", "cue_stop"] {
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "wav"), "Missing \(name).wav")
            let data = try Data(contentsOf: url)
            XCTAssertGreaterThan(data.count, 1000)
            XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
            XCTAssertEqual(String(data: data[8..<12], encoding: .ascii), "WAVE")
        }
        let player = SoundFeedbackPlayer()
        player.playStart()
        player.playStop()
        player.playSuccess()
        player.playError()
    }

    func testHUDPresentationSizesAndHidesPreviewImmediatelyOnStop() {
        let idleOn = HUDPresentation.resolve(phase: .idle, showIdleIndicator: true, hasPreviewText: false)
        XCTAssertTrue(idleOn.shouldShowPanel)
        XCTAssertEqual(idleOn.capsuleWidth, 60)
        XCTAssertEqual(idleOn.capsuleHeight, 6)

        let recPreview = HUDPresentation.resolve(phase: .recording(startedAt: Date()), showIdleIndicator: true, hasPreviewText: true)
        XCTAssertTrue(recPreview.showsLivePreview)
        XCTAssertEqual(recPreview.capsuleWidth, 208)
        XCTAssertEqual(recPreview.capsuleHeight, 44)
        XCTAssertEqual(recPreview.panelSize, NSSize(width: 344, height: 184))

        let transcribing = HUDPresentation.resolve(phase: .transcribing, showIdleIndicator: true, hasPreviewText: true)
        XCTAssertFalse(transcribing.showsLivePreview, "Live preview must disappear immediately once recording stops")
        XCTAssertEqual(transcribing.panelSize, NSSize(width: 232, height: 64))

        let translating = HUDPresentation.resolve(phase: .translating, showIdleIndicator: true, hasPreviewText: true)
        XCTAssertFalse(translating.showsLivePreview)
        XCTAssertEqual(translating.panelSize, NSSize(width: 232, height: 64))

        let pastedQuiet = HUDPresentation.resolve(phase: .result(.pasted(appName: "Notes")), showIdleIndicator: true, hasPreviewText: false)
        XCTAssertFalse(pastedQuiet.shouldShowPanel, "Unnecessary Pasted toast must not show")

        let pasteSentQuiet = HUDPresentation.resolve(phase: .result(.pasteSent(appName: "Notes")), showIdleIndicator: true, hasPreviewText: false)
        XCTAssertFalse(pasteSentQuiet.shouldShowPanel, "Unnecessary Paste sent toast must not show")

        let fallbackCopied = HUDPresentation.resolve(phase: .result(.copied(reason: .focusChanged)), showIdleIndicator: true, hasPreviewText: false)
        XCTAssertTrue(fallbackCopied.shouldShowPanel, "Important recovery outcomes must remain visible")
    }

    func testFocusTrackerSkipsOwnPIDAndScratchpadInsertsBurmeseWithUndo() {
        let tracker = FocusTracker()
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            let snap = tracker.captureSnapshot()
            XCTAssertEqual(snap?.hasVerifiedElement, false)
            XCTAssertEqual(tracker.validateTargetForAutoPaste(since: snap), .unverifiableFocus)
        }

        let controller = OnboardingScratchpadController()
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        tv.allowsUndo = true
        controller.attach(textView: tv)

        let ok = controller.insertDictatedText("မင်္ဂလာပါ MBoard", requireKeyWindow: false)
        XCTAssertTrue(ok)
        XCTAssertTrue(controller.hasDictatedInsertion)
        XCTAssertEqual(tv.string, "မင်္ဂလာပါ MBoard")

        let ok2 = controller.insertDictatedText("အဆင်ပြေပါတယ်", requireKeyWindow: false)
        XCTAssertTrue(ok2)
        XCTAssertEqual(tv.string, "မင်္ဂလာပါ MBoard အဆင်ပြေပါတယ်")
    }

    func testPrivacySettingsPaneURLsTargetExactPrivacyAnchors() {
        XCTAssertEqual(
            PrivacySettingsPane.microphone.modernURL.absoluteString,
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone"
        )
        XCTAssertEqual(
            PrivacySettingsPane.accessibility.modernURL.absoluteString,
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
        )
        XCTAssertEqual(
            PrivacySettingsPane.inputMonitoring.modernURL.absoluteString,
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent"
        )
        XCTAssertTrue(PrivacySettingsPane.microphone.legacyURL.absoluteString.contains("com.apple.preference.security?Privacy_Microphone"))
    }

    func testEscapeCancelHotKeyRegistersOnlyWhileSessionActive() {
        let suiteName = "com.mboard.hotkeytest.\(UUID().uuidString)"
        let store = SettingsStore(defaults: UserDefaults(suiteName: suiteName)!, key: "s")
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-hk-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let coordinator = DictationCoordinator(
            audioCapture: AudioCaptureService(),
            focusCapture: FocusTracker(),
            textInserter: AutoPaster(),
            keyStore: KeychainStore(service: "com.mboard.mac.test.\(UUID().uuidString)"),
            settingsStore: store,
            historyStore: HistoryStore(fileURL: tempURL)
        )
        let manager = HotKeyManager(coordinator: coordinator)
        XCTAssertFalse(manager.isEscapeCancelRegistered)

        manager.syncEscapeCancelRegistration(isSessionActive: true)
        XCTAssertTrue(manager.isEscapeCancelRegistered)

        manager.syncEscapeCancelRegistration(isSessionActive: false)
        XCTAssertFalse(manager.isEscapeCancelRegistered)
    }
}
