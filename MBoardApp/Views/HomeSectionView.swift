import AppKit
import MBoardCore
import SwiftUI

private struct QuickTranslatePayload: Identifiable {
    let id = UUID()
    let initialText: String
}

struct HomeSectionView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var permissions: PermissionsService
    let navigateTo: (AppSection) -> Void

    @State private var searchQuery = ""
    @State private var selectedRecordID: UUID?
    @State private var copiedRecordID: UUID?
    @State private var showingClearConfirmation = false
    @State private var translatorReady = false
    @State private var quickTranslatePayload: QuickTranslatePayload?

    private var filteredRecords: [DictationRecord] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return coordinator.recentRecords }
        return coordinator.recentRecords.filter {
            $0.enhancedText.lowercased().contains(q)
                || $0.rawText.lowercased().contains(q)
                || ($0.targetAppName?.lowercased().contains(q) ?? false)
        }
    }

    private var sections: [HistoryDaySection] {
        HistoryStore.groupByDay(filteredRecords)
    }

    private var selectedRecord: DictationRecord? {
        if let id = selectedRecordID, let found = filteredRecords.first(where: { $0.id == id }) {
            return found
        }
        return filteredRecords.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerRow

                if permissions.missingCorePermissionsCount > 0 {
                    permissionsBanner
                }

                quickDictationCard

                historySection
            }
            .padding(32)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            await refreshTranslatorState()
        }
        .onChange(of: coordinator.settings.activeCustomTranslationModelID) { _, _ in
            Task { await refreshTranslatorState() }
        }
        .sheet(item: $quickTranslatePayload) { payload in
            QuickTranslateSheetView(coordinator: coordinator, initialText: payload.initialText)
        }
        .confirmationDialog(
            "Clear all dictation history?",
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive) {
                Task { await coordinator.clearHistory() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved transcripts from this Mac.")
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 16) {
            NotionPageHeader(
                "Home",
                subtitle: "Mixed Burmese and English voice dictation on your Mac."
            )
            Spacer()
            HStack(spacing: 8) {
                if translatorReady {
                    Button {
                        quickTranslatePayload = QuickTranslatePayload(initialText: "")
                    } label: {
                        Label("Translate", systemImage: "globe")
                    }
                    .buttonStyle(NotionSecondaryButtonStyle())
                }
                dictationControlButtons
            }
        }
    }

    @ViewBuilder
    private var dictationControlButtons: some View {
        switch coordinator.phase {
        case .recording:
            HStack(spacing: 8) {
                Button("Cancel (Esc)") {
                    coordinator.cancelDictation()
                }
                .buttonStyle(NotionSecondaryButtonStyle())

                Button {
                    coordinator.stopDictation()
                } label: {
                    Label("Stop & Paste", systemImage: "stop.fill")
                }
                .buttonStyle(NotionPrimaryButtonStyle())
            }
        case .transcribing, .enhancing, .translating:
            HStack(spacing: 8) {
                NotionStatusBadge(
                    text: coordinator.phase == .transcribing ? "Transcribing…" : (coordinator.phase == .enhancing ? "Enhancing…" : "Translating…"),
                    style: .subtle
                )
                Button("Cancel") {
                    coordinator.cancelDictation()
                }
                .buttonStyle(NotionSecondaryButtonStyle())
            }
        default:
            Button {
                coordinator.startDictation()
            } label: {
                Label("Start Dictation", systemImage: "mic.fill")
            }
            .buttonStyle(NotionPrimaryButtonStyle())
        }
    }

    private var permissionsBanner: some View {
        NotionCard(subtle: true, padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(MBoardTheme.primaryInk)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Complete macOS permissions")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)
                    Text(missingPermissionsMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }

                Spacer()

                Button("Review Permissions") {
                    navigateTo(.permissionsPaste)
                }
                .buttonStyle(NotionPrimaryButtonStyle(compact: true))
            }
        }
    }

    private var missingPermissionsMessage: String {
        var missing: [String] = []
        if !permissions.microphoneGranted { missing.append("Microphone") }
        if !permissions.accessibilityGranted { missing.append("Accessibility") }
        return "\(missing.joined(separator: " and ")) access required for full dictation and auto-paste."
    }

    private var quickDictationCard: some View {
        NotionCard(subtle: true, padding: 14) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Speech Engine")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    Text(coordinator.settings.activeSpeechDisplayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)
                        .lineLimit(1)
                }

                Divider().frame(height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Enhancement")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    Text(coordinator.settings.enhancerEnabled
                         ? "OpenRouter · \(coordinator.settings.enhancementPreset.displayName)"
                         : (coordinator.settings.localRuleFallbackEnabled ? "Local cleanup" : "Off"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)
                        .lineLimit(1)
                }

                Divider().frame(height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Translate")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    Text(coordinator.settings.offlineTranslationEnabled
                         ? coordinator.settings.translationDirection.shortLabel
                         : "Off")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)
                        .lineLimit(1)
                }

                Divider().frame(height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Shortcut")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    HStack(spacing: 4) {
                        ForEach(coordinator.settings.hotKey.displayTokens, id: \.self) { token in
                            KeyCapView(label: token)
                        }
                        Text("· Esc")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }

                Spacer()

                Button("Models") {
                    navigateTo(.models)
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                NotionSectionHeading(
                    "Recent Dictations",
                    caption: coordinator.recentRecords.isEmpty
                        ? nil
                        : "\(coordinator.recentRecords.count) saved locally on this Mac"
                )
                Spacer()

                NotionInputBox {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                        TextField("Search transcripts…", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(MBoardTheme.tertiaryInk)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(width: 220)

                if !coordinator.recentRecords.isEmpty {
                    Button("Clear all") {
                        showingClearConfirmation = true
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true, destructive: true))
                }
            }

            if sections.isEmpty {
                NotionCard(subtle: true, padding: 28) {
                    VStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(MBoardTheme.tertiaryInk)
                        Text(searchQuery.isEmpty ? "No dictations yet" : "No matching transcripts")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text(searchQuery.isEmpty
                             ? "Press \(coordinator.settings.hotKey.displayString) or click the bottom indicator bar to dictate."
                             : "Try a different keyword or app name.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                                .textCase(.uppercase)

                            VStack(spacing: 8) {
                                ForEach(section.records) { record in
                                    HistoryRecordCard(
                                        record: record,
                                        isExpanded: selectedRecord?.id == record.id,
                                        justCopied: copiedRecordID == record.id,
                                        onToggleExpand: {
                                            selectedRecordID = (selectedRecordID == record.id) ? nil : record.id
                                        },
                                        onCopy: { text in
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(text, forType: .string)
                                            copiedRecordID = record.id
                                            Task {
                                                try? await Task.sleep(for: .seconds(1.4))
                                                if copiedRecordID == record.id {
                                                    copiedRecordID = nil
                                                }
                                            }
                                        },
                                        onDelete: {
                                            Task { await coordinator.deleteHistoryRecord(id: record.id) }
                                        },
                                        onTranslate: translatorReady ? { text in
                                            quickTranslatePayload = QuickTranslatePayload(initialText: text)
                                        } : nil
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func refreshTranslatorState() async {
        let translator = TranslationEngineFactory.makeTranslator(settings: coordinator.settings)
        translatorReady = await translator.readiness().ready
    }
}

private struct HistoryRecordCard: View {
    let record: DictationRecord
    let isExpanded: Bool
    let justCopied: Bool
    let onToggleExpand: () -> Void
    let onCopy: (String) -> Void
    let onDelete: () -> Void
    let onTranslate: ((String) -> Void)?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        NotionCard(subtle: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.enhancedText)
                            .font(.system(size: 13.5))
                            .lineSpacing(6)
                            .foregroundStyle(MBoardTheme.primaryInk)
                            .lineLimit(isExpanded ? nil : 2)
                            .textSelection(.enabled)

                        HStack(spacing: 8) {
                            Text(Self.timeFormatter.string(from: record.createdAt))
                            if let app = record.targetAppName {
                                Text("· \(app)")
                            }
                            Text("· \(record.speechEngine.displayName)")
                            Text(String(format: "· %.1fs", record.durationSeconds))
                            NotionStatusBadge(text: record.pasteOutcome.hudLabel, style: .outline)
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onToggleExpand)

                    HStack(spacing: 6) {
                        if let onTranslate {
                            Button {
                                onTranslate(record.enhancedText)
                            } label: {
                                Image(systemName: "globe")
                                    .font(.system(size: 11.5))
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            .help("Translate offline")
                        }

                        Button {
                            onCopy(record.enhancedText)
                        } label: {
                            Label(justCopied ? "Copied" : "Copy", systemImage: justCopied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                        Button {
                            onDelete()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                        .help("Delete transcript")
                    }
                }

                if isExpanded && record.rawText != record.enhancedText {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Original raw transcript")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                            Spacer()
                            Button("Copy raw") {
                                onCopy(record.rawText)
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                        }
                        Text(record.rawText)
                            .font(.system(size: 12.5))
                            .lineSpacing(5)
                            .foregroundStyle(MBoardTheme.secondaryInk)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(MBoardTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .padding(.top, 2)
                }
            }
        }
    }
}
