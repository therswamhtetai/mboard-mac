import MBoardCore
import SwiftUI

public struct HUDPresentation: Equatable, Sendable {
    public let shouldShowPanel: Bool
    public let showsLivePreview: Bool
    public let capsuleWidth: CGFloat
    public let capsuleHeight: CGFloat
    public let panelSize: NSSize

    public static func resolve(
        phase: DictationPhase,
        showIdleIndicator: Bool,
        hasPreviewText: Bool
    ) -> HUDPresentation {
        switch phase {
        case .idle:
            return HUDPresentation(
                shouldShowPanel: showIdleIndicator,
                showsLivePreview: false,
                capsuleWidth: 60,
                capsuleHeight: 6,
                panelSize: NSSize(width: 76, height: 28)
            )
        case .recording:
            return HUDPresentation(
                shouldShowPanel: true,
                showsLivePreview: hasPreviewText,
                capsuleWidth: 208,
                capsuleHeight: 44,
                panelSize: hasPreviewText
                    ? NSSize(width: 344, height: 184)
                    : NSSize(width: 232, height: 64)
            )
        case .transcribing, .enhancing, .translating:
            return HUDPresentation(
                shouldShowPanel: true,
                showsLivePreview: false,
                capsuleWidth: 208,
                capsuleHeight: 44,
                panelSize: NSSize(width: 232, height: 64)
            )
        case .result(let outcome):
            guard outcome.shouldShowHUDToast else {
                return HUDPresentation(
                    shouldShowPanel: false,
                    showsLivePreview: false,
                    capsuleWidth: 208,
                    capsuleHeight: 44,
                    panelSize: NSSize(width: 232, height: 64)
                )
            }
            let width: CGFloat = outcome.needsManualCopy ? 284 : 256
            return HUDPresentation(
                shouldShowPanel: true,
                showsLivePreview: false,
                capsuleWidth: width,
                capsuleHeight: 44,
                panelSize: NSSize(width: width + 24, height: 64)
            )
        case .noSpeech:
            return HUDPresentation(
                shouldShowPanel: true,
                showsLivePreview: false,
                capsuleWidth: 224,
                capsuleHeight: 44,
                panelSize: NSSize(width: 248, height: 64)
            )
        case .error(let err):
            let hasRaw = !(err.rawTranscript ?? "").isEmpty
            let width: CGFloat = hasRaw ? 336 : 308
            return HUDPresentation(
                shouldShowPanel: true,
                showsLivePreview: false,
                capsuleWidth: width,
                capsuleHeight: 44,
                panelSize: hasRaw
                    ? NSSize(width: 360, height: 184)
                    : NSSize(width: width + 24, height: 64)
            )
        }
    }
}

struct DictationPillView: View {
    @ObservedObject var coordinator: DictationCoordinator
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var a11y = AccessibilityDisplayObserver()
    @State private var shakeOffset: CGFloat = 0
    @State private var isHoveringIdleBar = false

    private var hasLivePreviewText: Bool {
        guard case .recording = coordinator.phase else { return false }
        return !coordinator.committedPreview.isEmpty || !coordinator.interimPreview.isEmpty
    }

    private var presentation: HUDPresentation {
        HUDPresentation.resolve(
            phase: coordinator.phase,
            showIdleIndicator: coordinator.settings.showIdleIndicator,
            hasPreviewText: hasLivePreviewText
        )
    }

    var body: some View {
        VStack(alignment: .center, spacing: 8) {
            if presentation.showsLivePreview {
                LivePreviewCardView(
                    committedText: coordinator.committedPreview,
                    interimText: coordinator.interimPreview,
                    isEnhancing: false,
                    isBurmeseOnlyEngine: coordinator.settings.activeCustomSpeechModel?.format == .ctcONNX
                        || (coordinator.settings.activeCustomSpeechModel == nil && coordinator.settings.speechEngine == .freococoBurmeseOnly),
                    reduceMotion: a11y.reduceMotion
                )
            } else if case .error(let err) = coordinator.phase, let raw = err.rawTranscript, !raw.isEmpty {
                RecoveryTranscriptCardView(text: raw)
            }

            pillShell
                .offset(x: shakeOffset)
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in
                            onDragChanged(value.translation)
                        }
                        .onEnded { _ in
                            onDragEnded()
                        }
                )
        }
        .padding(.bottom, coordinator.phase == .idle ? 0 : 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .onChange(of: coordinator.phase) { _, newPhase in
            handlePhaseAnimation(newPhase)
        }
    }

    @ViewBuilder
    private var pillShell: some View {
        switch coordinator.phase {
        case .idle:
            if coordinator.settings.showIdleIndicator {
                idleHomeIndicatorBar
            }

        case .recording:
            monochromeCapsule(width: presentation.capsuleWidth) {
                HStack(spacing: 0) {
                    cancelButton
                    Spacer(minLength: 10)
                    HStack(spacing: 9) {
                        WaveformBarsView(
                            levels: coordinator.barLevels,
                            isListening: true,
                            reduceMotion: a11y.reduceMotion
                        )
                        Text(Self.formatElapsed(coordinator.elapsedSeconds))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.86))
                            .frame(width: 40, alignment: .leading)
                    }
                    Spacer(minLength: 10)
                    stopButton
                }
                .padding(.horizontal, 8)
            }

        case .transcribing, .enhancing, .translating:
            let label: String = {
                switch coordinator.phase {
                case .transcribing: return "Transcribing…"
                case .enhancing: return "Enhancing…"
                case .translating: return "Translating…"
                default: return "Processing…"
                }
            }()
            monochromeCapsule(width: presentation.capsuleWidth) {
                HStack(spacing: 0) {
                    cancelButton
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.76)
                            .colorScheme(.dark)
                        Text(label)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Color.clear.frame(width: 36, height: 36)
                }
                .padding(.horizontal, 8)
            }

        case .result(let outcome):
            if outcome.shouldShowHUDToast {
                monochromeCapsule(width: presentation.capsuleWidth) {
                    HStack(spacing: 8) {
                        if outcome.needsManualCopy {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.85))
                            Text(outcome.hudLabel)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button("Copy") {
                                coordinator.copyLastTextAndDismiss()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.white, in: Capsule())

                            dismissPillButton
                        } else {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.85))
                            Text(outcome.hudLabel)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

        case .noSpeech:
            monochromeCapsule(width: presentation.capsuleWidth) {
                HStack(spacing: 8) {
                    Image(systemName: "mic.slash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.68))
                    Text("No speech detected")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(1)
                    Button("Retry") {
                        coordinator.retryAfterNoSpeech()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
            }

        case .error(let err):
            monochromeCapsule(width: presentation.capsuleWidth) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.85))
                    Text(err.message)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if err.rawTranscript != nil {
                        Button("Copy raw") {
                            coordinator.copyLastTextAndDismiss()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white, in: Capsule())
                    }
                    if err.canRetryEnhancement {
                        Button("Retry") {
                            coordinator.retryEnhancement()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                    }
                    dismissPillButton
                }
                .padding(.horizontal, 12)
            }
        }
    }

    /// Minimalist iPhone-style monochrome home indicator bar anchored at bottom-center.
    private var idleHomeIndicatorBar: some View {
        let isDark = colorScheme == .dark
        let barFill: Color = isDark
            ? Color.white.opacity(isHoveringIdleBar ? 0.78 : 0.44)
            : Color.black.opacity(isHoveringIdleBar ? 0.72 : 0.38)
        let rimStroke: Color = isDark
            ? Color.black.opacity(0.35)
            : Color.white.opacity(0.55)

        return Button {
            coordinator.startDictation()
        } label: {
            ZStack {
                Color.clear
                    .frame(width: 76, height: 28)
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(barFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(rimStroke, lineWidth: 0.5)
                    )
                    .frame(
                        width: isHoveringIdleBar ? 64 : 60,
                        height: isHoveringIdleBar ? 7 : 6
                    )
                    .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                    .animation(a11y.reduceMotion ? nil : .easeOut(duration: 0.12), value: isHoveringIdleBar)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHoveringIdleBar = hovering
        }
        .help("Click to dictate (\(coordinator.settings.hotKey.displayString)) · Drag to reposition")
        .accessibilityLabel("Start MBoard dictation")
    }

    private func monochromeCapsule<C: View>(
        width: CGFloat,
        @ViewBuilder content: () -> C
    ) -> some View {
        content()
            .frame(width: width, height: 44)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(MBoardTheme.hudSurface.opacity(a11y.reduceTransparency ? 1.0 : 0.94))
                    .shadow(color: .black.opacity(0.26), radius: 10, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(MBoardTheme.hudBorder, lineWidth: 1)
            )
            .animation(a11y.reduceMotion ? nil : .easeInOut(duration: 0.16), value: width)
    }

    private var cancelButton: some View {
        Button {
            coordinator.cancelDictation()
        } label: {
            ZStack {
                Color.clear.frame(width: 36, height: 36)
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.11), in: Circle())
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Cancel dictation (Esc)")
    }

    private var dismissPillButton: some View {
        Button {
            coordinator.cancelDictation()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.72))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .help("Dismiss")
    }

    private var stopButton: some View {
        Button {
            coordinator.stopDictation()
        } label: {
            ZStack {
                Color.clear.frame(width: 36, height: 36)
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(MBoardTheme.hudSurface)
                    .frame(width: 28, height: 28)
                    .background(Color.white, in: Circle())
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Finish and paste")
    }

    private func handlePhaseAnimation(_ phase: DictationPhase) {
        if case .error = phase, !a11y.reduceMotion {
            Task { @MainActor in
                withAnimation(.easeInOut(duration: 0.055)) { shakeOffset = -5 }
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.easeInOut(duration: 0.055)) { shakeOffset = 5 }
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.easeInOut(duration: 0.055)) { shakeOffset = -3 }
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.spring(duration: 0.12)) { shakeOffset = 0 }
            }
        }
    }

    public static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct RecoveryTranscriptCardView: View {
    let text: String

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            Text(text)
                .font(.system(size: 13))
                .lineSpacing(6)
                .foregroundStyle(MBoardTheme.primaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 82)
        .padding(12)
        .frame(width: 320)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MBoardTheme.card.opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
    }
}
