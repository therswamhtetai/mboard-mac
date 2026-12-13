import MBoardCore
import SwiftUI

struct PermissionsPasteSectionView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var permissions: PermissionsService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerRow

                if let notice = permissions.lastActionNotice {
                    NotionCard(subtle: true, padding: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(MBoardTheme.primaryInk)
                            Text(notice)
                                .font(.system(size: 12))
                                .foregroundStyle(MBoardTheme.primaryInk)
                            Spacer()
                        }
                    }
                }

                VStack(spacing: 12) {
                    PermissionRowCard(
                        title: "Microphone",
                        requirement: "Required",
                        detail: "Captures your voice for mixed Burmese and English speech recognition.",
                        breadcrumb: PrivacySettingsPane.microphone.breadcrumb,
                        granted: permissions.microphoneGranted,
                        actionTitle: permissions.microphoneStatus == .notDetermined ? "Request Access" : "Open Settings",
                        action: { permissions.requestOrOpenMicrophone() }
                    )

                    PermissionRowCard(
                        title: "Accessibility",
                        requirement: "Recommended",
                        detail: "Verifies the active text field and auto-pastes refined transcripts with ⌘V. Without this, transcripts are copied to your clipboard instead.",
                        breadcrumb: PrivacySettingsPane.accessibility.breadcrumb,
                        granted: permissions.accessibilityGranted,
                        actionTitle: "Open Settings",
                        showsAccessibilityHelp: true,
                        onRevealApp: { permissions.revealAppInFinder() },
                        onRefresh: { permissions.refresh() },
                        action: { permissions.requestOrOpenAccessibility() }
                    )

                    PermissionRowCard(
                        title: "Input Monitoring",
                        requirement: "Optional",
                        detail: "Only needed if you choose a single-key modifier trigger (Right ⌥, Right ⌘, or Fn). Standard shortcuts like ⌥ Space work without it.",
                        breadcrumb: PrivacySettingsPane.inputMonitoring.breadcrumb,
                        granted: permissions.inputMonitoringGranted,
                        actionTitle: "Open Settings",
                        action: { permissions.requestOrOpenInputMonitoring() }
                    )
                }

                pasteBehaviorCard
                codeSigningCard
            }
            .padding(32)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            permissions.refresh()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 12) {
            NotionPageHeader(
                "Permissions & Paste",
                subtitle: "Grant macOS access for recording, verified auto-paste, and optional single-key triggers."
            )
            Spacer()
            HStack(spacing: 8) {
                if permissions.isPollingSettings {
                    NotionStatusBadge(text: "Watching Settings…", style: .subtle)
                }
                Button("Reveal App") {
                    permissions.revealAppInFinder()
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                .help("Show MBoard.app in Finder so you can drag it into System Settings if needed")

                Button("Refresh") {
                    permissions.refresh()
                }
                .buttonStyle(NotionSecondaryButtonStyle(compact: true))
            }
        }
    }

    private var pasteBehaviorCard: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                NotionSectionHeading("Paste Behavior")

                Toggle(isOn: $coordinator.settings.autoPasteEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-paste refined text into the active app")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Verifies focus stayed in the same input field before pasting, and falls back to clipboard safely if focus changes.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())

                Rectangle().fill(MBoardTheme.hairline).frame(height: 1)

                Toggle(isOn: $coordinator.settings.terminalMultilineCopyOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Copy-only for multiline text in Terminal")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("Prevents accidental command execution when dictating multiple lines into a terminal emulator.")
                            .font(.system(size: 12))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }
                .toggleStyle(NotionToggleStyle())
                .disabled(!coordinator.settings.autoPasteEnabled)
                .opacity(coordinator.settings.autoPasteEnabled ? 1.0 : 0.45)
            }
        }
    }

    private var codeSigningCard: some View {
        NotionCard(subtle: true, padding: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Bundle Signature")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MBoardTheme.primaryInk)
                    Text("Ad-hoc signed builds may ask you to re-enable Accessibility after rebuilds. Persistent local signing survives rebuilds cleanly.")
                        .font(.system(size: 12))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }
                Spacer()
                NotionStatusBadge(
                    text: permissions.signingStatusText,
                    style: permissions.signingStatusText.contains("Ad-hoc") ? .outline : .solid
                )
            }
        }
    }
}

struct PermissionRowCard: View {
    let title: String
    let requirement: String
    let detail: String
    let breadcrumb: String
    let granted: Bool
    let actionTitle: String
    var showsAccessibilityHelp: Bool = false
    var onRevealApp: (() -> Void)? = nil
    var onRefresh: (() -> Void)? = nil
    let action: () -> Void

    @State private var userExpandedHelp: Bool? = nil

    private var isTroubleshootingExpanded: Bool {
        userExpandedHelp ?? !granted
    }

    var body: some View {
        NotionCard(subtle: false, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(MBoardTheme.primaryInk)

                            NotionStatusBadge(
                                text: granted ? "Granted" : requirement,
                                systemImage: granted ? "checkmark" : nil,
                                style: granted ? .solid : .outline
                            )
                        }

                        Text(detail)
                            .font(.system(size: 12.5))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    if granted {
                        Button("Open Settings", action: action)
                            .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                    } else {
                        Button(actionTitle, action: action)
                            .buttonStyle(NotionPrimaryButtonStyle(compact: true))
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MBoardTheme.tertiaryInk)
                    Text(breadcrumb)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(MBoardTheme.secondaryInk)

                    Spacer()

                    if showsAccessibilityHelp {
                        Button(isTroubleshootingExpanded ? "Hide help" : "Can't find MBoard?") {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                userExpandedHelp = !isTroubleshootingExpanded
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                    }
                }

                if showsAccessibilityHelp && isTroubleshootingExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("If MBoard isn't visible or stays disabled in System Settings → Privacy & Security → Accessibility:")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                        Text("1. Click Open Settings above, then click + at the bottom of the Accessibility list (or remove & re-add an older MBoard entry after rebuilding).\n2. Select MBoard at: \(Bundle.main.bundlePath)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MBoardTheme.secondaryInk)
                            .textSelection(.enabled)

                        HStack(spacing: 8) {
                            if let onRevealApp {
                                Button("Reveal Running App", action: onRevealApp)
                                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            }
                            if let onRefresh {
                                Button("Recheck", action: onRefresh)
                                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MBoardTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .onChange(of: granted) { _, nowGranted in
            if nowGranted {
                userExpandedHelp = false
            }
        }
    }
}
