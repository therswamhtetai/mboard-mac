import AppKit
import MBoardCore
import XCTest
@testable import MBoard

@MainActor
final class AutoPasterTests: XCTestCase {
    private func makeIsolatedPasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.mboard.test.\(UUID().uuidString)"))
    }

    func testAutoPasteSavesAndRestoresPriorClipboardAndPostsCommandV() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setString("previous-clipboard-item", forType: .string)

        final class Counter: @unchecked Sendable {
            var count = 0
        }
        let posted = Counter()
        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { pid in
                XCTAssertEqual(pid, 42)
                posted.count += 1
                XCTAssertEqual(pb.string(forType: .string), "hello မင်္ဂလာပါ")
                return true
            },
            customRestoreDelayMs: 20
        )

        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "hello မင်္ဂလာပါ",
            initialFocus: focus,
            focusValidation: { .verified },
            beforePasteSnapshot: { "before" },
            didValueChangeSince: { _, _ in true },
            settings: AppSettings()
        )

        XCTAssertEqual(outcome, .pasted(appName: "Notes"))
        XCTAssertEqual(posted.count, 1)
        XCTAssertEqual(pb.string(forType: .string), "previous-clipboard-item")
    }

    func testOriginallyEmptyClipboardIsClearedAfterUnconfirmedPasteAndReportsPasteSent() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()

        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in true },
            customRestoreDelayMs: 15
        )
        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "clean paste",
            initialFocus: focus,
            focusValidation: { .verified },
            settings: AppSettings()
        )

        XCTAssertEqual(outcome, .pasteSent(appName: "Notes"))
        XCTAssertNil(pb.string(forType: .string))
    }

    func testUnmaterializableFilePromiseRetainsWithoutClobberingClipboard() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        let promisedItem = NSPasteboardItem()
        promisedItem.setString("promise-meta", forType: NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"))
        pb.writeObjects([promisedItem])

        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in
                XCTFail("Cmd+V must NOT fire when clipboard contains unmaterializable file promise")
                return false
            },
            customRestoreDelayMs: 10
        )

        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "dictated text",
            initialFocus: focus,
            focusValidation: { .verified },
            settings: AppSettings()
        )

        XCTAssertEqual(outcome, .retained(reason: .clipboardProtected))
        XCTAssertNil(pb.string(forType: .string))
    }

    func testFocusChangedUnverifiedSecureAndTerminalMultilineFallBackToCopy() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in
                XCTFail("Cmd+V must NOT fire when safety guards block auto-paste")
                return false
            },
            customRestoreDelayMs: 10
        )

        let normalFocus = FocusSnapshot(processID: 1, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let r1 = await paster.insertText("abc", initialFocus: normalFocus, focusValidation: { .focusChanged }, settings: AppSettings())
        XCTAssertEqual(r1, .copied(reason: .focusChanged))
        XCTAssertEqual(pb.string(forType: .string), "abc")

        let rUnverified = await paster.insertText("xyz", initialFocus: normalFocus, focusValidation: { .unverifiableFocus }, settings: AppSettings())
        XCTAssertEqual(rUnverified, .copied(reason: .unverifiableFocus))

        let secureFocus = FocusSnapshot(processID: 2, bundleIdentifier: "com.apple.Safari", appName: "Safari", isSecureField: true)
        let r2 = await paster.insertText("secret", initialFocus: secureFocus, focusValidation: { .secureField }, settings: AppSettings())
        XCTAssertEqual(r2, .copied(reason: .secureField))

        let termFocus = FocusSnapshot(processID: 3, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", isTerminalApp: true)
        let r3 = await paster.insertText("ls -la\nrm -rf /", initialFocus: termFocus, focusValidation: { .verified }, settings: AppSettings())
        XCTAssertEqual(r3, .copied(reason: .terminalMultiline))
    }

    func testNewerUserCopyDuringDelayIsNotOverwrittenByRestore() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setString("old", forType: .string)

        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in
                pb.clearContents()
                pb.setString("newer-user-copy", forType: .string)
                return true
            },
            customRestoreDelayMs: 20
        )

        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "dictated",
            initialFocus: focus,
            focusValidation: { .verified },
            beforePasteSnapshot: { "a" },
            didValueChangeSince: { _, _ in true },
            settings: AppSettings()
        )
        XCTAssertEqual(outcome, .pasted(appName: "Notes"))
        XCTAssertEqual(pb.string(forType: .string), "newer-user-copy")
    }

    func testUnrelatedFieldChangeReportsPasteSentInsteadOfPasted() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()

        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in true },
            customRestoreDelayMs: 15
        )
        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "expected text",
            initialFocus: focus,
            focusValidation: { .verified },
            beforePasteSnapshot: { "doc" },
            didValueChangeSince: { before, inserted in
                let after = "doc wrong clipboard content"
                return after != before && after.contains(inserted)
            },
            settings: AppSettings()
        )
        XCTAssertEqual(outcome, .pasteSent(appName: "Notes"))
    }

    func testClipboardChangeRightBeforePostingCommandVAbortsWithoutPosting() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("initial-copy", forType: .string)

        final class Counter: @unchecked Sendable { var calls = 0 }
        let calls = Counter()
        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in
                XCTFail("Cmd+V must NOT fire when clipboard mutated during final AX validation")
                return false
            },
            customRestoreDelayMs: 10
        )
        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "dictated",
            initialFocus: focus,
            focusValidation: {
                calls.calls += 1
                // Call #3 happens right after setString(text) and right before eventPoster.
                if calls.calls == 3 {
                    pb.clearContents()
                    pb.setString("user-copy-after-write", forType: .string)
                }
                return .verified
            },
            settings: AppSettings()
        )
        XCTAssertEqual(outcome, .retained(reason: .clipboardProtected))
        XCTAssertEqual(pb.string(forType: .string), "user-copy-after-write")
    }

    func testConcurrentClipboardChangeDuringFocusRecheckRetainsWithoutOverwriting() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("initial-copy", forType: .string)

        final class Counter: @unchecked Sendable { var calls = 0 }
        let calls = Counter()
        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in
                XCTFail("Cmd+V must NOT fire when clipboard raced")
                return false
            },
            customRestoreDelayMs: 10
        )
        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "dictated",
            initialFocus: focus,
            focusValidation: {
                calls.calls += 1
                if calls.calls == 2 {
                    pb.clearContents()
                    pb.setString("raced-user-copy", forType: .string)
                }
                return .verified
            },
            settings: AppSettings()
        )
        XCTAssertEqual(outcome, .retained(reason: .clipboardProtected))
        XCTAssertEqual(pb.string(forType: .string), "raced-user-copy")
    }

    func testFocusChangePlusConcurrentClipboardChangeDuringPreWriteRetainsNewerCopy() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("initial", forType: .string)

        final class Counter: @unchecked Sendable { var calls = 0 }
        let calls = Counter()
        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in
                XCTFail("Cmd+V must NOT fire when focus changed and clipboard raced")
                return false
            },
            customRestoreDelayMs: 10
        )
        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "dictated",
            initialFocus: focus,
            focusValidation: {
                calls.calls += 1
                if calls.calls == 2 {
                    pb.clearContents()
                    pb.setString("newer-user-copy", forType: .string)
                    return .focusChanged
                }
                return .verified
            },
            settings: AppSettings()
        )
        XCTAssertEqual(outcome, .retained(reason: .clipboardProtected))
        XCTAssertEqual(pb.string(forType: .string), "newer-user-copy")
    }

    func testFocusAndClipboardChangeDuringFinalCheckPrioritizesClipboardProtected() async {
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("initial", forType: .string)

        final class Counter: @unchecked Sendable { var calls = 0 }
        let calls = Counter()
        let paster = AutoPaster(
            pasteboardProvider: { pb },
            accessibilityChecker: { true },
            eventPoster: { _ in
                XCTFail("Cmd+V must NOT fire")
                return false
            },
            customRestoreDelayMs: 10
        )
        let focus = FocusSnapshot(processID: 42, bundleIdentifier: "com.apple.Notes", appName: "Notes")
        let outcome = await paster.insertText(
            "dictated",
            initialFocus: focus,
            focusValidation: {
                calls.calls += 1
                if calls.calls == 3 {
                    pb.clearContents()
                    pb.setString("raced-user-copy", forType: .string)
                    return .focusChanged
                }
                return .verified
            },
            settings: AppSettings()
        )
        XCTAssertEqual(outcome, .retained(reason: .clipboardProtected))
        XCTAssertEqual(pb.string(forType: .string), "raced-user-copy")
    }
}
