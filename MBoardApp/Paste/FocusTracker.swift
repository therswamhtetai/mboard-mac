import AppKit
import ApplicationServices
import MBoardCore

public final class FocusTracker: FocusCapturing, @unchecked Sendable {
    private static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
    ]

    private static let terminalMarkers: [String] = [
        "xterm",
        "terminal",
        "console",
        "pty",
        "tty",
        "iterm",
        "ghostty",
        "alacritty",
        "wezterm",
        "kitty",
    ]

    public static func isEmbeddedTerminalContext(
        role: String?,
        subrole: String?,
        description: String?,
        title: String?,
        identifier: String?,
        domClasses: [String],
        windowTitle: String?
    ) -> Bool {
        if role == "AXTerminal" || subrole == "AXTerminal" {
            return true
        }
        var haystackParts: [String] = []
        if let role { haystackParts.append(role) }
        if let subrole { haystackParts.append(subrole) }
        if let description { haystackParts.append(description) }
        if let title { haystackParts.append(title) }
        if let identifier { haystackParts.append(identifier) }
        haystackParts.append(contentsOf: domClasses)
        if let windowTitle { haystackParts.append(windowTitle) }

        let combined = haystackParts.joined(separator: " ").lowercased()
        if combined.isEmpty { return false }
        return terminalMarkers.contains(where: { marker in
            if marker == "pty" || marker == "tty" {
                return combined.range(of: "\\b\(marker)\\b", options: .regularExpression) != nil
            }
            return combined.contains(marker)
        })
    }

    private let lock = NSLock()
    private var switchObserver: NSObjectProtocol?
    private var appSwitchedDuringSession = false
    private var initialFocusedElement: AXUIElement?
    private var initialFocusedWindow: AXUIElement?

    public init() {}

    @MainActor
    public func captureSnapshot() -> FocusSnapshot? {
        endSession()
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = front.processIdentifier
        let bundleID = front.bundleIdentifier
        let appName = front.localizedName

        // Never query AX synchronously on MBoard's own PID; doing so can stall or time out on the main actor.
        if pid == ProcessInfo.processInfo.processIdentifier {
            lock.lock()
            appSwitchedDuringSession = false
            initialFocusedElement = nil
            initialFocusedWindow = nil
            lock.unlock()
            return FocusSnapshot(
                processID: pid,
                bundleIdentifier: bundleID,
                appName: appName,
                windowTitle: nil,
                elementRole: nil,
                isSecureField: false,
                isTerminalApp: false,
                hasVerifiedElement: false
            )
        }

        var windowTitle: String?
        var role: String?
        var subrole: String?
        var isSecure = false
        var embeddedTerminal = false
        var focusedElement: AXUIElement?
        var focusedWindow: AXUIElement?

        if AXIsProcessTrusted() {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)

            var windowObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowObj) == .success,
               let win = windowObj,
               CFGetTypeID(win) == AXUIElementGetTypeID() {
                let winElement = unsafeDowncast(win, to: AXUIElement.self)
                focusedWindow = winElement
                windowTitle = copyStringAttribute(winElement, kAXTitleAttribute as CFString)
            }

            var focusedObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
               let elem = focusedObj,
               CFGetTypeID(elem) == AXUIElementGetTypeID() {
                let axElem = unsafeDowncast(elem, to: AXUIElement.self)
                focusedElement = axElem
                role = copyStringAttribute(axElem, kAXRoleAttribute as CFString)
                subrole = copyStringAttribute(axElem, kAXSubroleAttribute as CFString)
                isSecure = (role == "AXSecureTextField" || subrole == "AXSecureTextField" || subrole == "AXSecureTextArea")
                embeddedTerminal = detectEmbeddedTerminalHierarchy(startingAt: axElem, windowTitle: windowTitle)
            }
        }

        lock.lock()
        appSwitchedDuringSession = false
        initialFocusedElement = focusedElement
        initialFocusedWindow = focusedWindow
        lock.unlock()

        startObservingAppSwitches(expectedPID: pid)

        let isTerminal = (bundleID.map { Self.terminalBundleIDs.contains($0) } ?? false) || embeddedTerminal
        let verified = (focusedElement != nil && role != nil)
        return FocusSnapshot(
            processID: pid,
            bundleIdentifier: bundleID,
            appName: appName,
            windowTitle: windowTitle,
            elementRole: role,
            isSecureField: isSecure,
            isTerminalApp: isTerminal,
            hasVerifiedElement: verified
        )
    }

    @MainActor
    public func hasFocusChanged(since snapshot: FocusSnapshot?) -> Bool {
        let validation = validateTargetForAutoPaste(since: snapshot)
        return validation == .focusChanged
    }

    @MainActor
    public func validateTargetForAutoPaste(since snapshot: FocusSnapshot?) -> FocusValidationResult {
        guard AXIsProcessTrusted() else {
            return .accessibilityDenied
        }
        guard let snapshot else {
            return .unverifiableFocus
        }
        if snapshot.processID == ProcessInfo.processInfo.processIdentifier {
            return .unverifiableFocus
        }
        if snapshot.isSecureField {
            return .secureField
        }

        lock.lock()
        let switched = appSwitchedDuringSession
        let savedElement = initialFocusedElement
        let savedWindow = initialFocusedWindow
        lock.unlock()

        if switched {
            return .focusChanged
        }
        guard let currentFront = NSWorkspace.shared.frontmostApplication,
              currentFront.processIdentifier == snapshot.processID
        else {
            return .focusChanged
        }

        guard snapshot.hasVerifiedElement,
              let savedRole = snapshot.elementRole,
              let savedElement
        else {
            return .unverifiableFocus
        }

        let appElement = AXUIElementCreateApplication(currentFront.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.20)

        if let savedWindow {
            var currentWinObj: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &currentWinObj) == .success,
                  let winRef = currentWinObj,
                  CFGetTypeID(winRef) == AXUIElementGetTypeID()
            else {
                return .unverifiableFocus
            }
            let currentWin = unsafeDowncast(winRef, to: AXUIElement.self)
            guard CFEqual(currentWin, savedWindow) else {
                return .focusChanged
            }
        }

        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
              let elem = focusedObj,
              CFGetTypeID(elem) == AXUIElementGetTypeID()
        else {
            return .unverifiableFocus
        }

        let currentElement = unsafeDowncast(elem, to: AXUIElement.self)
        guard let role = copyStringAttribute(currentElement, kAXRoleAttribute as CFString) else {
            return .unverifiableFocus
        }
        let subrole = copyStringAttribute(currentElement, kAXSubroleAttribute as CFString)
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" || subrole == "AXSecureTextArea" {
            return .secureField
        }
        guard role == savedRole else {
            return .focusChanged
        }

        guard CFEqual(currentElement, savedElement) else {
            return .focusChanged
        }
        return .verified
    }

    @MainActor
    public func captureFocusedValueFingerprint() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        lock.lock()
        let element = initialFocusedElement
        lock.unlock()
        guard let element else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.15)
        return readValueFingerprint(element)
    }

    @MainActor
    public func didFocusedValueChange(since before: String?, insertedText: String) -> Bool {
        let needle = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let before, AXIsProcessTrusted() else { return false }
        lock.lock()
        let element = initialFocusedElement
        lock.unlock()
        guard let element else { return false }
        AXUIElementSetMessagingTimeout(element, 0.15)
        guard let after = readValueFingerprint(element), after != before else { return false }
        return Self.occurrenceCount(of: needle, in: after) > Self.occurrenceCount(of: needle, in: before)
    }

    private static func occurrenceCount(of needle: String, in haystack: String) -> Int {
        var count = 0
        var start = haystack.startIndex
        while let range = haystack.range(of: needle, range: start..<haystack.endIndex) {
            count += 1
            start = range.upperBound
        }
        return count
    }

    @MainActor
    public func endSession() {
        lock.lock()
        let obs = switchObserver
        switchObserver = nil
        initialFocusedElement = nil
        initialFocusedWindow = nil
        appSwitchedDuringSession = false
        lock.unlock()
        if let obs {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    private func detectEmbeddedTerminalHierarchy(startingAt element: AXUIElement, windowTitle: String?) -> Bool {
        var current: AXUIElement? = element
        for depth in 0..<5 {
            guard let node = current else { break }
            let role = copyStringAttribute(node, kAXRoleAttribute as CFString)
            let subrole = copyStringAttribute(node, kAXSubroleAttribute as CFString)
            let desc = copyStringAttribute(node, kAXDescriptionAttribute as CFString)
            let title = copyStringAttribute(node, kAXTitleAttribute as CFString)
            let identifier = copyStringAttribute(node, kAXIdentifierAttribute as CFString)
            let domClasses = copyStringArrayAttribute(node, "AXDOMClassList" as CFString)
            if Self.isEmbeddedTerminalContext(
                role: role,
                subrole: subrole,
                description: desc,
                title: title,
                identifier: identifier,
                domClasses: domClasses,
                windowTitle: depth == 0 ? windowTitle : nil
            ) {
                return true
            }
            var parentObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentObj) == .success,
               let parent = parentObj,
               CFGetTypeID(parent) == AXUIElementGetTypeID() {
                current = unsafeDowncast(parent, to: AXUIElement.self)
            } else {
                current = nil
            }
        }
        return false
    }

    private func readValueFingerprint(_ element: AXUIElement) -> String? {
        copyStringAttribute(element, kAXValueAttribute as CFString)
    }

    private func copyStringArrayAttribute(_ element: AXUIElement, _ attribute: CFString) -> [String] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return [] }
        return (value as? [String]) ?? []
    }

    @MainActor
    private func startObservingAppSwitches(expectedPID: pid_t) {
        let obs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != expectedPID {
                self?.lock.lock()
                self?.appSwitchedDuringSession = true
                self?.lock.unlock()
            }
        }
        lock.lock()
        switchObserver = obs
        lock.unlock()
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }
}
