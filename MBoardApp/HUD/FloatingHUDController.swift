import AppKit
import Combine
import MBoardCore
import SwiftUI

@MainActor
public final class FloatingHUDController {
    private let coordinator: DictationCoordinator
    private let panel: FloatingPanel
    private let hostingView: ClickableHostingView<DictationPillView>
    private var cancellables = Set<AnyCancellable>()
    private var dragOriginBottomCenter: NSPoint?

    private var currentPanelSize: NSSize = NSSize(width: 76, height: 28)

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
        let initialSize = NSSize(width: 76, height: 28)
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: initialSize))
        self.panel = panel

        let placeholder = DictationPillView(
            coordinator: coordinator,
            onDragChanged: { _ in },
            onDragEnded: {}
        )
        let hosting = ClickableHostingView(rootView: placeholder)
        hosting.frame = NSRect(origin: .zero, size: initialSize)
        self.hostingView = hosting
        panel.contentView = hosting

        hosting.rootView = DictationPillView(
            coordinator: coordinator,
            onDragChanged: { [weak self] translation in
                self?.handleDrag(translation)
            },
            onDragEnded: { [weak self] in
                self?.finishDrag()
            }
        )

        Publishers.CombineLatest4(
            coordinator.$phase,
            coordinator.$settings,
            coordinator.$committedPreview,
            coordinator.$interimPreview
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] phase, settings, committed, interim in
            let hasPreview = (phase.isRecording) && (!committed.isEmpty || !interim.isEmpty)
            let presentation = HUDPresentation.resolve(
                phase: phase,
                showIdleIndicator: settings.showIdleIndicator,
                hasPreviewText: hasPreview
            )
            self?.applyPresentation(presentation)
        }
        .store(in: &cancellables)
    }

    private func applyPresentation(_ presentation: HUDPresentation) {
        guard presentation.shouldShowPanel else {
            panel.orderOut(nil)
            return
        }

        let desiredSize = presentation.panelSize
        let sizeChanged = abs(desiredSize.width - currentPanelSize.width) > 0.5
            || abs(desiredSize.height - currentPanelSize.height) > 0.5
        currentPanelSize = desiredSize

        if !panel.isVisible {
            positionOnActiveDisplay(size: desiredSize)
            panel.orderFrontRegardless()
        } else if sizeChanged && dragOriginBottomCenter == nil {
            repositionPreservingAnchor(size: desiredSize)
        }
    }

    public func positionOnActiveDisplay(size: NSSize? = nil) {
        let targetScreen = activeScreen()
        let panelSize = size ?? currentPanelSize
        applyAnchoredFrame(on: targetScreen, size: panelSize)
    }

    private func repositionPreservingAnchor(size: NSSize) {
        let targetScreen = panel.screen ?? activeScreen()
        applyAnchoredFrame(on: targetScreen, size: size)
    }

    private func applyAnchoredFrame(on screen: NSScreen, size: NSSize) {
        let visible = screen.visibleFrame
        let displayKey = displayIdentifier(for: screen)
        let anchor = coordinator.settings.displayAnchors[displayKey] ?? DisplayAnchor()

        let x = visible.midX - (size.width / 2) + CGFloat(anchor.xOffsetFromCenter)
        let y = visible.minY + CGFloat(anchor.bottomInset)
        let clampedX = min(max(visible.minX + 8, x), visible.maxX - size.width - 8)
        let clampedY = min(max(visible.minY + 6, y), visible.maxY - size.height - 8)

        panel.setFrame(NSRect(x: clampedX, y: clampedY, width: size.width, height: size.height), display: true)
        hostingView.frame = NSRect(origin: .zero, size: size)
    }

    private func handleDrag(_ translation: CGSize) {
        if dragOriginBottomCenter == nil {
            dragOriginBottomCenter = NSPoint(x: panel.frame.midX, y: panel.frame.minY)
        }
        guard let origin = dragOriginBottomCenter else { return }
        let screen = activeScreen()
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let nextX = min(max(visible.minX + 8, origin.x - size.width / 2 + translation.width), visible.maxX - size.width - 8)
        let nextY = min(max(visible.minY + 6, origin.y - translation.height), visible.maxY - size.height - 8)
        panel.setFrameOrigin(NSPoint(x: nextX, y: nextY))
    }

    private func finishDrag() {
        guard dragOriginBottomCenter != nil else { return }
        dragOriginBottomCenter = nil
        let screen = panel.screen ?? activeScreen()
        let visible = screen.visibleFrame
        let displayKey = displayIdentifier(for: screen)
        let xOffset = Double(panel.frame.midX - visible.midX)
        let bottomInset = Double(panel.frame.minY - visible.minY)
        coordinator.settings.displayAnchors[displayKey] = DisplayAnchor(
            xOffsetFromCenter: xOffset,
            bottomInset: max(6, bottomInset)
        )
    }

    private func activeScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    private func displayIdentifier(for screen: NSScreen) -> String {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return String(num.uint32Value)
        }
        return "default"
    }
}

private extension DictationPhase {
    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }
}
