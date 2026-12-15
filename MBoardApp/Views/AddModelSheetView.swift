import AppKit
import MBoardCore
import SwiftUI

struct AddModelSheetView: View {
    enum SourceTab: String, CaseIterable, Identifiable {
        case huggingFace = "HuggingFace"
        case localFolder = "Local Folder"
        case openRouter = "OpenRouter"

        var id: String { rawValue }
    }

    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var setupRunner: RuntimeSetupRunner
    let onModelAdded: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: SourceTab = .huggingFace

    // HuggingFace tab state
    @State private var hfInput: String = ""
    @State private var isInspectingHF = false
    @State private var hfError: String?
    @State private var hfInspection: HFInspectionResult?
    @State private var hfDisplayName: String = ""
    @State private var activeCustomDownloadID: String?
    @State private var awaitingBuiltInCompletion: BuiltInModelMatch?

    // Local Folder tab state
    @State private var localInspection: LocalFolderInspectionResult?
    @State private var localDisplayName: String = ""

    // OpenRouter tab state
    @State private var openRouterRole: CustomModelRole = .speech
    @State private var openRouterSlug: String = ""
    @State private var openRouterName: String = ""
    @State private var openRouterError: String?

    private let quickPresets: [(label: String, repo: String)] = [
        ("MyanmarTranslator-210M-Pro", "freococo/MyanmarTranslator-210M-Pro"),
        ("Raj-0.6B (MLX)", "aungzaythant/Raj-0.6B"),
        ("Qwen3-ASR-0.6B-8bit", "mlx-community/Qwen3-ASR-0.6B-8bit"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            headerRow

            NotionSegmentedPicker(
                options: SourceTab.allCases,
                selection: $selectedTab,
                label: \.rawValue
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case .huggingFace:
                        huggingFaceTab
                    case .localFolder:
                        localFolderTab
                    case .openRouter:
                        openRouterTab
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(24)
        .frame(width: 580, height: 540)
        .background(MBoardTheme.canvas)
        .onChange(of: setupRunner.isRunning) { _, running in
            guard !running, let match = awaitingBuiltInCompletion else { return }
            awaitingBuiltInCompletion = nil
            if setupRunner.lastExitCode == 0 && setupRunner.lastError == nil {
                applyBuiltInSelection(match)
                onModelAdded()
                dismiss()
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Model")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(MBoardTheme.primaryInk)
                Text("Download from HuggingFace, load a local model folder, or add an OpenRouter model slug.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(MBoardTheme.secondaryInk)
            }
            Spacer()
            Button("Close") {
                dismiss()
            }
            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
        }
    }

    // MARK: - HuggingFace Tab

    private var huggingFaceTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("HuggingFace Repository URL or owner/repo")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(MBoardTheme.primaryInk)

                HStack(spacing: 8) {
                    NotionInputBox {
                        TextField("freococo/MyanmarTranslator-210M-Pro or URL", text: $hfInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .onSubmit {
                                inspectHF()
                            }
                    }

                    Button(isInspectingHF ? "Inspecting…" : "Inspect") {
                        inspectHF()
                    }
                    .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                    .disabled(isInspectingHF || hfInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 6) {
                    Text("Presets:")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    ForEach(quickPresets, id: \.repo) { preset in
                        Button(preset.label) {
                            hfInput = preset.repo
                            inspectHF()
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    }
                }
            }

            if let hfError {
                NotionCard(subtle: true, padding: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .foregroundStyle(MBoardTheme.destructiveInk)
                        Text(hfError)
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.primaryInk)
                    }
                }
            }

            if let info = hfInspection {
                hfPreviewCard(info)
            } else if !isInspectingHF && hfError == nil {
                NotionCard(subtle: true, padding: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Supported HuggingFace Formats")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("• MyanmarTranslator (MLX) — model.safetensors + tokenizer.model + config.json")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                        Text("• Qwen3-ASR (MLX) — MLX safetensors + tokenizer/vocab JSON (root or mlx/ subfolder)")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                        Text("• Nara SAR / Burmese CTC (ONNX) — .onnx acoustic weights + vocab/LM metadata")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
            }

            if !setupRunner.uvAvailable {
                NotionCard(subtle: true, padding: 12) {
                    Text("uv is required to download local models (`brew install uv`). You can still link a Local Folder or add an OpenRouter model.")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }
            }

            if let err = setupRunner.lastError, isCurrentSheetDownloadActive || awaitingBuiltInCompletion != nil || activeCustomDownloadID != nil {
                NotionCard(subtle: true, padding: 12) {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.destructiveInk)
                }
            }
        }
    }

    @ViewBuilder
    private func hfPreviewCard(_ info: HFInspectionResult) -> some View {
        let isThisDownloadRunning = isRunningDownload(for: info)
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(info.repoID)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)

                        HStack(spacing: 6) {
                            if let author = info.author, !author.isEmpty {
                                NotionStatusBadge(text: author, style: .outline)
                            }
                            if let license = info.license, !license.isEmpty {
                                NotionStatusBadge(text: license, style: .outline)
                            }
                            if info.estimatedBytes > 0 {
                                NotionStatusBadge(text: formattedBytes(info.estimatedBytes), style: .subtle)
                            }
                        }
                    }
                    Spacer()
                    switch info.compatibility {
                    case .compatible(let format, let role, _):
                        HStack(spacing: 6) {
                            NotionStatusBadge(text: role.displayName, style: .solid)
                            NotionStatusBadge(text: format.displayName, style: .subtle)
                        }
                    case .unsupported:
                        NotionStatusBadge(text: "Unsupported", style: .outline)
                    }
                }

                switch info.compatibility {
                case .compatible(let format, let role, let subdir):
                    if let builtIn = info.builtInMatch {
                        builtInMatchFooter(builtIn, isDownloading: isThisDownloadRunning)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Display Name")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(MBoardTheme.primaryInk)
                            NotionInputBox {
                                TextField("Model name", text: $hfDisplayName)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5))
                            }
                        }

                        if isThisDownloadRunning {
                            downloadProgressRow
                        } else {
                            HStack {
                                Spacer()
                                Button("Download & Add") {
                                    startCustomHFDownload(info: info, format: format, role: role, subdir: subdir)
                                }
                                .buttonStyle(NotionPrimaryButtonStyle())
                                .disabled(setupRunner.isRunning || !setupRunner.uvAvailable)
                            }
                        }
                    }

                case .unsupported(let reason):
                    Text(reason)
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.destructiveInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func builtInMatchFooter(_ match: BuiltInModelMatch, isDownloading: Bool) -> some View {
        let alreadyInstalled = isBuiltInInstalled(match)
        VStack(alignment: .leading, spacing: 10) {
            Text(alreadyInstalled
                 ? "This verified MBoard built-in model is already installed on your Mac."
                 : "MBoard includes a pinned, SHA-256 verified built-in installer for this repository.")
                .font(.system(size: 12))
                .foregroundStyle(MBoardTheme.secondaryInk)

            if isDownloading {
                downloadProgressRow
            } else {
                HStack {
                    Spacer()
                    if alreadyInstalled {
                        Button("Use Built-In") {
                            applyBuiltInSelection(match)
                            onModelAdded()
                            dismiss()
                        }
                        .buttonStyle(NotionPrimaryButtonStyle())
                    } else {
                        Button("Download Verified Built-In") {
                            awaitingBuiltInCompletion = match
                            switch match {
                            case .builtInTranslator:
                                setupRunner.downloadTranslator()
                            case .builtInSpeech(let kind):
                                setupRunner.downloadModel(kind)
                            }
                        }
                        .buttonStyle(NotionPrimaryButtonStyle())
                        .disabled(setupRunner.isRunning || !setupRunner.uvAvailable)
                    }
                }
            }
        }
    }

    // MARK: - Local Folder Tab

    private var localFolderTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            NotionCard(subtle: true, padding: 16) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Load Local Model Folder")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Link an existing folder containing MLX (.safetensors + tokenizer) or ONNX weights without copying files.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                    Spacer()
                    Button("Choose Folder…") {
                        chooseLocalFolder()
                    }
                    .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                }
            }

            if let local = localInspection {
                NotionCard(subtle: false, padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(local.folderURL.lastPathComponent)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(MBoardTheme.primaryInk)
                                Text(local.folderURL.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MBoardTheme.secondaryInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            NotionStatusBadge(text: formattedBytes(local.sizeBytes), style: .subtle)
                        }

                        switch local.compatibility {
                        case .compatible(let format, let role, let subdir):
                            HStack(spacing: 6) {
                                NotionStatusBadge(text: role.displayName, style: .solid)
                                NotionStatusBadge(text: format.displayName, style: .subtle)
                                if let subdir {
                                    NotionStatusBadge(text: "\(subdir)/", style: .outline)
                                }
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("Display Name")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(MBoardTheme.primaryInk)
                                NotionInputBox {
                                    TextField("Model name", text: $localDisplayName)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 12.5))
                                }
                            }

                            HStack {
                                Spacer()
                                Button("Add & Load Model") {
                                    addLocalFolderModel(local: local, format: format, role: role, subdir: subdir)
                                }
                                .buttonStyle(NotionPrimaryButtonStyle())
                            }

                        case .unsupported(let reason):
                            Text(reason)
                                .font(.system(size: 12))
                                .foregroundStyle(MBoardTheme.destructiveInk)
                        }
                    }
                }
            }
        }
    }

    // MARK: - OpenRouter Tab

    private var openRouterTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            NotionCard(subtle: false, padding: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Add OpenRouter Cloud Model")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Role")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        NotionSegmentedPicker(
                            options: [CustomModelRole.speech, CustomModelRole.enhancement],
                            selection: $openRouterRole,
                            label: \.displayName
                        )
                        .frame(width: 280)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("OpenRouter Model Slug")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        NotionInputBox {
                            TextField(
                                openRouterRole == .speech ? "elevenlabs/scribe-v2" : "google/gemini-3.5-flash-lite",
                                text: $openRouterSlug
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Display Name (Optional)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        NotionInputBox {
                            TextField("Custom display name", text: $openRouterName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                        }
                    }

                    if let openRouterError {
                        Text(openRouterError)
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.destructiveInk)
                    }

                    HStack {
                        Spacer()
                        Button("Add & Use") {
                            addOpenRouterModel()
                        }
                        .buttonStyle(NotionPrimaryButtonStyle())
                        .disabled(openRouterSlug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    // MARK: - Progress Row & Actions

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
                Button("Cancel") {
                    setupRunner.cancel()
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
            }
        }
    }

    private var isCurrentSheetDownloadActive: Bool {
        guard setupRunner.isRunning, let target = setupRunner.activeTarget else { return false }
        switch target {
        case .customHuggingFace(let id, _):
            return id == activeCustomDownloadID
        case .builtInTranslator:
            return awaitingBuiltInCompletion == .builtInTranslator
        case .builtInSpeech(let kind):
            return awaitingBuiltInCompletion == .builtInSpeech(kind)
        case .runtimeRepair:
            return false
        }
    }

    private func isRunningDownload(for info: HFInspectionResult) -> Bool {
        guard setupRunner.isRunning, let target = setupRunner.activeTarget else { return false }
        if let builtIn = info.builtInMatch {
            switch (builtIn, target) {
            case (.builtInTranslator, .builtInTranslator): return true
            case (.builtInSpeech(let a), .builtInSpeech(let b)): return a == b
            default: return false
            }
        }
        if case .customHuggingFace(let id, _) = target {
            return id == activeCustomDownloadID
        }
        return false
    }

    private func inspectHF() {
        let query = hfInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isInspectingHF = true
        hfError = nil
        hfInspection = nil
        Task {
            do {
                let res = try await CustomModelInspector.inspectHuggingFaceRepo(query)
                hfInspection = res
                hfDisplayName = res.suggestedName
            } catch {
                hfError = error.localizedDescription
            }
            isInspectingHF = false
        }
    }

    private func startCustomHFDownload(
        info: HFInspectionResult,
        format: CustomModelFormat,
        role: CustomModelRole,
        subdir: String?
    ) {
        let trimmedName = hfDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? info.suggestedName : trimmedName
        let modelID = "hf-" + UUID().uuidString.prefix(8).lowercased()
        activeCustomDownloadID = modelID

        setupRunner.downloadCustomHuggingFaceModel(
            id: modelID,
            name: displayName,
            repoID: info.repoID,
            revision: info.revision,
            format: format,
            subdir: subdir
        ) { result in
            activeCustomDownloadID = nil
            switch result {
            case .success(let destURL):
                let actualBytes = MBoardPaths.directorySizeBytes(at: destURL)
                let entry = CustomModelEntry(
                    id: modelID,
                    name: displayName,
                    role: role,
                    format: format,
                    source: .huggingFace(repoID: info.repoID, revision: info.revision, subdir: subdir),
                    localPath: destURL.path,
                    sizeBytes: actualBytes > 0 ? actualBytes : info.estimatedBytes,
                    isManagedByApp: true
                )
                saveAndActivateCustomEntry(entry)
                onModelAdded()
                dismiss()
            case .failure(let error):
                hfError = error.localizedDescription
            }
        }
    }

    private func chooseLocalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Model Folder"
        if panel.runModal() == .OK, let url = panel.url {
            let result = CustomModelInspector.inspectLocalDirectory(url)
            localInspection = result
            localDisplayName = result.suggestedName
        }
    }

    private func addLocalFolderModel(
        local: LocalFolderInspectionResult,
        format: CustomModelFormat,
        role: CustomModelRole,
        subdir: String?
    ) {
        let effectiveURL = subdir.map { local.folderURL.appendingPathComponent($0, isDirectory: true) } ?? local.folderURL
        let trimmed = localDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmed.isEmpty ? local.suggestedName : trimmed
        let entry = CustomModelEntry(
            id: "local-" + UUID().uuidString.prefix(8).lowercased(),
            name: displayName,
            role: role,
            format: format,
            source: .localFolder(path: local.folderURL.path),
            localPath: effectiveURL.path,
            sizeBytes: local.sizeBytes,
            isManagedByApp: false
        )
        saveAndActivateCustomEntry(entry)
        onModelAdded()
        dismiss()
    }

    private func addOpenRouterModel() {
        let slug = openRouterSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard slug.contains("/") else {
            openRouterError = "Enter a valid OpenRouter model slug (e.g. google/gemini-3.5-flash-lite)."
            return
        }
        openRouterError = nil
        let trimmedName = openRouterName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? slug : trimmedName
        let entry = CustomModelEntry(
            id: "or-" + UUID().uuidString.prefix(8).lowercased(),
            name: displayName,
            role: openRouterRole,
            format: .openRouterCloud,
            source: .openRouter(slug: slug),
            localPath: nil,
            sizeBytes: nil,
            isManagedByApp: false
        )
        coordinator.settings.customModels.append(entry)
        if openRouterRole == .speech {
            coordinator.settings.openRouterSTTModel = slug
            coordinator.settings.speechEngine = .openRouterSTT
            coordinator.settings.activeCustomSpeechModelID = entry.id
        } else {
            coordinator.settings.openRouterEnhancerModel = slug
        }
        onModelAdded()
        dismiss()
    }

    private func saveAndActivateCustomEntry(_ entry: CustomModelEntry) {
        coordinator.settings.customModels.append(entry)
        if entry.role == .speech {
            coordinator.settings.activeCustomSpeechModelID = entry.id
        } else if entry.role == .translation {
            coordinator.settings.activeCustomTranslationModelID = entry.id
            coordinator.settings.offlineTranslationEnabled = true
        }
    }

    private func isBuiltInInstalled(_ match: BuiltInModelMatch) -> Bool {
        let fm = FileManager.default
        switch match {
        case .builtInTranslator:
            let dir = MBoardPaths.translatorModelDirectory
            return fm.fileExists(atPath: dir.appendingPathComponent("model.safetensors").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("tokenizer.model").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("config.json").path)
        case .builtInSpeech(let kind):
            guard let dir = MBoardPaths.modelDirectory(for: kind) else { return false }
            switch kind {
            case .naraSAR:
                return fm.fileExists(atPath: dir.appendingPathComponent("onnx/acoustic.onnx").path)
            case .rajLocalMLX:
                return fm.fileExists(atPath: dir.appendingPathComponent("model.safetensors").path)
            case .freococoBurmeseOnly:
                return fm.fileExists(atPath: dir.appendingPathComponent("freococo.onnx").path)
            case .openRouterSTT:
                return true
            }
        }
    }

    private func applyBuiltInSelection(_ match: BuiltInModelMatch) {
        switch match {
        case .builtInTranslator:
            coordinator.settings.activeCustomTranslationModelID = nil
            coordinator.settings.offlineTranslationEnabled = true
        case .builtInSpeech(let kind):
            coordinator.settings.activeCustomSpeechModelID = nil
            coordinator.settings.speechEngine = kind
        }
    }

    private func formattedBytes(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", max(1, mb))
    }
}
