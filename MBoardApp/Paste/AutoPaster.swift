import AppKit
import ApplicationServices
import MBoardCore

public final class AutoPaster: TextInserting, @unchecked Sendable {
    private static let slowPasteBundlePrefixes: [String] = [
        "com.google.Chrome",
        "company.thebrowser.Browser", // Arc
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "com.microsoft.VSCode",
        "com.todesktop",
        "notion.id",
        "md.obsidian",
    ]

    private static let unmaterializableFilePromiseTypes: Set<String> = [
        "com.apple.NSFilePromiseItemMetaData",
        "com.apple.pasteboard.promised-file-url",
        "com.apple.pasteboard.promised-file-content-type",
        "public.file-promise",
    ]

    private let pasteboardProvider: @MainActor () -> NSPasteboard
    private let accessibilityChecker: @Sendable () -> Bool
    private let eventPoster: @MainActor @Sendable (pid_t) -> Bool
    private let customRestoreDelayMs: Int?

    public init(
        pasteboardProvider: @escaping @MainActor () -> NSPasteboard = { .general },
        accessibilityChecker: @escaping @Sendable () -> Bool = {
            AXIsProcessTrusted() && CGPreflightPostEventAccess()
        },
        eventPoster: @escaping @MainActor @Sendable (pid_t) -> Bool = { pid in AutoPaster.postCommandV(to: pid) },
        customRestoreDelayMs: Int? = nil
    ) {
        self.pasteboardProvider = pasteboardProvider
        self.accessibilityChecker = accessibilityChecker
        self.eventPoster = eventPoster
        self.customRestoreDelayMs = customRestoreDelayMs
    }

    @MainActor
    public func insertText(
        _ text: String,
        initialFocus: FocusSnapshot?,
        focusValidation: @MainActor () -> FocusValidationResult,
        settings: AppSettings
    ) async -> PasteOutcome {
        await insertText(
            text,
            initialFocus: initialFocus,
            focusValidation: focusValidation,
            beforePasteSnapshot: nil,
            didValueChangeSince: nil,
            settings: settings
        )
    }

    @MainActor
    public func insertText(
        _ text: String,
        initialFocus: FocusSnapshot?,
        focusValidation: @MainActor () -> FocusValidationResult,
        beforePasteSnapshot: (@MainActor () -> String?)?,
        didValueChangeSince: (@MainActor (String?, String) -> Bool)?,
        settings: AppSettings
    ) async -> PasteOutcome {
        guard !text.isEmpty else {
            return .copied(reason: .userPreference)
        }

        if !settings.autoPasteEnabled {
            _ = copyToClipboard(text)
            return .copied(reason: .userPreference)
        }

        if initialFocus?.isSecureField == true {
            _ = copyToClipboard(text)
            return .copied(reason: .secureField)
        }

        if settings.terminalMultilineCopyOnly,
           initialFocus?.isTerminalApp == true,
           text.contains(where: \.isNewline) {
            _ = copyToClipboard(text)
            return .copied(reason: .terminalMultiline)
        }

        guard accessibilityChecker() else {
            _ = copyToClipboard(text)
            return .copied(reason: .accessibilityDenied)
        }

        if let validationFailure = fallbackOutcome(for: focusValidation()) {
            _ = copyToClipboard(text)
            return validationFailure
        }

        guard let targetPID = initialFocus?.processID, targetPID > 0 else {
            _ = copyToClipboard(text)
            return .copied(reason: .unverifiableFocus)
        }

        // Snapshot clipboard and changeCount BEFORE writing; abort if items cannot be preserved or raced.
        let pasteboard = pasteboardProvider()
        let changeCountBeforeSnapshot = pasteboard.changeCount
        let savedSnapshot = snapshotPasteboard(pasteboard)
        if savedSnapshot.hadOriginalItems && !savedSnapshot.fullyPreserved {
            return .retained(reason: .clipboardProtected)
        }

        // Re-verify focus right before mutating clipboard and posting PID-targeted Cmd+V.
        if let validationFailure = fallbackOutcome(for: focusValidation()) {
            if pasteboard.changeCount != changeCountBeforeSnapshot {
                return .retained(reason: .clipboardProtected)
            }
            _ = copyToClipboard(text)
            return validationFailure
        }

        let beforeValue = beforePasteSnapshot?()

        // Abort before mutating if another process updated the clipboard since snapshot.
        if pasteboard.changeCount != changeCountBeforeSnapshot {
            return .retained(reason: .clipboardProtected)
        }

        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            _ = await restoreOrClearPasteboard(pasteboard, snapshot: savedSnapshot, expectedChangeCount: pasteboard.changeCount)
            return .retained(reason: .clipboardProtected)
        }
        let changeCountAfterWrite = pasteboard.changeCount

        // Final micro-check right before dispatching Cmd+V.
        // Prioritize clipboard protection if another app wrote to the clipboard during the check.
        let finalValidation = focusValidation()
        guard pasteboard.changeCount == changeCountAfterWrite else {
            return .retained(reason: .clipboardProtected)
        }
        if let validationFailure = fallbackOutcome(for: finalValidation) {
            return validationFailure
        }

        guard eventPoster(targetPID) else {
            return .copied(reason: .accessibilityDenied)
        }

        let totalDelayMs = customRestoreDelayMs ?? restoreDelayMilliseconds(for: initialFocus?.bundleIdentifier)
        let verifyDelayMs = min(120, totalDelayMs)
        if verifyDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(verifyDelayMs))
        }
        let confirmedInsertion = didValueChangeSince?(beforeValue, text) ?? false

        let remainingDelayMs = max(0, totalDelayMs - verifyDelayMs)
        if remainingDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(remainingDelayMs))
        }

        // Restore prior clipboard (or clear if originally empty) ONLY if nothing newer replaced it.
        if pasteboard.changeCount == changeCountAfterWrite {
            _ = await restoreOrClearPasteboard(
                pasteboard,
                snapshot: savedSnapshot,
                expectedChangeCount: changeCountAfterWrite
            )
        }

        return confirmedInsertion
            ? .pasted(appName: initialFocus?.appName)
            : .pasteSent(appName: initialFocus?.appName)
    }

    @MainActor
    public func copyToClipboard(_ text: String) -> Bool {
        let pasteboard = pasteboardProvider()
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    public static func postCommandV(to pid: pid_t) -> Bool {
        guard pid > 0,
              let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
        return true
    }

    private func fallbackOutcome(for validation: FocusValidationResult) -> PasteOutcome? {
        switch validation {
        case .verified:
            return nil
        case .focusChanged:
            return .copied(reason: .focusChanged)
        case .unverifiableFocus:
            return .copied(reason: .unverifiableFocus)
        case .secureField:
            return .copied(reason: .secureField)
        case .accessibilityDenied:
            return .copied(reason: .accessibilityDenied)
        }
    }

    private func restoreDelayMilliseconds(for bundleID: String?) -> Int {
        guard let bundleID else { return 240 }
        if Self.slowPasteBundlePrefixes.contains(where: { bundleID.hasPrefix($0) }) {
            return 340
        }
        return 240
    }

    private struct PasteboardSnapshot {
        let hadOriginalItems: Bool
        let fullyPreserved: Bool
        let items: [[(NSPasteboard.PasteboardType, Data)]]
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> PasteboardSnapshot {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else {
            return PasteboardSnapshot(hadOriginalItems: false, fullyPreserved: true, items: [])
        }
        var captured: [[(NSPasteboard.PasteboardType, Data)]] = []
        var allItemsFullyPreserved = true

        for item in items {
            if item.types.contains(where: { Self.unmaterializableFilePromiseTypes.contains($0.rawValue) }) {
                allItemsFullyPreserved = false
                continue
            }
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    pairs.append((type, data))
                } else {
                    allItemsFullyPreserved = false
                }
            }
            if pairs.isEmpty {
                allItemsFullyPreserved = false
            } else {
                captured.append(pairs)
            }
        }
        return PasteboardSnapshot(
            hadOriginalItems: true,
            fullyPreserved: allItemsFullyPreserved,
            items: captured
        )
    }

    @discardableResult
    @MainActor
    private func restoreOrClearPasteboard(
        _ pasteboard: NSPasteboard,
        snapshot: PasteboardSnapshot,
        expectedChangeCount: Int
    ) async -> Bool {
        var currentExpected = expectedChangeCount
        guard pasteboard.changeCount == currentExpected else { return false }

        if !snapshot.hadOriginalItems {
            pasteboard.clearContents()
            return true
        }
        guard !snapshot.items.isEmpty else { return false }
        for attempt in 0..<2 {
            guard pasteboard.changeCount == currentExpected else { return false }
            pasteboard.clearContents()
            currentExpected = pasteboard.changeCount
            let pbItems: [NSPasteboardItem] = snapshot.items.map { pairs in
                let pbItem = NSPasteboardItem()
                for (type, data) in pairs {
                    pbItem.setData(data, forType: type)
                }
                return pbItem
            }
            if pasteboard.writeObjects(pbItems) {
                return true
            }
            currentExpected = pasteboard.changeCount
            if attempt == 0 {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        return false
    }
}
