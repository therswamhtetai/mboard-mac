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
    @State private var translatorReadiness = EngineReadiness(ready: false, summary: "Not installed")
    @State private var translatorDiskBytes: UInt64 = 0
    @State private var customReadinessMap: [String: EngineReadiness] = [:]
    @State private var statusBanner: String?
    @State private var isBusy = false
    @State private var showLogs = false
    @State private var pendingDeleteEngine: SpeechEngineKind?
    @State private var pendingDeleteTranslator = false
    @State private var pendingDeleteCustom: CustomModelEntry?
    @State private var copiedUVCommand = false
    @State private var showCloudConfig = false
    @State private var cloudKeyInput = ""
    @State private var cloudKeyError: String?
    @State private var hasStoredCloudKey = false
    @State private var showingAddModel = false
    @State private var showingQuickTranslate = false

    private let localEngines: [SpeechEngineKind] = [
        .naraSAR,
        .freococoBurmeseOnly,
        .rajLocalMLX,
    ]

    private var customLocalSpeechModels: [CustomModelEntry] {
        coordinator.settings.customModels.filter { $0.role == .speech && $0.format.isLocal }
    }

    private var customTranslationModels: [CustomModelEntry] {
        coordinator.settings.customModels.filter { $0.role == .translation }
    }

    private var customCloudModels: [CustomModelEntry] {
        coordinator.settings.customModels.filter { $0.format == .openRouterCloud }
    }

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
                translationModelsSection
                cloudModelsSection
                runtimeMaintenanceCard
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
        .sheet(isPresented: $showingAddModel) {
            AddModelSheetView(
                coordinator: coordinator,
                setupRunner: setupRunner,
                onModelAdded: {
                    Task { await refreshAllState() }
                }
            )
        }
        .sheet(isPresented: $showingQuickTranslate) {
            QuickTranslateSheetView(coordinator: coordinator)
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
        .confirmationDialog(
            "Delete MyanmarTranslator-210M-Pro weights?",
            isPresented: $pendingDeleteTranslator,
            titleVisibility: .visible
        ) {
            Button("Delete Weights", role: .destructive) {
                deleteBuiltInTranslator()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the downloaded ~424 MB weights from Application Support. Offline translation will turn off until re-downloaded.")
        }
        .confirmationDialog(
            "Remove \(pendingDeleteCustom?.name ?? "model")?",
            isPresented: Binding(
                get: { pendingDeleteCustom != nil },
                set: { if !$0 { pendingDeleteCustom = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let entry = pendingDeleteCustom {
                Button(entry.isManagedByApp ? "Remove & Delete Files" : "Remove from MBoard", role: .destructive) {
                    removeCustomEntry(entry)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteCustom = nil
            }
        } message: {
            if let entry = pendingDeleteCustom {
                Text(entry.isManagedByApp
                     ? "Removes this entry and deletes its downloaded files inside Application Support."
                     : "Removes this entry from MBoard without deleting files from your local folder.")
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top) {
            NotionPageHeader(
                "Models",
                subtitle: "Choose an on-device speech or translation model, add custom HuggingFace/local models, or use OpenRouter Cloud."
            )
            Spacer()
            HStack(spacing: 8) {
                Button("Refresh") {
                    Task { await refreshAllState() }
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                Button {
                    showingAddModel = true
                } label: {
                    Label("Add Model", systemImage: "plus")
                }
                .buttonStyle(NotionPrimaryButtonStyle(compact: true))
            }
        }
    }

    // MARK: - Local Speech Models Section

    private var localModelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotionSectionHeading(
                "Local Speech Models",
                caption: "Runs privately on your Mac. Audio never leaves this device."
            )

            if !setupRunner.uvAvailable {
                uvPrerequisiteCard
            }

            VStack(spacing: 12) {
                ForEach(localEngines) { kind in
                    localModelCard(for: kind)
                }

                ForEach(customLocalSpeechModels) { entry in
                    customSpeechModelCard(entry)
                }
            }
        }
    }

    // MARK: - Translation Models Section

    private var translationModelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotionSectionHeading(
                "Translation Models",
                caption: "Offline bidirectional Burmese ↔ English translation powered by Apple Silicon MLX."
            )

            VStack(spacing: 12) {
                builtInTranslatorCard

                ForEach(customTranslationModels) { entry in
                    customTranslationModelCard(entry)
                }

                if translatorReadiness.ready || customTranslationModels.contains(where: { customReadinessMap[$0.id]?.ready == true }) {
                    offlineTranslationControlsCard
                }
            }
        }
    }

    @ViewBuilder
    private var builtInTranslatorCard: some View {
        let isCustomOverrideActive = coordinator.settings.activeCustomTranslationModelID != nil
        let isSelected = !isCustomOverrideActive
        let isInstalled = translatorReadiness.ready
        let isDownloading = setupRunner.isRunning && setupRunner.activeTarget == .builtInTranslator

        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("MyanmarTranslator-210M-Pro")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(MBoardTheme.primaryInk)
                                .fixedSize(horizontal: true, vertical: false)

                            if isInstalled && isSelected && coordinator.settings.offlineTranslationEnabled {
                                NotionStatusBadge(text: "Active", systemImage: "checkmark", style: .solid)
                            } else if isInstalled {
                                NotionStatusBadge(text: "Installed", style: .subtle)
                            } else {
                                NotionStatusBadge(text: "Not installed", style: .outline)
                            }

                            NotionStatusBadge(text: "MY ↔ EN", style: .outline)
                            NotionStatusBadge(text: "MLX", style: .outline)

                            Text(translatorDiskBytes > 0 ? formattedBytes(translatorDiskBytes) : "~424 MB")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }

                        Text("Offline Burmese ↔ English neural translator by freococo · Runs on Metal GPU without PyTorch.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        if isDownloading {
                            Button("Cancel") {
                                setupRunner.cancel()
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            .frame(width: 112, alignment: .trailing)

                            Color.clear.frame(width: 32, height: 26)
                        } else if isInstalled {
                            if isCustomOverrideActive {
                                Button {
                                    coordinator.settings.activeCustomTranslationModelID = nil
                                    Task { await refreshAllState() }
                                } label: {
                                    Text("Use model")
                                        .frame(width: 92)
                                }
                                .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                                .frame(width: 112, alignment: .trailing)
                            } else {
                                Button {
                                    showingQuickTranslate = true
                                } label: {
                                    Text("Translate…")
                                        .frame(width: 92)
                                }
                                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                                .frame(width: 112, alignment: .trailing)
                            }

                            Menu {
                                Button("Quick Translate…") {
                                    coordinator.settings.activeCustomTranslationModelID = nil
                                    showingQuickTranslate = true
                                }
                                Button("Warm up in memory") {
                                    warmUpTranslator(customEntry: nil)
                                }
                                Button("Verify integrity (SHA-256)") {
                                    setupRunner.downloadTranslator(forceRuntimeReinstall: false)
                                }
                                .disabled(setupRunner.isRunning)

                                Button("Unload from RAM") {
                                    unloadTranslator()
                                }
                                Divider()
                                Button("Delete weights…", role: .destructive) {
                                    pendingDeleteTranslator = true
                                }
                                .disabled(setupRunner.isRunning)
                            } label: {
                                ellipsisButtonLabel
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .frame(width: 32, height: 26)
                        } else {
                            Button {
                                setupRunner.downloadTranslator()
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
                    .frame(width: 152, alignment: .trailing)
                }

                if isDownloading {
                    downloadProgressRow
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isInstalled && isSelected && coordinator.settings.offlineTranslationEnabled ? MBoardTheme.primaryInk.opacity(0.45) : .clear, lineWidth: 1.2)
        )
    }

    private var offlineTranslationControlsCard: some View {
        NotionCard(subtle: true, padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $coordinator.settings.offlineTranslationEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-translate dictated text offline")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Translates speech locally after transcription before pasting into the target app.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())

                HStack(spacing: 12) {
                    Text("Direction")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(MBoardTheme.primaryInk)

                    NotionSegmentedPicker(
                        options: TranslationDirection.allCases,
                        selection: $coordinator.settings.translationDirection,
                        label: \.shortLabel
                    )
                    .frame(width: 240)

                    Spacer()

                    Button("Quick Translate…") {
                        showingQuickTranslate = true
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    // MARK: - Cloud Models Section

    private var cloudModelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotionSectionHeading(
                "Cloud Models",
                caption: "Zero-download transcription powered by your OpenRouter API key."
            )

            VStack(spacing: 12) {
                cloudModelCard

                ForEach(customCloudModels) { entry in
                    customCloudModelCard(entry)
                }
            }
        }
    }

    private var uvPrerequisiteCard: some View {
        NotionCard(subtle: true, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Install uv to download local models", systemImage: "terminal")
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
        let isActive = coordinator.settings.activeCustomSpeechModelID == nil && coordinator.settings.speechEngine == kind
        let readiness = readinessMap[kind]
        let isInstalled = readiness?.ready == true
        let isDownloadingThis = setupRunner.isRunning && setupRunner.activeTarget == .builtInSpeech(kind)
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

                    localTrailingActions(
                        kind: kind,
                        isActive: isActive,
                        isInstalled: isInstalled,
                        isDownloadingThis: isDownloadingThis
                    )
                    .frame(width: 152, alignment: .trailing)
                }

                if isDownloadingThis {
                    downloadProgressRow
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? MBoardTheme.primaryInk.opacity(0.45) : .clear, lineWidth: 1.2)
        )
    }

    @ViewBuilder
    private func customSpeechModelCard(_ entry: CustomModelEntry) -> some View {
        let isActive = coordinator.settings.activeCustomSpeechModelID == entry.id
        let isReady = customReadinessMap[entry.id]?.ready == true
        let diskBytes = entry.localPath.map { MBoardPaths.directorySizeBytes(at: URL(fileURLWithPath: $0)) } ?? (entry.sizeBytes ?? 0)

        NotionCard(subtle: false, padding: 16) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(entry.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)

                        if isActive {
                            NotionStatusBadge(text: "Active", systemImage: "checkmark", style: .solid)
                        } else if isReady {
                            NotionStatusBadge(text: "Custom", style: .subtle)
                        } else {
                            NotionStatusBadge(text: "Missing files", style: .outline)
                        }

                        NotionStatusBadge(text: entry.format.displayName, style: .outline)
                        if diskBytes > 0 {
                            Text(formattedBytes(diskBytes))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }
                    }

                    Text("\(entry.isManagedByApp ? "HuggingFace" : "Local Folder") · \(entry.source.summaryLabel)")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if !isActive {
                        Button {
                            coordinator.settings.activeCustomSpeechModelID = entry.id
                            Task { await refreshAllState() }
                        } label: {
                            Text("Use model")
                                .frame(width: 92)
                        }
                        .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                        .disabled(!isReady)
                        .frame(width: 112, alignment: .trailing)
                    } else {
                        Button {
                            warmUpCustomSpeech(entry)
                        } label: {
                            Text("Warm up")
                                .frame(width: 92)
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                        .disabled(isBusy || !isReady)
                        .frame(width: 112, alignment: .trailing)
                    }

                    Menu {
                        Button("Warm up in memory") { warmUpCustomSpeech(entry) }
                            .disabled(!isReady)
                        if let path = entry.localPath {
                            Button("Reveal in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                        }
                        Button("Unload from RAM") { unloadLocalEngines() }
                        Divider()
                        Button(entry.isManagedByApp ? "Remove & delete…" : "Remove from MBoard…", role: .destructive) {
                            pendingDeleteCustom = entry
                        }
                    } label: {
                        ellipsisButtonLabel
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 32, height: 26)
                }
                .frame(width: 152, alignment: .trailing)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? MBoardTheme.primaryInk.opacity(0.45) : .clear, lineWidth: 1.2)
        )
    }

    @ViewBuilder
    private func customTranslationModelCard(_ entry: CustomModelEntry) -> some View {
        let isActive = coordinator.settings.activeCustomTranslationModelID == entry.id
        let isReady = customReadinessMap[entry.id]?.ready == true
        let diskBytes = entry.localPath.map { MBoardPaths.directorySizeBytes(at: URL(fileURLWithPath: $0)) } ?? (entry.sizeBytes ?? 0)

        NotionCard(subtle: false, padding: 16) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(entry.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)

                        if isActive {
                            NotionStatusBadge(text: "Active", systemImage: "checkmark", style: .solid)
                        } else if isReady {
                            NotionStatusBadge(text: "Custom", style: .subtle)
                        } else {
                            NotionStatusBadge(text: "Missing files", style: .outline)
                        }

                        NotionStatusBadge(text: entry.format.displayName, style: .outline)
                        if diskBytes > 0 {
                            Text(formattedBytes(diskBytes))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                        }
                    }

                    Text("\(entry.isManagedByApp ? "HuggingFace" : "Local Folder") · \(entry.source.summaryLabel)")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if !isActive {
                        Button {
                            coordinator.settings.activeCustomTranslationModelID = entry.id
                            Task { await refreshAllState() }
                        } label: {
                            Text("Use model")
                                .frame(width: 92)
                        }
                        .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                        .disabled(!isReady)
                        .frame(width: 112, alignment: .trailing)
                    } else {
                        Button {
                            showingQuickTranslate = true
                        } label: {
                            Text("Translate…")
                                .frame(width: 92)
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                        .disabled(!isReady)
                        .frame(width: 112, alignment: .trailing)
                    }

                    Menu {
                        Button("Warm up in memory") { warmUpTranslator(customEntry: entry) }
                            .disabled(!isReady)
                        if let path = entry.localPath {
                            Button("Reveal in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                        }
                        Button("Unload from RAM") { unloadTranslator() }
                        Divider()
                        Button(entry.isManagedByApp ? "Remove & delete…" : "Remove from MBoard…", role: .destructive) {
                            pendingDeleteCustom = entry
                        }
                    } label: {
                        ellipsisButtonLabel
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 32, height: 26)
                }
                .frame(width: 152, alignment: .trailing)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? MBoardTheme.primaryInk.opacity(0.45) : .clear, lineWidth: 1.2)
        )
    }

    @ViewBuilder
    private func customCloudModelCard(_ entry: CustomModelEntry) -> some View {
        let slug: String = {
            if case .openRouter(let s) = entry.source { return s }
            return entry.name
        }()
        let isActive: Bool = {
            if entry.role == .speech {
                return coordinator.settings.activeCustomSpeechModelID == entry.id
            }
            return coordinator.settings.openRouterEnhancerModel == slug
        }()

        NotionCard(subtle: false, padding: 16) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(entry.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        NotionStatusBadge(text: entry.role.displayName, style: .subtle)
                        if isActive {
                            NotionStatusBadge(text: "Active", systemImage: "checkmark", style: .solid)
                        }
                    }
                    Text("OpenRouter · \(slug)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    Button {
                        if entry.role == .speech {
                            coordinator.settings.openRouterSTTModel = slug
                            coordinator.settings.speechEngine = .openRouterSTT
                            coordinator.settings.activeCustomSpeechModelID = entry.id
                        } else {
                            coordinator.settings.openRouterEnhancerModel = slug
                        }
                    } label: {
                        Text(isActive ? "Active" : "Use model")
                            .frame(width: 92)
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    .disabled(isActive)
                    .frame(width: 112, alignment: .trailing)

                    Button {
                        pendingDeleteCustom = entry
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MBoardTheme.destructiveInk)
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
                }
                .frame(width: 152, alignment: .trailing)
            }
        }
    }

    private var downloadProgressRow: some View {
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

    private var ellipsisButtonLabel: some View {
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
                        coordinator.settings.activeCustomSpeechModelID = nil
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
                    ellipsisButtonLabel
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
        let isActive = coordinator.settings.activeCustomSpeechModelID == nil && coordinator.settings.speechEngine == .openRouterSTT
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
                                coordinator.settings.activeCustomSpeechModelID = nil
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

                if setupRunner.isRunning && setupRunner.activeTarget == .runtimeRepair {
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
            copy.activeCustomSpeechModelID = nil
            copy.speechEngine = kind
            let engine = SpeechEngineFactory.makeEngine(settings: copy, keyStore: keyStore)
            nextReadiness[kind] = await engine.readiness()
            if let dir = MBoardPaths.modelDirectory(for: kind) {
                nextSizes[kind] = MBoardPaths.directorySizeBytes(at: dir)
            }
        }

        let builtInTranslator = WorkerBackedTranslationEngine(modelDirOverride: MBoardPaths.translatorModelDirectory)
        translatorReadiness = await builtInTranslator.readiness()
        translatorDiskBytes = MBoardPaths.directorySizeBytes(at: MBoardPaths.translatorModelDirectory)

        var nextCustomReadiness: [String: EngineReadiness] = [:]
        for entry in coordinator.settings.customModels {
            if entry.role == .speech {
                var copy = coordinator.settings
                copy.activeCustomSpeechModelID = entry.id
                let engine = SpeechEngineFactory.makeEngine(settings: copy, keyStore: keyStore)
                nextCustomReadiness[entry.id] = await engine.readiness()
            } else if entry.role == .translation, let path = entry.localPath {
                let t = WorkerBackedTranslationEngine(
                    modelDirOverride: URL(fileURLWithPath: path, isDirectory: true),
                    displayName: entry.name
                )
                nextCustomReadiness[entry.id] = await t.readiness()
            }
        }

        readinessMap = nextReadiness
        diskSizeMap = nextSizes
        customReadinessMap = nextCustomReadiness
    }

    private func warmUp(_ kind: SpeechEngineKind) {
        isBusy = true
        statusBanner = "Loading \(kind.displayName) into memory…"
        var copy = coordinator.settings
        copy.activeCustomSpeechModelID = nil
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

    private func warmUpCustomSpeech(_ entry: CustomModelEntry) {
        isBusy = true
        statusBanner = "Loading \(entry.name) into memory…"
        var copy = coordinator.settings
        copy.activeCustomSpeechModelID = entry.id
        Task {
            let engine = SpeechEngineFactory.makeEngine(settings: copy, keyStore: keyStore)
            do {
                try await engine.warmUp()
                statusBanner = "\(entry.name) is warmed up and ready."
            } catch {
                statusBanner = error.localizedDescription
            }
            isBusy = false
            await refreshAllState()
        }
    }

    private func warmUpTranslator(customEntry: CustomModelEntry?) {
        isBusy = true
        let label = customEntry?.name ?? "MyanmarTranslator-210M-Pro"
        statusBanner = "Loading \(label) onto Metal GPU…"
        let dirURL = customEntry?.localPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? MBoardPaths.translatorModelDirectory
        let translator = WorkerBackedTranslationEngine(modelDirOverride: dirURL, displayName: label)
        Task {
            do {
                try await translator.warmUp()
                statusBanner = "\(label) is warmed up and ready."
            } catch {
                statusBanner = error.localizedDescription
            }
            isBusy = false
            await refreshAllState()
        }
    }

    private func unloadTranslator() {
        isBusy = true
        Task {
            let ok = await LocalASRWorkerClient.shared.unload(engine: "myanmar_translator")
            statusBanner = ok ? "Translation model unloaded from memory." : "Could not unload translation model."
            isBusy = false
        }
    }

    private func unloadLocalEngines() {
        isBusy = true
        Task {
            let stopped = await LocalASRWorkerClient.shared.unload(engine: nil)
            statusBanner = stopped
                ? "Local worker unloaded from memory."
                : "Local worker did not exit yet — try again."
            isBusy = false
        }
    }

    private func deleteConfirmationMessage(for kind: SpeechEngineKind) -> String {
        if coordinator.settings.activeCustomSpeechModelID == nil && coordinator.settings.speechEngine == kind {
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
                if coordinator.settings.activeCustomSpeechModelID == nil && coordinator.settings.speechEngine == kind {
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

    private func deleteBuiltInTranslator() {
        pendingDeleteTranslator = false
        isBusy = true
        Task {
            do {
                try await setupRunner.deleteTranslator()
                if coordinator.settings.activeCustomTranslationModelID == nil {
                    coordinator.settings.offlineTranslationEnabled = false
                }
                statusBanner = "Removed MyanmarTranslator-210M-Pro weights."
            } catch {
                statusBanner = "Could not delete translator weights: \(error.localizedDescription)"
            }
            isBusy = false
            await refreshAllState()
        }
    }

    private func removeCustomEntry(_ entry: CustomModelEntry) {
        pendingDeleteCustom = nil
        isBusy = true
        Task {
            do {
                try await setupRunner.removeCustomModel(entry, deleteManagedFiles: entry.isManagedByApp)
                coordinator.settings.customModels.removeAll { $0.id == entry.id }
                if coordinator.settings.activeCustomSpeechModelID == entry.id {
                    coordinator.settings.activeCustomSpeechModelID = nil
                }
                if coordinator.settings.activeCustomTranslationModelID == entry.id {
                    coordinator.settings.activeCustomTranslationModelID = nil
                }
                statusBanner = "Removed \(entry.name)."
            } catch {
                statusBanner = "Could not remove model: \(error.localizedDescription)"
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
