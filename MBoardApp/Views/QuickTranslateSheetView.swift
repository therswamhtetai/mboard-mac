import AppKit
import MBoardCore
import SwiftUI

struct QuickTranslateSheetView: View {
    @ObservedObject var coordinator: DictationCoordinator
    let initialText: String
    let autoTranslateOnAppear: Bool

    @Environment(\.dismiss) private var dismiss

    @State private var sourceText: String = ""
    @State private var outputText: String = ""
    @State private var direction: TranslationDirection = .burmeseToEnglish
    @State private var isTranslating = false
    @State private var errorMessage: String?
    @State private var statusLine: String?
    @State private var copiedOutput = false

    init(coordinator: DictationCoordinator, initialText: String = "", autoTranslateOnAppear: Bool = true) {
        self.coordinator = coordinator
        self.initialText = initialText
        self.autoTranslateOnAppear = autoTranslateOnAppear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Quick Translate")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        NotionStatusBadge(text: "Offline · MLX", style: .subtle)
                    }
                    Text(coordinator.settings.activeTranslationDisplayName)
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
            }

            HStack(spacing: 8) {
                NotionSegmentedPicker(
                    options: TranslationDirection.allCases,
                    selection: $direction,
                    label: \.displayName
                )

                Button {
                    direction = (direction == .burmeseToEnglish) ? .englishToBurmese : .burmeseToEnglish
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                .help("Swap translation direction")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Source Text")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MBoardTheme.secondaryInk)

                TextEditor(text: $sourceText)
                    .font(.system(size: 13.5))
                    .lineSpacing(6)
                    .foregroundStyle(MBoardTheme.primaryInk)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 112)
                    .background(MBoardTheme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MBoardTheme.hairline, lineWidth: 1))
            }

            HStack(spacing: 10) {
                if isTranslating {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                        Text("Translating…")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 30)
                    .background(MBoardTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(MBoardTheme.hairline, lineWidth: 1))
                } else {
                    Button("Translate Offline") {
                        runTranslate()
                    }
                    .buttonStyle(NotionPrimaryButtonStyle())
                    .disabled(sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !sourceText.isEmpty || !outputText.isEmpty {
                    Button("Clear") {
                        sourceText = ""
                        outputText = ""
                        errorMessage = nil
                        statusLine = nil
                    }
                    .buttonStyle(NotionSecondaryButtonStyle())
                }

                Spacer()

                if let statusLine {
                    Text(statusLine)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(MBoardTheme.destructiveInk)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Translation")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    Spacer()
                    if !outputText.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(outputText, forType: .string)
                            copiedOutput = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedOutput = false
                            }
                        } label: {
                            Label(copiedOutput ? "Copied" : "Copy", systemImage: copiedOutput ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    }
                }

                ScrollView {
                    Text(outputText.isEmpty ? "Translation output appears here." : outputText)
                        .font(.system(size: 13.5))
                        .lineSpacing(6)
                        .foregroundStyle(outputText.isEmpty ? MBoardTheme.tertiaryInk : MBoardTheme.primaryInk)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 112)
                .background(MBoardTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MBoardTheme.hairline, lineWidth: 1))
            }
        }
        .padding(24)
        .frame(width: 560, height: 470)
        .background(MBoardTheme.canvas)
        .task {
            sourceText = initialText
            direction = coordinator.settings.translationDirection
            if autoTranslateOnAppear && !initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                runTranslate()
            }
        }
    }

    private func runTranslate() {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isTranslating else { return }
        isTranslating = true
        errorMessage = nil
        statusLine = nil

        Task {
            do {
                let result = try await coordinator.translateText(trimmed, direction: direction)
                outputText = result.text
                statusLine = "\(result.directionUsed) · \(Int(result.latencyMilliseconds.rounded())) ms"
            } catch {
                errorMessage = error.localizedDescription
            }
            isTranslating = false
        }
    }
}
