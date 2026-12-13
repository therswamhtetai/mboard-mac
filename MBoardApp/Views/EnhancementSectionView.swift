import MBoardCore
import SwiftUI

struct EnhancementSectionView: View {
    @ObservedObject var coordinator: DictationCoordinator
    let keyStore: any APIKeyStoring

    @State private var apiKeyInput = ""
    @State private var hasStoredKey = false
    @State private var keychainError: String?
    @State private var testStatus: ConnectionTestResult?
    @State private var isTesting = false
    @State private var instructionsDraft = ""
    @State private var instructionsSavedBanner = false
    @State private var glossaryDraft = ""

    private struct PromptChip: Identifiable {
        let id: String
        let label: String
        let text: String
    }

    private let starterChips: [PromptChip] = [
        PromptChip(
            id: "clean",
            label: "Clean & Natural",
            text: AppSettings.defaultCustomEnhancementInstructions
        ),
        PromptChip(
            id: "bullets",
            label: "Bullet Points",
            text: "Remove fillers and stutters, keep mixed Burmese and English naturally without translating, and organize distinct ideas into concise markdown bullet points."
        ),
        PromptChip(
            id: "email",
            label: "Polite Message",
            text: "Clean fillers and false starts, tighten phrasing slightly into a clear, polite work message, and keep the original Burmese/English language mix."
        ),
        PromptChip(
            id: "translate-en",
            label: "Translate to English",
            text: "Remove spoken fillers and translate the dictated text into clear, natural English while preserving technical terms, names, and numbers exactly."
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                NotionPageHeader(
                    "Enhancement",
                    subtitle: "Polish transcripts with OpenRouter or conservative offline cleanup, and customize enhancement instructions."
                )

                enhancementControlsCard
                apiKeysCard
                customInstructionsCard
                glossaryCard
            }
            .padding(32)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            refreshKeychainState()
            instructionsDraft = coordinator.settings.customEnhancementInstructions
            glossaryDraft = coordinator.settings.customGlossary.joined(separator: ", ")
        }
    }

    private var enhancementControlsCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                NotionSectionHeading("Transcript Enhancement")

                Toggle(isOn: $coordinator.settings.enhancerEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enhance transcripts with OpenRouter")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Sends transcript text to OpenRouter to clean fillers and apply your instructions. Audio stays on your Mac unless OpenRouter Cloud STT is selected.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                Toggle(isOn: $coordinator.settings.localRuleFallbackEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local rule cleanup fallback")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Conservatively removes common Burmese and English fillers offline when OpenRouter is off or unavailable.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text("Enhancement Model")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Spacer()
                        Picker("", selection: enhancerModelPickerBinding) {
                            ForEach(AppSettings.curatedEnhancerModels) { preset in
                                Text("\(preset.label) — \(preset.note)").tag(preset.id)
                            }
                            Text("Custom Model ID…").tag("__custom__")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 380)
                    }

                    HStack(spacing: 12) {
                        Text("Model Slug")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Spacer()
                        NotionInputBox {
                            TextField("google/gemini-2.5-flash-lite", text: $coordinator.settings.openRouterEnhancerModel)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                        }
                        .frame(maxWidth: 380)
                    }
                }
            }
        }
    }

    private var customInstructionsCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    NotionSectionHeading(
                        "Enhancement Instructions",
                        caption: "Choose a built-in cleanup style or write your own prompt for OpenRouter enhancement."
                    )
                    Spacer()
                    if !coordinator.settings.enhancerEnabled {
                        NotionStatusBadge(text: "OpenRouter off", style: .outline)
                    }
                }

                NotionSegmentedPicker(
                    options: EnhancementPreset.allCases,
                    selection: $coordinator.settings.enhancementPreset,
                    label: \.displayName
                )
                .frame(maxWidth: 320)

                Text(coordinator.settings.enhancementPreset.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(MBoardTheme.secondaryInk)

                if coordinator.settings.enhancementPreset == .custom {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Text("Templates:")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MBoardTheme.secondaryInk)
                            ForEach(starterChips) { chip in
                                Button(chip.label) {
                                    instructionsDraft = chip.text
                                    instructionsSavedBanner = false
                                }
                                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            }
                        }

                        TextEditor(text: $instructionsDraft)
                            .font(.system(size: 13))
                            .foregroundStyle(MBoardTheme.primaryInk)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(height: 136)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(MBoardTheme.inputBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
                            )
                            .onChange(of: instructionsDraft) { _, _ in
                                instructionsSavedBanner = false
                            }

                        HStack(spacing: 10) {
                            Button("Save instructions") {
                                coordinator.settings.customEnhancementInstructions = instructionsDraft
                                instructionsSavedBanner = true
                            }
                            .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                            .disabled(instructionsDraft == coordinator.settings.customEnhancementInstructions)

                            Button("Reset default") {
                                instructionsDraft = AppSettings.defaultCustomEnhancementInstructions
                                coordinator.settings.customEnhancementInstructions = instructionsDraft
                                instructionsSavedBanner = true
                            }
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))

                            if instructionsSavedBanner {
                                Label("Saved", systemImage: "checkmark")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(MBoardTheme.secondaryInk)
                            }

                            Spacer()

                            Text("\(instructionsDraft.count) / 2000")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(MBoardTheme.tertiaryInk)
                        }
                    }
                } else if let builtIn = coordinator.settings.enhancementPreset.builtInInstructions {
                    Text(builtIn)
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MBoardTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }

    private var apiKeysCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    NotionSectionHeading(
                        "API Keys",
                        caption: "Stored securely in your macOS Keychain. Used for OpenRouter enhancement and optional Cloud STT."
                    )
                    Spacer()
                    NotionStatusBadge(
                        text: hasStoredKey ? "Saved in Keychain" : "Not configured",
                        systemImage: hasStoredKey ? "checkmark" : nil,
                        style: hasStoredKey ? .solid : .outline
                    )
                }

                HStack(spacing: 8) {
                    NotionInputBox {
                        SecureField(
                            hasStoredKey ? "•••••••••••••••••••••••• (saved in Keychain)" : "sk-or-v1-...",
                            text: $apiKeyInput
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                    }

                    Button("Save") {
                        do {
                            try keyStore.saveOpenRouterKey(apiKeyInput)
                            refreshKeychainState()
                            apiKeyInput = ""
                            testStatus = nil
                        } catch {
                            keychainError = error.localizedDescription
                        }
                    }
                    .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                    .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if hasStoredKey {
                        Button("Clear") {
                            do {
                                try keyStore.deleteOpenRouterKey()
                                refreshKeychainState()
                                testStatus = nil
                            } catch {
                                keychainError = error.localizedDescription
                            }
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true, destructive: true))
                    }
                }

                if let keychainError {
                    Label(keychainError, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.destructiveInk)
                }

                HStack(spacing: 10) {
                    Button(isTesting ? "Testing…" : "Test connection") {
                        runConnectionTest()
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    .disabled(isTesting || (!hasStoredKey && apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

                    if let testStatus {
                        Label(
                            testStatus.message,
                            systemImage: testStatus.ok ? "checkmark.circle" : "xmark.circle"
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(testStatus.ok ? MBoardTheme.primaryInk : MBoardTheme.destructiveInk)
                    }
                }
            }
        }
    }

    private var glossaryCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                NotionSectionHeading(
                    "Custom Glossary",
                    caption: "Comma-separated names, product terms, or technical spellings preserved during enhancement."
                )

                NotionInputBox {
                    TextField("OpenRouter, Nara SAR, MBoard, Yangon", text: $glossaryDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .onChange(of: glossaryDraft) { _, val in
                            coordinator.settings.customGlossary = val
                                .split(separator: ",")
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                        }
                }
            }
        }
    }

    private func refreshKeychainState() {
        switch keyStore.loadOpenRouterKeyResult() {
        case .success(let key):
            hasStoredKey = key?.isEmpty == false
            keychainError = nil
        case .failure(let err):
            hasStoredKey = false
            keychainError = err.localizedDescription
        }
    }

    private var enhancerModelPickerBinding: Binding<String> {
        Binding(
            get: {
                AppSettings.curatedEnhancerModels.contains(where: { $0.id == coordinator.settings.openRouterEnhancerModel })
                    ? coordinator.settings.openRouterEnhancerModel
                    : "__custom__"
            },
            set: { picked in
                if picked != "__custom__" {
                    coordinator.settings.openRouterEnhancerModel = picked
                }
            }
        )
    }

    private func runConnectionTest() {
        isTesting = true
        let pendingKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = coordinator.settings.openRouterEnhancerModel
        Task {
            let client: OpenRouterTextEnhancer
            if !pendingKey.isEmpty {
                client = OpenRouterTextEnhancer(modelID: model, apiKeyProvider: { pendingKey })
            } else {
                let storedResult = keyStore.loadOpenRouterKeyResult()
                client = OpenRouterTextEnhancer(modelID: model, keyResultProvider: { storedResult })
            }
            testStatus = await client.testConnection()
            isTesting = false
        }
    }
}
