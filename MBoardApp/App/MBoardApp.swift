import AppKit
import MBoardCore
import SwiftUI

extension Notification.Name {
    static let mboardOpenMainWindow = Notification.Name("com.mboard.mac.openMainWindow")
    static let mboardOpenOnboardingWindow = Notification.Name("com.mboard.mac.openOnboardingWindow")
}

@MainActor
final class AppRuntime: ObservableObject {
    static let shared = AppRuntime()

    let keyStore: KeychainStore
    let audioService: AudioCaptureService
    let focusTracker: FocusTracker
    let autoPaster: AutoPaster
    let coordinator: DictationCoordinator
    let hotKeyManager: HotKeyManager
    let hudController: FloatingHUDController
    let setupRunner: RuntimeSetupRunner
    let permissions: PermissionsService

    @Published var selectedSection: AppSection = .home
    @Published var onboardingStep: Int = 1

    private init() {
        let keyStore = KeychainStore()
        let audioService = AudioCaptureService()
        let focusTracker = FocusTracker()
        let autoPaster = AutoPaster()
        let settingsStore = SettingsStore()
        let historyStore = HistoryStore()

        let coordinator = DictationCoordinator(
            audioCapture: audioService,
            focusCapture: focusTracker,
            textInserter: autoPaster,
            keyStore: keyStore,
            settingsStore: settingsStore,
            historyStore: historyStore,
            soundPlayer: SoundFeedbackPlayer()
        )
        let hotKeyManager = HotKeyManager(coordinator: coordinator)
        let permissions = PermissionsService(audioService: audioService, hotKeyManager: hotKeyManager)

        self.keyStore = keyStore
        self.audioService = audioService
        self.focusTracker = focusTracker
        self.autoPaster = autoPaster
        self.coordinator = coordinator
        self.hotKeyManager = hotKeyManager
        self.hudController = FloatingHUDController(coordinator: coordinator)
        self.setupRunner = RuntimeSetupRunner()
        self.permissions = permissions
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminationScheduled = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let runtime = AppRuntime.shared

        // Never open UI windows automatically when hosted inside XCTest.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }

        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--section"), idx + 1 < args.count,
           let requested = AppSection(rawValue: args[idx + 1]) {
            runtime.selectedSection = requested
        }
        if let stepIdx = args.firstIndex(of: "--onboarding-step"), stepIdx + 1 < args.count,
           let stepNum = Int(args[stepIdx + 1]) {
            runtime.onboardingStep = max(1, min(4, stepNum))
        }

        let forceOnboarding = args.contains("--open-onboarding") || args.contains("--onboarding-step")
        let forceMain = args.contains("--open-main") || args.contains("--section")
        let shouldAutoOnboard = !forceMain && !runtime.coordinator.settings.hasCompletedOnboarding

        if forceOnboarding || shouldAutoOnboard {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                NotificationCenter.default.post(name: .mboardOpenOnboardingWindow, object: nil)
            }
        } else if forceMain {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                NotificationCenter.default.post(name: .mboardOpenMainWindow, object: runtime.selectedSection)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !AppRuntime.shared.coordinator.settings.hasCompletedOnboarding {
            NotificationCenter.default.post(name: .mboardOpenOnboardingWindow, object: nil)
        } else {
            NotificationCenter.default.post(name: .mboardOpenMainWindow, object: AppRuntime.shared.selectedSection)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationScheduled else { return .terminateLater }
        terminationScheduled = true
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await LocalASRWorkerClient.shared.shutdown()
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(2))
                }
                _ = await group.next()
                group.cancelAll()
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct MBoardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var runtime = AppRuntime.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(
                coordinator: runtime.coordinator,
                hotKeyManager: runtime.hotKeyManager,
                permissions: runtime.permissions,
                openSection: { section in
                    openMainWindow(section: section)
                }
            )
        } label: {
            MenuBarIconLabel(coordinator: runtime.coordinator)
                .onReceive(NotificationCenter.default.publisher(for: .mboardOpenMainWindow)) { note in
                    let target = (note.object as? AppSection) ?? runtime.selectedSection
                    openMainWindow(section: target)
                }
                .onReceive(NotificationCenter.default.publisher(for: .mboardOpenOnboardingWindow)) { _ in
                    openOnboardingWindow(step: runtime.onboardingStep)
                }
        }
        .menuBarExtraStyle(.window)

        Window("MBoard", id: "main") {
            MainWindowView(
                runtime: runtime,
                coordinator: runtime.coordinator,
                hotKeyManager: runtime.hotKeyManager,
                setupRunner: runtime.setupRunner,
                permissions: runtime.permissions,
                openOnboarding: {
                    openOnboardingWindow(step: 1)
                }
            )
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 680)
        .windowResizability(.contentMinSize)

        Window("Welcome to MBoard", id: "onboarding") {
            OnboardingView(
                runtime: runtime,
                coordinator: runtime.coordinator,
                setupRunner: runtime.setupRunner,
                permissions: runtime.permissions,
                keyStore: runtime.keyStore,
                finishOnboarding: {
                    openMainWindow(section: .home)
                },
                closeOnboarding: {
                    // Nothing extra; AppWindowPolicyManager switches policy back to accessory if no standard window remains.
                }
            )
            .background(OnboardingWindowConfigurator())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 680, height: 620)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    openMainWindow(section: .shortcutsAudio)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }

    private func openMainWindow(section: AppSection) {
        runtime.selectedSection = section
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain && $0.title == "MBoard" }) {
                window.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func openOnboardingWindow(step: Int = 1) {
        runtime.onboardingStep = max(1, min(4, step))
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindow(id: "onboarding")
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain && $0.title == "Welcome to MBoard" }) {
                window.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private struct OnboardingWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            AppWindowPolicyManager.shared.trackWindow(window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct MenuBarIconLabel: View {
    @ObservedObject var coordinator: DictationCoordinator

    var body: some View {
        Image(nsImage: MBoardMenuBarIcon.image(for: coordinator.phase))
            .renderingMode(.template)
            .accessibilityLabel("MBoard Dictation")
    }
}
