import AppKit
import ApplicationServices
import Combine
import MBoardCore

public enum PrivacySettingsPane: String, CaseIterable, Sendable {
    case microphone = "Privacy_Microphone"
    case accessibility = "Privacy_Accessibility"
    case inputMonitoring = "Privacy_ListenEvent"

    public var modernURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(rawValue)")!
    }

    public var legacyURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")!
    }

    public var breadcrumb: String {
        switch self {
        case .microphone:
            return "System Settings → Privacy & Security → Microphone"
        case .accessibility:
            return "System Settings → Privacy & Security → Accessibility"
        case .inputMonitoring:
            return "System Settings → Privacy & Security → Input Monitoring"
        }
    }
}

@MainActor
public final class PermissionsService: ObservableObject {
    @Published public private(set) var microphoneStatus: MicrophonePermissionStatus = .notDetermined
    @Published public private(set) var axTrusted: Bool = false
    @Published public private(set) var postEventGranted: Bool = false
    @Published public private(set) var inputMonitoringGranted: Bool = false
    @Published public private(set) var signingStatusText: String = "Checking…"
    @Published public private(set) var isPollingSettings: Bool = false
    @Published public private(set) var lastActionNotice: String?

    private let audioService: AudioCaptureService
    private let hotKeyManager: HotKeyManager
    private var pollTask: Task<Void, Never>?
    private var pollGeneration: UInt64 = 0
    private nonisolated(unsafe) var activeObserver: NSObjectProtocol?

    public var microphoneGranted: Bool {
        microphoneStatus == .authorized
    }

    public var accessibilityGranted: Bool {
        axTrusted && postEventGranted
    }

    public var missingCorePermissionsCount: Int {
        (microphoneGranted ? 0 : 1) + (accessibilityGranted ? 0 : 1)
    }

    public init(audioService: AudioCaptureService, hotKeyManager: HotKeyManager) {
        self.audioService = audioService
        self.hotKeyManager = hotKeyManager
        refresh()

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    public func refresh() {
        microphoneStatus = audioService.permissionStatus()
        axTrusted = AXIsProcessTrusted()
        postEventGranted = CGPreflightPostEventAccess()
        hotKeyManager.refreshPermissions()
        inputMonitoringGranted = hotKeyManager.inputMonitoringGranted
        signingStatusText = Self.currentBundleSigningStatus()
    }

    public func requestOrOpenMicrophone() {
        lastActionNotice = nil
        if audioService.permissionStatus() == .notDetermined {
            NSApp.activate(ignoringOtherApps: true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.audioService.requestPermission()
                self.refresh()
                if !granted {
                    self.openPrivacyPane(.microphone)
                }
            }
        } else {
            openPrivacyPane(.microphone)
        }
    }

    public func requestOrOpenAccessibility() {
        lastActionNotice = nil
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacyPane(.accessibility)
    }

    public func requestOrOpenInputMonitoring() {
        lastActionNotice = nil
        hotKeyManager.requestInputMonitoringPermission()
        openPrivacyPane(.inputMonitoring)
    }

    public func openPrivacyPane(_ pane: PrivacySettingsPane) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let primaryConfig = NSWorkspace.OpenConfiguration()
            primaryConfig.activates = true
            primaryConfig.hidesOthers = false
            do {
                _ = try await NSWorkspace.shared.open(pane.modernURL, configuration: primaryConfig)
                self.bringSystemSettingsToFront()
            } catch {
                let fallbackConfig = NSWorkspace.OpenConfiguration()
                fallbackConfig.activates = true
                fallbackConfig.hidesOthers = false
                do {
                    _ = try await NSWorkspace.shared.open(pane.legacyURL, configuration: fallbackConfig)
                    self.bringSystemSettingsToFront()
                } catch {
                    self.lastActionNotice = "Open manually: \(pane.breadcrumb) (\(error.localizedDescription))"
                }
            }
            self.startShortPolling()
        }
    }

    public func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private func bringSystemSettingsToFront() {
        if let settingsApp = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.systempreferences"
        ).first {
            settingsApp.activate()
        }
    }

    private func startShortPolling() {
        pollTask?.cancel()
        pollGeneration &+= 1
        let gen = pollGeneration
        isPollingSettings = true
        pollTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.pollGeneration == gen {
                    self.isPollingSettings = false
                }
            }
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.pollGeneration == gen else { return }
                self.refresh()
            }
        }
    }

    public static func currentBundleSigningStatus() -> String {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
              let staticCode = code
        else {
            return "Unknown"
        }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any]
        else {
            return "Unsigned"
        }
        if let flags = info[kSecCodeInfoFlags as String] as? UInt32,
           (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0 {
            return "Ad-hoc (-)"
        }
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            return "Team \(team)"
        }
        return "Local Certificate"
    }
}
