import AppKit
import MBoardCore
import SwiftUI
import XCTest
@testable import MBoard

@MainActor
final class VisualSnapshotTests: XCTestCase {
    func testRenderAllMainSectionsOnboardingAndLiquidGlass() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["MBOARD_SNAPSHOT_DIR"], !outputDir.isEmpty else {
            let runtime = AppRuntime.shared
            let host = NSHostingView(
                rootView: MainWindowView(
                    runtime: runtime,
                    coordinator: runtime.coordinator,
                    hotKeyManager: runtime.hotKeyManager,
                    setupRunner: runtime.setupRunner,
                    permissions: runtime.permissions
                )
            )
            host.frame = NSRect(x: 0, y: 0, width: 1020, height: 680)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, 1020)
            return
        }

        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let runtime = AppRuntime.shared
        let origPreset = runtime.coordinator.settings.enhancementPreset
        let origStep = runtime.onboardingStep
        defer {
            runtime.coordinator.settings.enhancementPreset = origPreset
            runtime.onboardingStep = origStep
        }

        // 1. Desktop Main Window Sections
        let sections: [(AppSection, String)] = [
            (.home, "01-home"),
            (.models, "02-models"),
            (.enhancement, "03-enhancement"),
            (.shortcutsAudio, "04-shortcuts-audio"),
            (.permissionsPaste, "05-permissions-paste"),
        ]

        for (section, slug) in sections {
            if section == .enhancement {
                runtime.coordinator.settings.enhancementPreset = .custom
            }
            runtime.selectedSection = section
            let view = MainWindowView(
                runtime: runtime,
                coordinator: runtime.coordinator,
                hotKeyManager: runtime.hotKeyManager,
                setupRunner: runtime.setupRunner,
                permissions: runtime.permissions
            )
            try await renderView(
                view,
                size: NSSize(width: 1020, height: 680),
                appearance: .darkAqua,
                to: dirURL.appendingPathComponent("\(slug)-dark.png")
            )
            if section == .home || section == .models {
                try await renderView(
                    view,
                    size: NSSize(width: 1020, height: 680),
                    appearance: .aqua,
                    to: dirURL.appendingPathComponent("\(slug)-light.png")
                )
            }
        }

        // 2. Native Liquid Glass Menu Bar Dropdown over textured wallpaper backdrop
        let menuView = MenuBarView(
            coordinator: runtime.coordinator,
            hotKeyManager: runtime.hotKeyManager,
            permissions: runtime.permissions,
            openSection: { _ in }
        )
        let menuDark = glassPopoverShowcase(menuView: menuView, isDark: true)
        let menuLight = glassPopoverShowcase(menuView: menuView, isDark: false)
        try await renderView(
            menuDark,
            size: NSSize(width: 364, height: 276),
            appearance: .darkAqua,
            to: dirURL.appendingPathComponent("06-menubar-liquidglass-dark.png")
        )
        try await renderView(
            menuLight,
            size: NSSize(width: 364, height: 276),
            appearance: .aqua,
            to: dirURL.appendingPathComponent("06-menubar-liquidglass-light.png")
        )

        // 3. Enlarged HUD States & Enlarged Status Bar Icon
        let statusImg = MBoardMenuBarIcon.image(for: .idle)
        let hudShowcase = VStack(spacing: 20) {
            HStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text("STATUS BAR ICON (18pt)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 18) {
                        HStack(spacing: 8) {
                            Image(nsImage: statusImg)
                                .renderingMode(.template)
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color(red: 0.14, green: 0.14, blue: 0.14), in: RoundedRectangle(cornerRadius: 8))

                        Image(nsImage: statusImg)
                            .renderingMode(.template)
                            .scaleEffect(2.0)
                            .frame(width: 36, height: 36)
                            .foregroundStyle(.white)
                            .background(Color(red: 0.14, green: 0.14, blue: 0.14), in: RoundedRectangle(cornerRadius: 8))
                    }
                }

                VStack(spacing: 6) {
                    Text("IDLE HOME BAR (60×6 pt)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(Color(red: 0.12, green: 0.12, blue: 0.12))
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(Color.white.opacity(0.44))
                            .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(Color.black.opacity(0.35), lineWidth: 0.5))
                            .frame(width: 60, height: 6)
                    }
                    .frame(width: 180, height: 36)
                }
            }

            VStack(spacing: 8) {
                Text("ENLARGED RECORDING HUD (208×44 pt) + LIVE PREVIEW")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.14, green: 0.14, blue: 0.14))
                    VStack(spacing: 8) {
                        LivePreviewCardView(
                            committedText: "မင်္ဂလာပါ ဒီနေ့ MBoard desktop UI ကို",
                            interimText: "Notion monochrome style နဲ့ ပြင်နေပါတယ်",
                            isEnhancing: false,
                            isBurmeseOnlyEngine: false,
                            reduceMotion: true
                        )
                        HStack(spacing: 0) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.78))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.11), in: Circle())
                            Spacer(minLength: 10)
                            HStack(spacing: 9) {
                                WaveformBarsView(
                                    levels: [0.18, 0.44, 0.72, 0.94, 1.0, 0.86, 0.62, 0.36, 0.22],
                                    isListening: true,
                                    reduceMotion: false
                                )
                                Text("0:12")
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(0.86))
                                    .frame(width: 40, alignment: .leading)
                            }
                            Spacer(minLength: 10)
                            Image(systemName: "stop.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(MBoardTheme.hudSurface)
                                .frame(width: 28, height: 28)
                                .background(Color.white, in: Circle())
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 208, height: 44)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(MBoardTheme.hudSurface).shadow(color: .black.opacity(0.26), radius: 10, y: 3))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(MBoardTheme.hudBorder, lineWidth: 1))
                    }
                    .padding(16)
                }
                .frame(width: 380, height: 176)
            }
        }
        .padding(24)
        .background(MBoardTheme.canvas)

        try await renderView(
            hudShowcase,
            size: NSSize(width: 440, height: 340),
            appearance: .darkAqua,
            to: dirURL.appendingPathComponent("07-hud-and-icon.png")
        )

        // 4. All 4 Onboarding Steps (Dark Mode) + Step 3 (Light Mode)
        for stepNum in 1...4 {
            runtime.onboardingStep = stepNum
            let onboarding = OnboardingView(
                runtime: runtime,
                coordinator: runtime.coordinator,
                setupRunner: runtime.setupRunner,
                permissions: runtime.permissions,
                keyStore: runtime.keyStore,
                finishOnboarding: {},
                closeOnboarding: {}
            )
            try await renderView(
                onboarding,
                size: NSSize(width: 680, height: 620),
                appearance: .darkAqua,
                to: dirURL.appendingPathComponent("08-onboarding-step\(stepNum)-dark.png")
            )
            if stepNum == 3 {
                try await renderView(
                    onboarding,
                    size: NSSize(width: 680, height: 620),
                    appearance: .aqua,
                    to: dirURL.appendingPathComponent("08-onboarding-step\(stepNum)-light.png")
                )
            }
        }

        // 5. Add Model & Quick Translate Sheets
        try await renderView(
            AddModelSheetView(
                coordinator: runtime.coordinator,
                setupRunner: runtime.setupRunner,
                onModelAdded: {}
            ),
            size: NSSize(width: 580, height: 540),
            appearance: .darkAqua,
            to: dirURL.appendingPathComponent("09-add-model-dark.png")
        )
        try await renderView(
            QuickTranslateSheetView(
                coordinator: runtime.coordinator,
                initialText: "အီလက်ထရွန်းနစ် သည် လျှပ်စစ်ပတ်လမ်းများကို လေ့လာသည့် ပညာ ဖြစ်သည်။",
                autoTranslateOnAppear: false
            ),
            size: NSSize(width: 560, height: 470),
            appearance: .darkAqua,
            to: dirURL.appendingPathComponent("10-quick-translate-dark.png")
        )
    }

    private func glassPopoverShowcase(menuView: MenuBarView, isDark: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.16, green: 0.21, blue: 0.30), Color(red: 0.22, green: 0.16, blue: 0.24)]
                    : [Color(red: 0.62, green: 0.74, blue: 0.88), Color(red: 0.78, green: 0.84, blue: 0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GlassSurfaceView(cornerRadius: 18, interactive: false) {
                menuView
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(isDark ? 0.18 : 0.45), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
            .padding(24)
        }
    }

    private func renderView<V: View>(
        _ view: V,
        size: NSSize,
        appearance: NSAppearance.Name,
        to url: URL
    ) async throws {
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: appearance)
        win.contentView = host
        win.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            XCTFail("Could not allocate bitmap rep for \(url.lastPathComponent)")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Could not encode PNG for \(url.lastPathComponent)")
            return
        }
        try png.write(to: url)
        win.close()
    }
}
