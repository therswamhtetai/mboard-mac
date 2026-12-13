import AppKit
import SwiftUI

@MainActor
public final class OnboardingScratchpadController: NSObject, ObservableObject, NSTextViewDelegate {
    @Published public private(set) var currentText: String = ""
    @Published public private(set) var hasDictatedInsertion: Bool = false

    public private(set) weak var textView: NSTextView?

    public func attach(textView: NSTextView) {
        self.textView = textView
        textView.delegate = self
        if currentText != textView.string {
            currentText = textView.string
        }
    }

    public func focusEditor() {
        guard let textView else { return }
        textView.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        textView.window?.makeFirstResponder(textView)
    }

    public var isReadyForAutomaticInsertion: Bool {
        guard let tv = textView, let win = tv.window else { return false }
        guard win.isVisible && win.isKeyWindow else { return false }
        return !tv.hasMarkedText()
    }

    /// Inserts dictated text directly via NSTextView's native editing pipeline (preserving Undo, selection, and Burmese script).
    /// Returns true ONLY when the view actually mutated its text buffer.
    @discardableResult
    public func insertDictatedText(_ text: String, requireKeyWindow: Bool = true) -> Bool {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let tv = textView else { return false }
        if requireKeyWindow {
            guard let win = tv.window, win.isVisible, win.isKeyWindow else { return false }
        }
        guard !tv.hasMarkedText() else { return false }

        let existing = tv.string as NSString
        var insertionRange = tv.selectedRange()
        if insertionRange.location == NSNotFound || insertionRange.location > existing.length {
            insertionRange = NSRange(location: existing.length, length: 0)
        } else if insertionRange.location + insertionRange.length > existing.length {
            insertionRange.length = existing.length - insertionRange.location
        }

        // Insert a clean separating space when appending directly after non-whitespace characters.
        var payload = cleaned
        if insertionRange.location > 0 {
            let prevRange = NSRange(location: insertionRange.location - 1, length: 1)
            let prevChar = existing.substring(with: prevRange)
            if !prevChar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                payload = " " + payload
            }
        }

        let before = tv.string
        guard tv.shouldChangeText(in: insertionRange, replacementString: payload),
              let storage = tv.textStorage
        else {
            return false
        }

        storage.replaceCharacters(in: insertionRange, with: payload)
        tv.didChangeText()

        let nextCaret = insertionRange.location + (payload as NSString).length
        tv.setSelectedRange(NSRange(location: nextCaret, length: 0))
        tv.scrollRangeToVisible(NSRange(location: nextCaret, length: 0))

        let after = tv.string
        currentText = after
        guard after != before else { return false }
        hasDictatedInsertion = true
        return true
    }

    public func clear() {
        hasDictatedInsertion = false
        guard let tv = textView else {
            currentText = ""
            return
        }
        let full = NSRange(location: 0, length: (tv.string as NSString).length)
        if tv.shouldChangeText(in: full, replacementString: "") {
            tv.textStorage?.replaceCharacters(in: full, with: "")
            tv.didChangeText()
        }
        currentText = tv.string
    }

    public func textDidChange(_ notification: Notification) {
        if let tv = textView {
            currentText = tv.string
        }
    }
}

struct OnboardingScratchpadView: NSViewRepresentable {
    @ObservedObject var controller: OnboardingScratchpadController
    var placeholder: String = "Click here and press your shortcut or Start Dictation below…"

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let tv = NSTextView()
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.usesFindBar = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 10, height: 10)
        tv.font = .systemFont(ofSize: 14.5, weight: .regular)
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true

        let pStyle = NSMutableParagraphStyle()
        pStyle.lineSpacing = 6
        tv.defaultParagraphStyle = pStyle
        tv.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 14.5, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: pStyle,
        ]

        scroll.documentView = tv
        controller.attach(textView: tv)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        if let tv = nsView.documentView as? NSTextView, controller.textView !== tv {
            controller.attach(textView: tv)
        }
    }
}
