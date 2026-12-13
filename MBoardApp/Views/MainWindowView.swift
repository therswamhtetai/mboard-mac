import AppKit
import MBoardCore
import SwiftUI

public enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case home
    case models
    case enhancement
    case shortcutsAudio
    case permissionsPaste

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .models: return "Models"
        case .enhancement: return "Enhancement"
        case .shortcutsAudio: return "Shortcuts & Audio"
        case .permissionsPaste: return "Permissions"
        }
    }

    public var symbol: String {
        switch self {
        case .home: return "house"
        case .models: return "cpu"
        case .enhancement: return "wand.and.stars"
        case .shortcutsAudio: return "keyboard"
        case .permissionsPaste: return "lock.shield"
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var runtime: AppRuntime
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var hotKeyManager: HotKeyManager
    @ObservedObject var setupRunner: RuntimeSetupRunner
    @ObservedObject var permissions: PermissionsService
    var openOnboarding: () -> Void = {}

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 228)
                .background(MBoardTheme.sidebar)

            Rectangle()
                .fill(MBoardTheme.hairline)
                .frame(width: 1)
                .ignoresSafeArea()

            detailCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MBoardTheme.canvas)
        }
        .frame(minWidth: 860, minHeight: 560)
        .background(MainWindowConfigurator())
        .onAppear {
            permissions.refresh()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Space for macOS traffic lights when using hiddenTitleBar
            Color.clear.frame(height: 36)

            // Brand header
            HStack(spacing: 9) {
                MBoardLogoBadge(size: 22)
                Text("MBoard")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(MBoardTheme.primaryInk)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 16)

            // Primary destinations
            VStack(spacing: 2) {
                ForEach(AppSection.allCases) { section in
                    SidebarNavRow(
                        section: section,
                        isSelected: runtime.selectedSection == section,
                        badgeCount: section == .permissionsPaste ? permissions.missingCorePermissionsCount : 0
                    ) {
                        runtime.selectedSection = section
                    }
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            // Clean single footer destination matching navigation rows
            Button(action: openOnboarding) {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                        .frame(width: 18)

                    Text("Guided Setup…")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                        .lineLimit(1)

                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private var detailCanvas: some View {
        switch runtime.selectedSection {
        case .home:
            HomeSectionView(
                coordinator: coordinator,
                permissions: permissions,
                navigateTo: { runtime.selectedSection = $0 }
            )
        case .models:
            ModelsSectionView(
                coordinator: coordinator,
                setupRunner: setupRunner,
                keyStore: runtime.keyStore,
                navigateToEnhancement: { runtime.selectedSection = .enhancement }
            )
        case .enhancement:
            EnhancementSectionView(
                coordinator: coordinator,
                keyStore: runtime.keyStore
            )
        case .shortcutsAudio:
            ShortcutsAudioSectionView(
                coordinator: coordinator,
                hotKeyManager: hotKeyManager,
                audioService: runtime.audioService,
                permissions: permissions
            )
        case .permissionsPaste:
            PermissionsPasteSectionView(
                coordinator: coordinator,
                permissions: permissions
            )
        }
    }
}

private struct SidebarNavRow: View {
    let section: AppSection
    let isSelected: Bool
    let badgeCount: Int
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? MBoardTheme.primaryInk : MBoardTheme.secondaryInk)
                    .frame(width: 18)

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? MBoardTheme.primaryInk : MBoardTheme.secondaryInk)
                    .lineLimit(1)

                Spacer()

                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(MBoardTheme.primaryButtonText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(MBoardTheme.primaryButtonFill, in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? MBoardTheme.selected : (isHovering ? MBoardTheme.hover : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// Configures the hosting NSWindow so traffic lights integrate cleanly and activation policy
/// switches cleanly between `.regular` (window open) and `.accessory` (menu bar only),
/// without replacing SwiftUI's internal NSWindowDelegate.
private struct MainWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.toolbarStyle = .unifiedCompact
            AppWindowPolicyManager.shared.trackWindow(window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor
final class AppWindowPolicyManager {
    static let shared = AppWindowPolicyManager()
    private var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    func trackWindow(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        if closeObservers[key] == nil {
            let token = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] note in
                let closedWin = note.object as? NSWindow
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let closedWin {
                        self.handleWindowClosed(closedWin)
                    }
                }
            }
            closeObservers[key] = token
        }

        // Only alter activation policy during real app runs, not offscreen XCTest snapshot windows.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func handleWindowClosed(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        if let token = closeObservers.removeValue(forKey: key) {
            NotificationCenter.default.removeObserver(token)
        }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        DispatchQueue.main.async {
            let hasVisibleStandardWindow = NSApp.windows.contains { win in
                win !== window && win.isVisible && !(win is NSPanel) && win.canBecomeMain
            }
            if !hasVisibleStandardWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
