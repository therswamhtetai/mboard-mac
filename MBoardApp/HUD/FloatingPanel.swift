import AppKit
import SwiftUI

/// Borderless floating panel that never steals focus or becomes key/main,
/// preserving the active text cursor in the user's target application.
public final class FloatingPanel: NSPanel {
    public init(contentRect: NSRect = NSRect(x: 0, y: 0, width: 380, height: 180)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        animationBehavior = .none
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

/// Hosting view allowing first-click button delivery without activating MBoard.
public final class ClickableHostingView<Content: View>: NSHostingView<Content> {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
