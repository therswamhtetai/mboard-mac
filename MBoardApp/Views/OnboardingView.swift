import AppKit
import Darwin
import MBoardCore
import SwiftUI

public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case checkMac = 1
    case permissions = 2
    case model = 3
    case tryIt = 4

    public var id: Int { rawValue }

    public var shortTitle: String {
        switch self {
        case .checkMac: return "Check Mac"
        case .permissions: return "Permissions"
        case .model: return "Model"
        case .tryIt: return "Try It"
        }
    }
}

struct SystemCapabilitySnapshot: Equatable, Sendable {
    let architectureLabel: String
    let isAppleSiliconHardware: Bool
    let isRunningUnderRosetta: Bool
    let physicalMemoryGB: Int
    let availableDiskGB: Double
    let osVersionString: String

    var supportsLocalMLX: Bool {
        isAppleSiliconHardware
    }

    static func probe() -> SystemCapabilitySnapshot {
        let translated = sysctlInt("sysctl.proc_translated") == 1
        #if arch(arm64)
        let isArmBinary = true
        #else
        let isArmBinary = false
        #endif
        let isAppleSilicon = isArmBinary || translated
        let archLabel: String
        if translated {
            archLabel = "Apple Silicon (Rosetta)"
        } else if isArmBinary {
            archLabel = "Apple Silicon (arm64)"
        } else {
            archLabel = "Intel (x86_64)"
        }

        let memBytes = ProcessInfo.processInfo.physicalMemory
        let memGB = Int((Double(memBytes) / 1_073_741_824.0).rounded())

        let supportDir = MBoardPaths.applicationSupportDirectory
        let diskBytes: Int64 = (try? supportDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
            ?? (try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
            ?? 0
        let diskGB = Double(diskBytes) / 1_000_000_000.0

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osStr = "macOS \(os.majorVersion).\(os.minorVersion)"

        return SystemCapabilitySnapshot(
            architectureLabel: archLabel,
            isAppleSiliconHardware: isAppleSilicon,
            isRunningUnderRosetta: translated,
            physicalMemoryGB: memGB,
            availableDiskGB: diskGB,
            osVersionString: osStr
        )
    }

    private static func sysctlInt(_ name: String) -> Int32 {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname(name, &value, &size, nil, 0) == 0 {
            return value
        }
        return 0
    }
}

struct OnboardingView: View {
    @ObservedObject var runtime: AppRuntime
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var setupRunner: RuntimeSetupRunner
    @ObservedObject var permissions: PermissionsService
    let keyStore: any APIKeyStoring
    let finishOnboarding: () -> Void
    let closeOnboarding: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var scratchpad = OnboardingScratchpadController()

    @State private var step: OnboardingStep = .checkMac
    @State private var systemInfo = SystemCapabilitySnapshot.probe()
    @State private var copiedUV = false
    @State private var copyOnlyFallbackChoice = false
    @State private var draftEngine: SpeechEngineKind = .naraSAR
    @State private var readinessMap: [SpeechEngineKind: EngineReadiness] = [:]
    @State private var cloudKeyInput = ""
    @State private var hasStoredCloudKey = false
    @State private var cloudKeyError: String?
    @State private var activeTestSessionID: UUID?
    @State private var overridesRegistrationID = UUID()
    @State private var pendingManualInsertText: String?
    @State private var insertedTranscriptPreview: String?
    @State private var didInitialize = false

    private var samplePhrase: String {
        if draftEngine == .freococoBurmeseOnly {
            return "မင်္ဂလာပါ ဒီနေ့ MBoard စမ်းသပ်နေပါတယ်"
        }
        return "မင်္ဂလာပါ MBoard setup အဆင်ပြေသွားပါပြီ"
    }

    private var selectedModelReady: Bool {
        if draftEngine == .openRouterSTT {
            return hasStoredCloudKey
        }
        return readinessMap[draftEngine]?.ready == true
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeader

            Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch step {
                    case .checkMac:
                        step1CheckMac
                    case .permissions:
                        step2Permissions
                    case .model:
                        step3ChooseModel
                    case .tryIt:
                        step4TryDictation
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(MBoardTheme.canvas)

            Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

            bottomFooter
        }
        .frame(width: 680, height: 620)
        .background(MBoardTheme.canvas)
        .onAppear {
            if !didInitialize {
                didInitialize = true
                draftEngine = coordinator.settings.speechEngine
                copyOnlyFallbackChoice = !coordinator.settings.autoPasteEnabled
                if let requested = OnboardingStep(rawValue: runtime.onboardingStep) {
                    step = requested
                }
            }
            refreshSystemAndPermissions()
            syncOnboardingOverridesRegistration()
            Task { await refreshModelReadiness() }
        }
        .onChange(of: runtime.onboardingStep) { _, val in
            if let requested = OnboardingStep(rawValue: val) {
                step = requested
            }
        }
        .onChange(of: step) { _, _ in
            syncOnboardingOverridesRegistration()
        }
        .onChange(of: draftEngine) { _, _ in
            syncOnboardingOverridesRegistration()
        }
        .onChange(of: setupRunner.isRunning) { _, running in
            if !running {
                Task { await refreshModelReadiness() }
            }
        }
        .onDisappear {
            coordinator.clearSessionOverridesProvider(id: overridesRegistrationID)
            cancelTestIfActive()
        }
    }

    // MARK: - Chrome (Top Stepper & Fixed Footer)

    private var topHeader: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Spacer()
                MBoardLogoBadge(size: 20)
                Text("MBoard Setup")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(MBoardTheme.primaryInk)
                Spacer()
            }
            .padding(.top, 14)

            HStack(spacing: 8) {
                ForEach(OnboardingStep.allCases) { item in
                    let isCurrent = item == step
                    let isPast = item.rawValue < step.rawValue
                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(isCurrent || isPast ? MBoardTheme.primaryButtonFill : MBoardTheme.badgeNeutralFill)
                                .frame(width: 20, height: 20)
                            if isPast {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(MBoardTheme.primaryButtonText)
                            } else {
                                Text("\(item.rawValue)")
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(isCurrent ? MBoardTheme.primaryButtonText : MBoardTheme.secondaryInk)
                            }
                        }

                        Text(item.shortTitle)
                            .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                            .foregroundStyle(isCurrent || isPast ? MBoardTheme.primaryInk : MBoardTheme.secondaryInk)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if item != OnboardingStep.allCases.last {
                        Rectangle()
                            .fill(isPast ? MBoardTheme.primaryInk.opacity(0.45) : MBoardTheme.hairline)
                            .frame(minWidth: 16, maxWidth: .infinity, minHeight: 1, maxHeight: 1)
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 14)
        }
        .background(MBoardTheme.sidebar)
    }

    private var bottomFooter: some View {
        HStack(spacing: 12) {
            if step != .checkMac {
                Button("Back") {
                    if step == .tryIt { cancelTestIfActive() }
                    if let prev = OnboardingStep(rawValue: step.rawValue - 1) {
                        step = prev
                    }
                }
                .buttonStyle(NotionSecondaryButtonStyle())
            } else {
                Button("Skip setup") {
                    coordinator.clearSessionOverridesProvider(id: overridesRegistrationID)
                    cancelTestIfActive()
                    closeOnboarding()
                    dismiss()
                }
                .buttonStyle(NotionSecondaryButtonStyle())
            }

            Spacer()

            if step == .tryIt && !scratchpad.hasDictatedInsertion {
                Button("Skip test") {
                    commitAndFinish()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MBoardTheme.secondaryInk)
            }

            switch step {
            case .checkMac:
                Button("Continue") {
                    step = .permissions
                }
                .buttonStyle(NotionPrimaryButtonStyle())

            case .permissions:
                Button(permissions.microphoneGranted ? "Continue" : "Continue anyway") {
                    step = .model
                }
                .buttonStyle(NotionPrimaryButtonStyle())

            case .model:
                Button("Continue") {
                    step = .tryIt
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        scratchpad.focusEditor()
                    }
                }
                .buttonStyle(NotionPrimaryButtonStyle())
                .disabled(!selectedModelReady || setupRunner.isRunning)

            case .tryIt:
                Button("Finish & Open MBoard") {
                    commitAndFinish()
                }
                .buttonStyle(NotionPrimaryButtonStyle())
                .disabled(!scratchpad.hasDictatedInsertion)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 14)
        .background(MBoardTheme.sidebar)
    }

    // MARK: - Step 1: Check Your Mac

    private var step1CheckMac: some View {
        VStack(alignment: .leading, spacing: 20) {
            NotionPageHeader(
                "Check your Mac",
                subtitle: "MBoard checks your Mac hardware and runtime before requesting permissions or downloading models."
            )

            NotionCard(subtle: false, padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    NotionSectionHeading("System Compatibility")

                    specRow(
                        label: "Processor",
                        value: systemInfo.architectureLabel,
                        badge: systemInfo.isRunningUnderRosetta ? "Rosetta" : (systemInfo.isAppleSiliconHardware ? "Ready" : "Cloud recommended"),
                        solid: systemInfo.isAppleSiliconHardware && !systemInfo.isRunningUnderRosetta
                    )
                    Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                    specRow(
                        label: "Unified Memory",
                        value: "\(systemInfo.physicalMemoryGB) GB RAM · \(systemInfo.osVersionString)",
                        badge: "Checked",
                        solid: true
                    )
                    Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                    specRow(
                        label: "Available Disk",
                        value: String(format: "%.1f GB free", systemInfo.availableDiskGB),
                        badge: systemInfo.availableDiskGB >= 1.5 ? "Sufficient" : "Low space",
                        solid: systemInfo.availableDiskGB >= 1.5
                    )
                    Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Local ASR Runtime (`uv`)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(MBoardTheme.primaryInk)
                            Text(setupRunner.uvAvailable
                                 ? "Installed — ready to verify and run on-device speech models."
                                 : "Needed for local models (`brew install uv`). Cloud STT works without `uv`.")
                                .font(.system(size: 12))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }
                        Spacer()
                        if setupRunner.uvAvailable {
                            NotionStatusBadge(text: "Installed", systemImage: "checkmark", style: .solid)
                        } else {
                            HStack(spacing: 6) {
                                Button(copiedUV ? "Copied" : "Copy command") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString("brew install uv", forType: .string)
                                    copiedUV = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        copiedUV = false
                                    }
                                }
                                .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                                Button("Recheck") {
                                    refreshSystemAndPermissions()
                                }
                                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            }
                        }
                    }
                }
            }

            NotionCard(subtle: true, padding: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    NotionSectionHeading("What we'll set up next")
                    bulletItem("1. Allow Microphone access (required) and optional Accessibility access for auto-pasting into apps.")
                    bulletItem("2. Download a local speech model — start small with MBoard Original (78 MB) or Nara SAR (429 MB), or connect an OpenRouter Cloud key.")
                    bulletItem("3. Test real voice dictation directly in MBoard before you start working.")
                }
            }
        }
    }

    // MARK: - Step 2: Permissions

    private var step2Permissions: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                NotionPageHeader(
                    "Allow access",
                    subtitle: "Grant only what MBoard needs to listen and insert text cleanly."
                )
                Spacer()
                Button("Recheck") {
                    permissions.refresh()
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
            }

            VStack(spacing: 12) {
                PermissionRowCard(
                    title: "Microphone",
                    requirement: "Required",
                    detail: "Lets MBoard record your speech for transcription.",
                    breadcrumb: PrivacySettingsPane.microphone.breadcrumb,
                    granted: permissions.microphoneGranted,
                    actionTitle: permissions.microphoneStatus == .notDetermined ? "Request Access" : "Open Settings",
                    action: { permissions.requestOrOpenMicrophone() }
                )

                PermissionRowCard(
                    title: "Accessibility",
                    requirement: copyOnlyFallbackChoice ? "Skipped (Copy-only)" : "Recommended",
                    detail: "Auto-pastes finished transcripts directly into the active text box with ⌘V.",
                    breadcrumb: PrivacySettingsPane.accessibility.breadcrumb,
                    granted: permissions.accessibilityGranted,
                    actionTitle: "Open Settings",
                    showsAccessibilityHelp: true,
                    onRevealApp: { permissions.revealAppInFinder() },
                    onRefresh: { permissions.refresh() },
                    action: { permissions.requestOrOpenAccessibility() }
                )

                if !permissions.accessibilityGranted {
                    NotionCard(subtle: true, padding: 12) {
                        Toggle(isOn: $copyOnlyFallbackChoice) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Use copy-only mode for now (skip Accessibility)")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(MBoardTheme.primaryInk)
                                Text("Transcripts will be copied to your clipboard automatically; onboarding's built-in test still inserts directly.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(MBoardTheme.secondaryInk)
                            }
                        }
                        .toggleStyle(NotionToggleStyle())
                    }
                }

                NotionCard(subtle: true, padding: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 13))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                        Text("Input Monitoring is optional — standard shortcuts like \(coordinator.settings.hotKey.displayString) work immediately without it.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
            }
        }
    }

    // MARK: - Step 3: Choose & Download Starter Model

    private var step3ChooseModel: some View {
        VStack(alignment: .leading, spacing: 18) {
            NotionPageHeader(
                "Choose a starter model",
                subtitle: "Start with our smallest 78 MB local download, choose recommended mixed Burmese + English, or use Cloud."
            )

            VStack(alignment: .leading, spacing: 10) {
                NotionSectionHeading("Local Models", caption: "Private & offline once downloaded.")

                onboardingModelCard(
                    kind: .freococoBurmeseOnly,
                    badge: "Smallest · 78 MB",
                    extraNote: "Fast starter · Burmese script only"
                )
                onboardingModelCard(
                    kind: .naraSAR,
                    badge: "Recommended · 429 MB",
                    extraNote: "Mixed Burmese + English · Powered by Nara SAR"
                )
                onboardingModelCard(
                    kind: .rajLocalMLX,
                    badge: "970 MB · MLX",
                    extraNote: "Mixed Burmese + English MLX"
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                NotionSectionHeading("Cloud Models", caption: "Zero download — uses your OpenRouter API key.")
                onboardingCloudCard
            }
        }
    }

    @ViewBuilder
    private func onboardingModelCard(kind: SpeechEngineKind, badge: String, extraNote: String) -> some View {
        let isSelected = draftEngine == kind
        let isInstalled = readinessMap[kind]?.ready == true
        let isDownloadingThis = setupRunner.isRunning && setupRunner.activeEngine == kind

        NotionCard(subtle: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(isSelected ? MBoardTheme.primaryInk : MBoardTheme.tertiaryInk)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(kind.displayName)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(MBoardTheme.primaryInk)
                                .lineLimit(1)
                                .layoutPriority(1)
                            NotionStatusBadge(text: badge, style: isSelected ? .solid : .outline)
                            if isInstalled {
                                NotionStatusBadge(text: "Ready", systemImage: "checkmark", style: .subtle)
                            }
                        }
                        Text(extraNote)
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        if isDownloadingThis {
                            Button(setupRunner.isCancelling ? "Cancelling…" : "Cancel") {
                                setupRunner.cancel()
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            .disabled(setupRunner.isCancelling)
                            .frame(width: 112, alignment: .trailing)
                        } else if !isInstalled {
                            Button(setupRunner.lastError != nil && isSelected ? "Retry" : "Download") {
                                draftEngine = kind
                                setupRunner.downloadModel(kind, forceRuntimeReinstall: false)
                            }
                            .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                            .disabled(setupRunner.isRunning || !setupRunner.uvAvailable)
                            .frame(width: 112, alignment: .trailing)
                        } else {
                            Button(isSelected ? "Selected" : "Use model") {
                                draftEngine = kind
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            .frame(width: 112, alignment: .trailing)
                        }
                    }
                    .frame(width: 120, alignment: .trailing)
                }

                if isDownloadingThis {
                    VStack(alignment: .leading, spacing: 5) {
                        NotionProgressBar(value: setupRunner.progress)
                        HStack {
                            Text("\(setupRunner.phaseLabel): \(setupRunner.statusText)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int((setupRunner.progress * 100).rounded()))%")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }
                    }
                } else if isSelected && !setupRunner.uvAvailable {
                    Text("`uv` is required for local model downloads (see Step 1), or choose OpenRouter Cloud below.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                } else if isSelected, let err = setupRunner.lastError, !setupRunner.isRunning {
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MBoardTheme.destructiveInk)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? MBoardTheme.primaryInk.opacity(0.55) : .clear, lineWidth: 1.3)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            draftEngine = kind
        }
    }

    private var onboardingCloudCard: some View {
        let isSelected = draftEngine == .openRouterSTT
        return NotionCard(subtle: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(isSelected ? MBoardTheme.primaryInk : MBoardTheme.tertiaryInk)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(SpeechEngineKind.openRouterSTT.displayName)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(MBoardTheme.primaryInk)
                                .lineLimit(1)
                                .layoutPriority(1)
                            NotionStatusBadge(text: "Cloud model", style: .subtle)
                            if hasStoredCloudKey {
                                NotionStatusBadge(text: "Ready", systemImage: "checkmark", style: .solid)
                            }
                        }
                        Text("Sends audio to OpenRouter for transcription.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }

                    Spacer()

                    Button(isSelected ? "Selected" : "Select Cloud") {
                        draftEngine = .openRouterSTT
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    .frame(width: 112, alignment: .trailing)
                }

                if isSelected {
                    HStack(spacing: 8) {
                        NotionInputBox {
                            SecureField(
                                hasStoredCloudKey ? "•••••••••••••••••••• (saved in Keychain)" : "Paste OpenRouter API key (sk-or-v1-...)",
                                text: $cloudKeyInput
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                        }
                        Button("Save key") {
                            do {
                                try keyStore.saveOpenRouterKey(cloudKeyInput)
                                cloudKeyInput = ""
                                cloudKeyError = nil
                                refreshCloudKeyState()
                            } catch {
                                cloudKeyError = error.localizedDescription
                            }
                        }
                        .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                        .disabled(cloudKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let cloudKeyError {
                        Text(cloudKeyError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(MBoardTheme.destructiveInk)
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? MBoardTheme.primaryInk.opacity(0.55) : .clear, lineWidth: 1.3)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            draftEngine = .openRouterSTT
        }
    }

    // MARK: - Step 4: Try Dictation Live

    private var step4TryDictation: some View {
        VStack(alignment: .leading, spacing: 18) {
            NotionPageHeader(
                "Try dictating right here",
                subtitle: "Speak a short sentence using \(draftEngine.displayName) to verify your microphone and text insertion."
            )

            NotionCard(subtle: true, padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sample phrase to read aloud")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                            .textCase(.uppercase)
                        Text(samplePhrase)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 3) {
                            ForEach(coordinator.settings.hotKey.displayTokens, id: \.self) { token in
                                KeyCapView(label: token)
                            }
                        }
                        Text("or click Start · Esc cancels")
                            .font(.system(size: 11))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    NotionSectionHeading("Live Test Scratchpad")
                    Spacer()
                    testStateBadge
                }

                OnboardingScratchpadView(controller: scratchpad)
                    .frame(height: 140)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(MBoardTheme.inputBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
                    )

                HStack(spacing: 10) {
                    switch coordinator.phase {
                    case .recording:
                        Button {
                            coordinator.stopDictation(expectedSessionID: activeTestSessionID)
                        } label: {
                            Label("Stop & Insert", systemImage: "stop.fill")
                        }
                        .buttonStyle(NotionPrimaryButtonStyle(compact: true))

                        Button("Cancel (Esc)") {
                            cancelTestIfActive()
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                    case .transcribing, .enhancing, .translating:
                        Button("Cancel") {
                            cancelTestIfActive()
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                    default:
                        Button {
                            startOnboardingDictationTest()
                        } label: {
                            Label(
                                scratchpad.hasDictatedInsertion ? "Test again" : "Start dictation",
                                systemImage: "mic.fill"
                            )
                        }
                        .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                        .disabled(!permissions.microphoneGranted)

                        if !scratchpad.currentText.isEmpty {
                            Button("Clear") {
                                scratchpad.clear()
                                insertedTranscriptPreview = nil
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                        }
                    }

                    Spacer()

                    if let pending = pendingManualInsertText {
                        Button("Insert transcript") {
                            scratchpad.focusEditor()
                            if scratchpad.insertDictatedText(pending, requireKeyWindow: false) {
                                pendingManualInsertText = nil
                            }
                        }
                        .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                    }
                }

                if !permissions.microphoneGranted {
                    Text("Microphone access is required before testing. Go Back to Step 2 or click Request Access in Permissions.")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.destructiveInk)
                } else if pendingManualInsertText != nil {
                    Text("Focus moved away during transcription. Click inside the scratchpad or click Insert transcript.")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                } else if case .error(let err) = coordinator.phase {
                    Text(err.message)
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.destructiveInk)
                } else if coordinator.phase == .noSpeech {
                    Text("No speech detected — try speaking a little closer to your microphone.")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                } else if scratchpad.hasDictatedInsertion {
                    Text("Everything works! Click Finish & Open MBoard to start using MBoard anywhere on your Mac.")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.primaryInk)
                }
            }
        }
    }

    @ViewBuilder
    private var testStateBadge: some View {
        switch coordinator.phase {
        case .recording:
            NotionStatusBadge(text: "Listening… \(DictationPillView.formatElapsed(coordinator.elapsedSeconds))", style: .solid)
        case .transcribing, .enhancing, .translating:
            NotionStatusBadge(text: coordinator.phase == .translating ? "Translating…" : "Transcribing…", style: .subtle)
        default:
            if scratchpad.hasDictatedInsertion {
                NotionStatusBadge(text: "Text inserted", systemImage: "checkmark", style: .solid)
            } else {
                NotionStatusBadge(text: "Ready", style: .outline)
            }
        }
    }

    // MARK: - Helpers

    private func specRow(label: String, value: String, badge: String, solid: Bool) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(MBoardTheme.primaryInk)
            Spacer()
            Text(value)
                .font(.system(size: 12.5))
                .foregroundStyle(MBoardTheme.secondaryInk)
            NotionStatusBadge(text: badge, systemImage: solid ? "checkmark" : nil, style: solid ? .solid : .outline)
        }
    }

    private func bulletItem(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(MBoardTheme.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func refreshSystemAndPermissions() {
        systemInfo = SystemCapabilitySnapshot.probe()
        setupRunner.refreshEnvironment()
        permissions.refresh()
        refreshCloudKeyState()
    }

    private func refreshCloudKeyState() {
        if case .success(let key) = keyStore.loadOpenRouterKeyResult() {
            hasStoredCloudKey = key?.isEmpty == false
        } else {
            hasStoredCloudKey = false
        }
    }

    private func refreshModelReadiness() async {
        refreshCloudKeyState()
        var next: [SpeechEngineKind: EngineReadiness] = [:]
        for kind in SpeechEngineKind.allCases {
            var copy = coordinator.settings
            copy.activeCustomSpeechModelID = nil
            copy.speechEngine = kind
            let engine = SpeechEngineFactory.makeEngine(settings: copy, keyStore: keyStore)
            next[kind] = await engine.readiness()
        }
        readinessMap = next
    }

    private func makeOnboardingOverrides() -> DictationSessionOverrides {
        let controller = scratchpad
        let engineChoice = draftEngine
        return DictationSessionOverrides(
            speechEngineOverride: engineChoice,
            disableRemoteEnhancement: true,
            disableOfflineTranslation: true,
            recordToHistory: false,
            onSessionStarted: { [weak controller] sessionID in
                activeTestSessionID = sessionID
                pendingManualInsertText = nil
                controller?.focusEditor()
            },
            customDeliveryHandler: { [weak controller] text in
                guard let controller else { return .retained(reason: .focusChanged) }
                if controller.insertDictatedText(text, requireKeyWindow: true) {
                    insertedTranscriptPreview = text
                    return .pasted(appName: "MBoard Setup")
                } else {
                    pendingManualInsertText = text
                    return .retained(reason: .focusChanged)
                }
            }
        )
    }

    private func syncOnboardingOverridesRegistration() {
        if step == .tryIt {
            let controller = scratchpad
            coordinator.registerSessionOverridesProvider(id: overridesRegistrationID) { [weak controller] in
                guard let win = controller?.textView?.window,
                      win.isVisible,
                      win.isKeyWindow
                else {
                    return nil
                }
                return makeOnboardingOverrides()
            }
        } else {
            coordinator.clearSessionOverridesProvider(id: overridesRegistrationID)
        }
    }

    private func startOnboardingDictationTest() {
        pendingManualInsertText = nil
        scratchpad.focusEditor()
        activeTestSessionID = coordinator.startDictation(overrides: makeOnboardingOverrides())
    }

    private func cancelTestIfActive() {
        if let id = activeTestSessionID {
            coordinator.cancelDictation(expectedSessionID: id)
            activeTestSessionID = nil
        }
    }

    private func commitAndFinish() {
        coordinator.clearSessionOverridesProvider(id: overridesRegistrationID)
        cancelTestIfActive()
        var next = coordinator.settings
        next.activeCustomSpeechModelID = nil
        next.speechEngine = draftEngine
        next.autoPasteEnabled = !copyOnlyFallbackChoice
        next.hasCompletedOnboarding = true
        coordinator.settings = next
        finishOnboarding()
        dismiss()
    }
}
