import AppKit
import MBoardCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var hotKeyManager: HotKeyManager
    @ObservedObject var permissions: PermissionsService
    let openSection: (AppSection) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var translatorInstalled = false

    private var inkPrimary: Color {
        colorScheme == .dark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.08, blue: 0.08)
    }

    private var inkSecondary: Color {
        colorScheme == .dark ? Color.white.opacity(0.62) : Color(red: 0.08, green: 0.08, blue: 0.08).opacity(0.58)
    }

    private var glassChipFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.055)
    }

    private var glassChipBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.09)
    }

    private var glassDivider: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if permissions.missingCorePermissionsCount > 0 {
                Button {
                    openSection(.permissionsPaste)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 12, weight: .medium))
                        Text("Finish macOS permissions setup")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(inkSecondary)
                    }
                    .foregroundStyle(inkPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(glassChipFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(glassChipBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            primaryActionSection

            Rectangle().fill(glassDivider).frame(height: 1)

            quickSettingsSection

            Rectangle().fill(glassDivider).frame(height: 1)

            footerButtons
        }
        .symbolRenderingMode(.monochrome)
        .padding(14)
        .frame(width: 304)
        .task {
            let t = TranslationEngineFactory.makeTranslator(settings: coordinator.settings)
            translatorInstalled = await t.readiness().ready
        }
        // Intentionally omit opaque fill so MenuBarExtra(.window) shows macOS native translucent Liquid Glass squircle chrome.
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            MBoardLogoBadge(size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("MBoard")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(inkPrimary)
                Text(coordinator.lastDiagnosticNotice ?? statusSummary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(inkSecondary)
                    .lineLimit(1)
            }
            Spacer()
            HStack(spacing: 3) {
                ForEach(coordinator.settings.hotKey.displayTokens, id: \.self) { token in
                    KeyCapView(label: token, translucent: true)
                }
            }
        }
    }

    private var primaryActionSection: some View {
        let primaryFill = colorScheme == .dark ? Color.white.opacity(0.92) : Color(red: 0.08, green: 0.08, blue: 0.08)
        let primaryText = colorScheme == .dark ? Color(red: 0.08, green: 0.08, blue: 0.08) : Color.white

        return HStack(spacing: 8) {
            switch coordinator.phase {
            case .recording:
                Button {
                    coordinator.stopDictation()
                } label: {
                    Label("Stop & Paste", systemImage: "stop.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(primaryFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    coordinator.cancelDictation()
                } label: {
                    Text("Esc")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(inkPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(glassChipFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(glassChipBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help("Cancel dictation (Esc)")

            case .transcribing, .enhancing, .translating:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                        .colorScheme(colorScheme)
                    Text(coordinator.phase == .transcribing ? "Transcribing…" : (coordinator.phase == .enhancing ? "Enhancing…" : "Translating…"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(inkSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(glassChipFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(glassChipBorder, lineWidth: 1)
                )

                Button {
                    coordinator.cancelDictation()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(inkPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(glassChipFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(glassChipBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

            default:
                Button {
                    coordinator.startDictation()
                } label: {
                    Label("Start Dictation", systemImage: "mic.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(primaryFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var quickSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Trigger")
                    .font(.system(size: 12))
                    .foregroundStyle(inkSecondary)
                Spacer()
                NotionSegmentedPicker(
                    options: TriggerMode.allCases,
                    selection: $coordinator.settings.triggerMode,
                    translucent: true,
                    label: \.displayName
                )
                .frame(width: 190)
            }

            HStack {
                Text("Model")
                    .font(.system(size: 12))
                    .foregroundStyle(inkSecondary)
                Spacer()
                Menu {
                    ForEach(SpeechEngineKind.allCases) { kind in
                        Button {
                            coordinator.settings.activeCustomSpeechModelID = nil
                            coordinator.settings.speechEngine = kind
                        } label: {
                            if coordinator.settings.activeCustomSpeechModelID == nil && coordinator.settings.speechEngine == kind {
                                Label(kind.displayName, systemImage: "checkmark")
                            } else {
                                Text(kind.displayName)
                            }
                        }
                    }
                    let customSpeech = coordinator.settings.customModels.filter { $0.role == .speech }
                    if !customSpeech.isEmpty {
                        Divider()
                        ForEach(customSpeech) { custom in
                            Button {
                                coordinator.settings.activeCustomSpeechModelID = custom.id
                                if custom.format == .openRouterCloud, case .openRouter(let slug) = custom.source {
                                    coordinator.settings.openRouterSTTModel = slug
                                    coordinator.settings.speechEngine = .openRouterSTT
                                }
                            } label: {
                                if coordinator.settings.activeCustomSpeechModelID == custom.id {
                                    Label(custom.name, systemImage: "checkmark")
                                } else {
                                    Text(custom.name)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(coordinator.settings.activeSpeechDisplayName)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(inkSecondary)
                    }
                    .foregroundStyle(inkPrimary)
                    .padding(.horizontal, 10)
                    .frame(width: 190, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(glassChipFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(glassChipBorder, lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 190)
            }

            if translatorInstalled {
                HStack {
                    Text("Translate")
                        .font(.system(size: 12))
                        .foregroundStyle(inkSecondary)
                    Spacer()
                    Menu {
                        Button {
                            coordinator.settings.offlineTranslationEnabled = false
                        } label: {
                            if !coordinator.settings.offlineTranslationEnabled {
                                Label("Off", systemImage: "checkmark")
                            } else {
                                Text("Off")
                            }
                        }
                        Divider()
                        ForEach(TranslationDirection.allCases) { dir in
                            Button {
                                coordinator.settings.translationDirection = dir
                                coordinator.settings.offlineTranslationEnabled = true
                            } label: {
                                if coordinator.settings.offlineTranslationEnabled && coordinator.settings.translationDirection == dir {
                                    Label(dir.displayName, systemImage: "checkmark")
                                } else {
                                    Text(dir.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(coordinator.settings.offlineTranslationEnabled
                                 ? coordinator.settings.translationDirection.shortLabel
                                 : "Off")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(inkSecondary)
                        }
                        .foregroundStyle(inkPrimary)
                        .padding(.horizontal, 10)
                        .frame(width: 190, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(glassChipFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(glassChipBorder, lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 190)
                }
            }

            if let err = hotKeyManager.chordRegistrationError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(inkSecondary)
            }
        }
    }

    private var footerButtons: some View {
        HStack {
            Button {
                openSection(.home)
            } label: {
                Label("Open MBoard", systemImage: "macwindow")
            }
            .buttonStyle(.plain)
            .foregroundStyle(inkPrimary)

            Spacer()

            Button {
                openSection(.shortcutsAudio)
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(.plain)
            .foregroundStyle(inkPrimary)

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .foregroundStyle(inkSecondary)
        }
        .font(.system(size: 11.5, weight: .medium))
    }

    private var statusSummary: String {
        switch coordinator.phase {
        case .idle:
            return coordinator.settings.activeSpeechDisplayName
        case .recording:
            return "Listening… \(DictationPillView.formatElapsed(coordinator.elapsedSeconds))"
        case .transcribing:
            return "Transcribing…"
        case .enhancing:
            return "Enhancing…"
        case .translating:
            return "Translating…"
        case .result(let outcome):
            return outcome.hudLabel
        case .noSpeech:
            return "No speech detected"
        case .error(let err):
            return err.message
        }
    }
}

struct MBoardLogoBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var translatorInstalled = false
    var size: CGFloat = 28

    var body: some View {
        let isDark = colorScheme == .dark
        let bg = isDark
            ? Color(red: 0.098, green: 0.098, blue: 0.098)
            : Color.white
        let fg = isDark
            ? Color.white
            : Color(red: 0.067, green: 0.067, blue: 0.067)
        let stroke = isDark
            ? Color.white.opacity(0.18)
            : Color.black.opacity(0.14)
        let radius = size * 0.25

        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(bg)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(stroke, lineWidth: 0.75)
            MBoardMarkShape()
                .fill(fg)
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
    }
}

/// Exact double-arch MBoard lowercase "m" normalized on a 1024x1024 grid.
struct MBoardMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 1024.0
        let sy = rect.height / 1024.0
        let rOut = 177.0 * min(sx, sy)
        let rIn = 71.0 * min(sx, sy)
        let rCap = 53.0 * min(sx, sy)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        path.move(to: pt(211, 659))
        path.addLine(to: pt(211, 488))
        path.addArc(
            center: pt(388, 488),
            radius: rOut,
            startAngle: .degrees(180),
            endAngle: .degrees(315.49),
            clockwise: false
        )
        path.addArc(
            center: pt(636, 488),
            radius: rOut,
            startAngle: .degrees(224.51),
            endAngle: .degrees(0),
            clockwise: false
        )
        path.addLine(to: pt(813, 659))
        path.addArc(
            center: pt(760, 659),
            radius: rCap,
            startAngle: .degrees(0),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.addLine(to: pt(707, 488))
        path.addArc(
            center: pt(636, 488),
            radius: rIn,
            startAngle: .degrees(0),
            endAngle: .degrees(180),
            clockwise: true
        )
        path.addLine(to: pt(565, 659))
        path.addArc(
            center: pt(512, 659),
            radius: rCap,
            startAngle: .degrees(0),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.addLine(to: pt(459, 488))
        path.addArc(
            center: pt(388, 488),
            radius: rIn,
            startAngle: .degrees(0),
            endAngle: .degrees(180),
            clockwise: true
        )
        path.addLine(to: pt(317, 659))
        path.addArc(
            center: pt(264, 659),
            radius: rCap,
            startAngle: .degrees(0),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}
