import AppKit
import MBoardCore
import SwiftUI

struct ModelsSectionView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var setupRunner: RuntimeSetupRunner
    let keyStore: any APIKeyStoring
    let navigateToEnhancement: () -> Void

    @State private var readinessMap: [SpeechEngineKind: EngineReadiness] = [:]
    @State private var diskSizeMap: [SpeechEngineKind: UInt64] = [:]
    @State private var statusBanner: String?
    @State private var isBusy = false
    @State private var showLogs = false
    @State private var pendingDeleteEngine: SpeechEngineKind?
    @State private var copiedUVCommand = false
    @State private var showCloudConfig = false
    @State private var cloudKeyInput = ""
    @State private var cloudKeyError: String?
    @State private var hasStoredCloudKey = false

    private let localEngines: [SpeechEngineKind] = [
        .naraSAR,
        .freococoBurmeseOnly,
        .rajLocalMLX,
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerRow

                if let banner = statusBanner ?? setupRunner.lastError {
                    NotionCard(subtle: true, padding: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: setupRunner.lastError != nil ? "exclamationmark.triangle" : "info.circle")
                                .font(.system(size: 13))
                                .foregroundStyle(setupRunner.lastError != nil ? MBoardTheme.destructiveInk : MBoardTheme.primaryInk)
                            Text(banner)
                                .font(.system(size: 12.5))
                                .foregroundStyle(MBoardTheme.primaryInk)
                            Spacer()
                            Button("Dismiss") {
                                statusBanner = nil
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                        }
                    }
                }

                localModelsSection
                cloudModelsSection
            }
            .padding(32)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            await refreshAllState()
        }
        .onChange(of: setupRunner.isRunning) { _, running in
            if !running {
                Task { await refreshAllState() }
            }
        }
        .confirmationDialog(
            "Delete \(pendingDeleteEngine?.displayName ?? "model") weights?",
            isPresented: Binding(
                get: { pendingDeleteEngine != nil },
                set: { if !$0 { pendingDeleteEngine = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let engine = pendingDeleteEngine {
                Button("Delete Weights", role: .destructive) {
                    deleteWeights(for: engine)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteEngine = nil
            }
        } message: {
            if let engine = pendingDeleteEngine {
                Text(deleteConfirmationMessage(for: engine))
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top) {
            NotionPageHeader(
                "Models",
                subtitle: "Choose an on-device model or a cloud model via OpenRouter."
            )
            Spacer()
            Button("Refresh") {
                Task { await refreshAllState() }
            }
            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
        }
    }

    // MARK: - Local Models Section

    private var localModelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotionSectionHeading(
                "Local Models",
                caption: "Runs privately on your Mac. Audio never leaves this device."
            )

            if !setupRunner.uvAvailable {
                uvPrerequisiteCard
            }

            VStack(spacing: 12) {
                ForEach(localEngines) { kind in
                    localModelCard(for: kind)
                }
            }

            runtimeMaintenanceCard
        }
    }

    // MARK: - Cloud Models Section

    private var cloudModelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotionSectionHeading(
                "Cloud Models",
                caption: "Zero-download transcription powered by your OpenRouter API key."
            )

            cloudModelCard
        }
    }

    private var uvPrerequisiteCard: some View {
        NotionCard(subtle: true, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Install uv to download local speech models", systemImage: "terminal")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)
                    Spacer()
                    Button(copiedUVCommand ? "Copied" : "Copy install command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("brew install uv", forType: .string)
                        copiedUVCommand = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.6))
                            copiedUVCommand = false
                        }
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                    Button("Re-check") {
                        setupRunner.refreshEnvironment()
                    }
                    .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                }
                Text("MBoard uses uv to create an isolated hash-verified Python runtime for local models. Run `brew install uv` in Terminal, or switch to OpenRouter Cloud STT below.")
                    .font(.system(size: 12))
                    .foregroundStyle(MBoardTheme.secondaryInk)
            }
        }
    }

    @ViewBuilder
    private func localModelCard(for kind: SpeechEngineKind) -> some View {
        let isActive = coordinator.settings.speechEngine == kind
        let readiness = readinessMap[kind]
        let isInstalled = readiness?.ready == true
        let isDownloadingThis = setupRunner.isRunning && setupRunner.activeEngine == kind
        let diskBytes = diskSizeMap[kind] ?? 0

        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(kind.displayName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(MBoardTheme.primaryInk)

                            if isActive {
                                NotionStatusBadge(text: "Active", systemImage: "checkmark", style: .solid)
                            } else if isInstalled {
                                NotionStatusBadge(text: "Installed", style: .subtle)
                            } else {
                                NotionStatusBadge(text: "Not installed", style: .outline)
                            }

                            if kind == .naraSAR {
                                NotionStatusBadge(text: "Recommended", style: .outline)
                            } else if kind == .freococoBurmeseOnly {
                                NotionStatusBadge(text: "Smallest · 78 MB", style: .outline)
                            }

                            Text(diskBytes > 0 ? formattedBytes(diskBytes) : estimatedDownloadSize(for: kind))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }

                        Text(kind.subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    // Fixed 152 pt trailing column aligns every button across Local & Cloud cards cleanly.
                    localTrailingActions(
                        kind: kind,
                        isActive: isActive,
                        isInstalled: isInstalled,
                        isDownloadingThis: isDownloadingThis
                    )
                    .frame(width: 152, alignment: .trailing)
                }

                if isDownloadingThis {
                    VStack(alignment: .leading, spacing: 6) {
                        NotionProgressBar(value: setupRunner.progress)
                        HStack {
                            Text(setupRunner.statusText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int((setupRunner.progress * 100).rounded()))%")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? MBoardTheme.primaryInk.opacity(0.45) : .clear, lineWidth: 1.2)
        )
    }

    @ViewBuilder
    private func localTrailingActions(
        kind: SpeechEngineKind,
        isActive: Bool,
        isInstalled: Bool,
        isDownloadingThis: Bool
    ) -> some View {
        HStack(spacing: 8) {
            if isDownloadingThis {
                Button("Cancel") {
                    setupRunner.cancel()
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                .frame(width: 112, alignment: .trailing)

                Color.clear.frame(width: 32, height: 26)
            } else if isInstalled {
                if !isActive {
                    Button {
                        coordinator.settings.speechEngine = kind
                    } label: {
                        Text("Use model")
                            .frame(width: 92)
                    }
                    .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                    .frame(width: 112, alignment: .trailing)
                } else {
                    Button {
                        warmUp(kind)
                    } label: {
                        Text("Warm up")
                            .frame(width: 92)
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    .disabled(isBusy)
                    .frame(width: 112, alignment: .trailing)
                }

                Menu {
                    if !isActive {
                        Button("Warm up in memory") { warmUp(kind) }
                    }
                    Button("Verify integrity (SHA-256)") {
                        setupRunner.downloadModel(kind, forceRuntimeReinstall: false)
                    }
                    .disabled(setupRunner.isRunning)

                    Button("Unload from RAM") {
                        unloadLocalEngines()
                    }
                    Divider()
                    Button("Delete weights…", role: .destructive) {
                        pendingDeleteEngine = kind
                    }
                    .disabled(setupRunner.isRunning)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)
                        .frame(width: 32, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MBoardTheme.secondaryButtonFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 32, height: 26)
            } else {
                Button {
                    setupRunner.downloadModel(kind)
                } label: {
                    Text("Download")
                        .frame(width: 92)
                }
                .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                .disabled(setupRunner.isRunning || !setupRunner.uvAvailable)
                .frame(width: 112, alignment: .trailing)

                Color.clear.frame(width: 32, height: 26)
            }
        }
    }

    private var cloudModelCard: some View {
        let isActive = coordinator.settings.speechEngine == .openRouterSTT
        let isExpanded = isActive || showCloudConfig

        return NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(SpeechEngineKind.openRouterSTT.displayName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(MBoardTheme.primaryInk)

                            NotionStatusBadge(text: "Cloud model", style: .subtle)

                            if isActive {
                                NotionStatusBadge(text: "Active", systemImage: "checkmark", style: .solid)
                            } else {
                                NotionStatusBadge(
                                    text: hasStoredCloudKey ? "Configured" : "API key required",
                                    style: .outline
                                )
                            }

                            Text("No download")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }

                        Text("Sends audio to OpenRouter for transcription. Configure your API key and cloud speech model.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        if !hasStoredCloudKey {
                            Button {
                                showCloudConfig = true
                            } label: {
                                Text("Add API key")
                                    .frame(width: 92)
                            }
                            .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                            .frame(width: 112, alignment: .trailing)
                        } else if !isActive {
                            Button {
                                coordinator.settings.speechEngine = .openRouterSTT
                            } label: {
                                Text("Use model")
                                    .frame(width: 92)
                            }
                            .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                            .frame(width: 112, alignment: .trailing)
                        } else {
                            Button {
                                showCloudConfig.toggle()
                            } label: {
                                Text("Configure")
                                    .frame(width: 92)
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            .frame(width: 112, alignment: .trailing)
                        }

                        Button {
                            showCloudConfig.toggle()
                        } label: {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(MBoardTheme.primaryInk)
                                .frame(width: 32, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(MBoardTheme.secondaryButtonFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .frame(width: 32, height: 26)
                        .help("Show cloud configuration")
                    }
                    .frame(width: 152, alignment: .trailing)
                }

                if isExpanded {
                    openRouterSTTConfig
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? MBoardTheme.primaryInk.opacity(0.45) : .clear, lineWidth: 1.2)
        )
    }

    private var openRouterSTTConfig: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

            HStack(spacing: 12) {
                Text("Cloud STT Model")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(MBoardTheme.primaryInk)
                Spacer()
                Picker("", selection: openRouterSTTModelPickerBinding) {
                    ForEach(AppSettings.curatedSTTModels) { preset in
                        Text("\(preset.label) — \(preset.note)").tag(preset.id)
                    }
                    Text("Custom Model ID…").tag("__custom__")
                }
                .labelsHidden()
                .frame(maxWidth: 360)
            }

            HStack(spacing: 12) {
                Text("Model Slug")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(MBoardTheme.primaryInk)
                Spacer()
                NotionInputBox {
                    TextField("elevenlabs/scribe-v2", text: $coordinator.settings.openRouterSTTModel)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                }
                .frame(maxWidth: 360)
            }

            HStack(spacing: 8) {
                Text("OpenRouter API Key")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(MBoardTheme.primaryInk)
                Spacer()
                NotionInputBox {
                    SecureField(
                        hasStoredCloudKey ? "•••••••••••••••••••• (saved in Keychain)" : "sk-or-v1-...",
                        text: $cloudKeyInput
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                }
                .frame(width: 240)

                Button("Save key") {
                    do {
                        try keyStore.saveOpenRouterKey(cloudKeyInput)
                        cloudKeyInput = ""
                        cloudKeyError = nil
                        Task { await refreshAllState() }
                    } catch {
                        cloudKeyError = error.localizedDescription
                    }
                }
                .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                .disabled(cloudKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Enhancement…") {
                    navigateToEnhancement()
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
            }

            if let cloudKeyError {
                Text(cloudKeyError)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MBoardTheme.destructiveInk)
            }
        }
    }

    private var runtimeMaintenanceCard: some View {
        NotionCard(subtle: true, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                NotionSectionHeading(
                    "Local Runtime & Memory",
                    caption: "Models are stored in ~/Library/Application Support/MBoard/models with pinned SHA-256 verification."
                )

                HStack(spacing: 8) {
                    Button("Verify / Repair Runtime") {
                        setupRunner.repairRuntime()
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    .disabled(setupRunner.isRunning || !setupRunner.uvAvailable)

                    Button("Unload Local Worker") {
                        unloadLocalEngines()
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    .disabled(isBusy)

                    Button("Reveal Models Folder") {
                        let url = MBoardPaths.modelsDirectory
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                    Spacer()

                    if !setupRunner.logLines.isEmpty {
                        Button(showLogs ? "Hide log" : "Show log") {
                            showLogs.toggle()
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    }
                }

                if setupRunner.isRunning && setupRunner.activeEngine == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        NotionProgressBar(value: setupRunner.progress)
                        HStack {
                            Text(setupRunner.statusText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                            Spacer()
                            Button("Cancel") {
                                setupRunner.cancel()
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                        }
                    }
                }

                if showLogs && !setupRunner.logLines.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(setupRunner.logLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MBoardTheme.secondaryInk)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 110)
                    .padding(10)
                    .background(MBoardTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(MBoardTheme.hairline, lineWidth: 1))
                }
            }
        }
    }

    private var openRouterSTTModelPickerBinding: Binding<String> {
        Binding(
            get: {
                AppSettings.curatedSTTModels.contains(where: { $0.id == coordinator.settings.openRouterSTTModel })
                    ? coordinator.settings.openRouterSTTModel
                    : "__custom__"
            },
            set: { picked in
                if picked != "__custom__" {
                    coordinator.settings.openRouterSTTModel = picked
                }
            }
        )
    }

    private func refreshAllState() async {
        setupRunner.refreshEnvironment()
        if case .success(let key) = keyStore.loadOpenRouterKeyResult() {
            hasStoredCloudKey = key?.isEmpty == false
        } else {
            hasStoredCloudKey = false
        }
        var nextReadiness: [SpeechEngineKind: EngineReadiness] = [:]
        var nextSizes: [SpeechEngineKind: UInt64] = [:]
        for kind in SpeechEngineKind.allCases {
            var copy = coordinator.settings
            copy.speechEngine = kind
            let engine = SpeechEngineFactory.makeEngine(settings: copy, keyStore: keyStore)
            nextReadiness[kind] = await engine.readiness()
            if let dir = MBoardPaths.modelDirectory(for: kind) {
                nextSizes[kind] = MBoardPaths.directorySizeBytes(at: dir)
            }
        }
        readinessMap = nextReadiness
        diskSizeMap = nextSizes
    }

    private func warmUp(_ kind: SpeechEngineKind) {
        isBusy = true
        statusBanner = "Loading \(kind.displayName) into memory…"
        var copy = coordinator.settings
        copy.speechEngine = kind
        Task {
            let engine = SpeechEngineFactory.makeEngine(settings: copy, keyStore: keyStore)
            do {
                try await engine.warmUp()
                statusBanner = "\(kind.displayName) is warmed up and ready."
            } catch {
                statusBanner = error.localizedDescription
            }
            isBusy = false
            await refreshAllState()
        }
    }

    private func unloadLocalEngines() {
        isBusy = true
        Task {
            let stopped = await LocalASRWorkerClient.shared.unload(engine: nil)
            statusBanner = stopped
                ? "Local speech worker unloaded from memory."
                : "Local speech worker did not exit yet — try again."
            isBusy = false
        }
    }

    private func deleteConfirmationMessage(for kind: SpeechEngineKind) -> String {
        if coordinator.settings.speechEngine == kind {
            return "This is your active speech engine. Removing its weights frees disk space and switches MBoard to another installed model (or OpenRouter Cloud STT)."
        }
        return "Removes the downloaded weights from Application Support. You can re-download anytime."
    }

    private func deleteWeights(for kind: SpeechEngineKind) {
        pendingDeleteEngine = nil
        isBusy = true
        Task {
            do {
                try await setupRunner.deleteModel(kind)
                if coordinator.settings.speechEngine == kind {
                    let fallback = localEngines.first { candidate in
                        candidate != kind && readinessMap[candidate]?.ready == true
                    } ?? .openRouterSTT
                    coordinator.settings.speechEngine = fallback
                }
                statusBanner = "Removed \(kind.displayName) weights."
            } catch {
                statusBanner = "Could not delete weights: \(error.localizedDescription)"
            }
            isBusy = false
            await refreshAllState()
        }
    }

    private func estimatedDownloadSize(for kind: SpeechEngineKind) -> String {
        switch kind {
        case .naraSAR: return "~429 MB"
        case .rajLocalMLX: return "~970 MB"
        case .freococoBurmeseOnly: return "~78 MB"
        case .openRouterSTT: return "Cloud"
        }
    }

    private func formattedBytes(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }
}
