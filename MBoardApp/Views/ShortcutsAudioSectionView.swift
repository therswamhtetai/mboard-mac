import MBoardCore
import SwiftUI

struct ShortcutsAudioSectionView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var hotKeyManager: HotKeyManager
    let audioService: AudioCaptureService
    @ObservedObject var permissions: PermissionsService

    @State private var devices: [AudioInputDevice] = []
    @StateObject private var micTester = MicLevelTester()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                NotionPageHeader(
                    "Shortcuts & Audio",
                    subtitle: "Configure your global dictation trigger, floating HUD indicator, and microphone input."
                )

                shortcutsCard
                hudAndAudioCuesCard
                microphoneCard
            }
            .padding(32)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            devices = audioService.availableInputDevices()
            permissions.refresh()
        }
        .onDisappear {
            micTester.stop()
        }
    }

    private var shortcutsCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                NotionSectionHeading("Dictation Shortcut & Trigger")

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Global dictation shortcut")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Works in any app without requiring Input Monitoring.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                    Spacer()
                    HotKeyRecorderView(
                        binding: $coordinator.settings.hotKey,
                        registrationError: hotKeyManager.chordRegistrationError
                    )
                }

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cancel active dictation")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Active only while recording or processing — never interferes with Escape when idle.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                    Spacer()
                    KeyCapView(label: "Esc")
                }

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Trigger behavior")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(MBoardTheme.primaryInk)
                            Text(coordinator.settings.triggerMode.description)
                                .font(.system(size: 12))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }
                        Spacer()
                        NotionSegmentedPicker(
                            options: TriggerMode.allCases,
                            selection: $coordinator.settings.triggerMode,
                            label: \.displayName
                        )
                        .frame(width: 220)
                    }

                    if coordinator.settings.triggerMode == .pushToTalk {
                        HStack(spacing: 12) {
                            Text("Tap cancel threshold")
                                .font(.system(size: 12.5))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                            Spacer()
                            Slider(
                                value: Binding(
                                    get: { Double(coordinator.settings.pushToTalkMinHoldMs) },
                                    set: { coordinator.settings.pushToTalkMinHoldMs = Int($0) }
                                ),
                                in: 80...350,
                                step: 10
                            )
                            .tint(MBoardTheme.primaryInk)
                            .frame(width: 180)
                            Text("\(coordinator.settings.pushToTalkMinHoldMs) ms")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(MBoardTheme.primaryInk)
                                .frame(width: 54, alignment: .trailing)
                        }
                        .padding(.top, 4)
                    }
                }

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Optional single-key trigger")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(MBoardTheme.primaryInk)
                            Text("Tap or hold a single modifier key solo without pressing any other key.")
                                .font(.system(size: 12))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }
                        Spacer()
                        Picker("", selection: $coordinator.settings.singleModifierTrigger) {
                            ForEach(SingleModifierTrigger.allCases) { trigger in
                                Text(trigger.displayName).tag(trigger)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    if coordinator.settings.singleModifierTrigger != .none {
                        if !permissions.inputMonitoringGranted {
                            HStack(spacing: 10) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MBoardTheme.primaryInk)
                                Text("Input Monitoring permission is required for single-modifier triggers.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MBoardTheme.secondaryInk)
                                Spacer()
                                Button("Open Input Monitoring") {
                                    permissions.requestOrOpenInputMonitoring()
                                }
                                .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                            }
                            .padding(10)
                            .background(MBoardTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } else if let err = hotKeyManager.singleModifierError {
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundStyle(MBoardTheme.destructiveInk)
                        }
                    }
                }
            }
        }
    }

    private var hudAndAudioCuesCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                NotionSectionHeading("Floating HUD & Feedback")

                Toggle(isOn: $coordinator.settings.showIdleIndicator) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show minimal bottom bar when idle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Displays a subtle monochrome bar at bottom-center. Click to dictate or drag to reposition.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                Toggle(isOn: $coordinator.settings.livePreviewEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show live transcription preview above HUD")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Streams partial text above the capsule while speaking with local engines.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                Toggle(isOn: $coordinator.settings.playFeedbackSounds) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Play start and completion sound cues")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Subtle system tones when recording starts, finishes, or encounters an error.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())
            }
        }
    }

    private var microphoneCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                NotionSectionHeading("Microphone Input")

                HStack(spacing: 10) {
                    Text("Input device")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MBoardTheme.primaryInk)
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { coordinator.settings.selectedMicrophoneID ?? "" },
                            set: { coordinator.settings.selectedMicrophoneID = $0.isEmpty ? nil : $0 }
                        )
                    ) {
                        Text("System Default Microphone").tag("")
                        ForEach(devices) { dev in
                            Text(dev.isDefault ? "\(dev.name) (Default)" : dev.name).tag(dev.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 260)

                    Button {
                        devices = audioService.availableInputDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    .help("Refresh audio devices")
                }

                HStack(spacing: 12) {
                    Button(micTester.isTesting ? "Stop test" : "Test microphone") {
                        if micTester.isTesting {
                            micTester.stop()
                        } else {
                            micTester.start(preferredDeviceID: coordinator.settings.selectedMicrophoneID, service: audioService)
                        }
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                    NotionProgressBar(value: Double(micTester.level))
                }

                if let micError = micTester.errorMessage {
                    Text(micError)
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.destructiveInk)
                }
            }
        }
    }
}

@MainActor
private final class MicLevelTester: ObservableObject {
    @Published var isTesting = false
    @Published var level: Float = 0
    @Published var errorMessage: String?

    private var captureHandle: CaptureSessionHandle?
    private var capture: SpeechCapture?
    private var audioService: AudioCaptureService?
    private var startTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?

    func start(preferredDeviceID: String?, service: AudioCaptureService) {
        stop()
        self.audioService = service
        self.errorMessage = nil
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if service.permissionStatus() == .notDetermined {
                _ = await service.requestPermission()
            }
            guard !Task.isCancelled else { return }
            guard service.permissionStatus() == .authorized else {
                self.errorMessage = "Microphone permission is required. Open Permissions & Paste to grant access."
                return
            }
            do {
                let result = try service.startCapture(
                    preferredDeviceID: preferredDeviceID,
                    onMaxDuration: nil,
                    onConfigurationInterrupted: { [weak self] in
                        Task { @MainActor [weak self] in
                            self?.stop()
                        }
                    }
                )
                guard !Task.isCancelled else {
                    service.cancelCapture(handle: result.handle)
                    return
                }
                self.captureHandle = result.handle
                self.capture = result.capture
                self.errorMessage = result.deviceFallbackNotice
                self.isTesting = true
                self.timerTask = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        guard let self, let cap = self.capture else { return }
                        self.level = cap.takeMeterLevel()
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                }
            } catch {
                self.isTesting = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        timerTask?.cancel()
        timerTask = nil
        if let handle = captureHandle {
            audioService?.cancelCapture(handle: handle)
        }
        captureHandle = nil
        capture = nil
        isTesting = false
        level = 0
    }
}
