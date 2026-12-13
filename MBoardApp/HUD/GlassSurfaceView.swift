import AppKit
import SwiftUI

@MainActor
final class AccessibilityDisplayObserver: ObservableObject {
    @Published var reduceTransparency: Bool
    @Published var reduceMotion: Bool

    private nonisolated(unsafe) var token: NSObjectProtocol?

    init() {
        self.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        self.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        self.token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                self.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
    }

    deinit {
        if let token {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }
}

struct GlassSurfaceView<Content: View>: View {
    let cornerRadius: CGFloat
    let tintColor: NSColor?
    let interactive: Bool
    let content: Content

    @StateObject private var a11y = AccessibilityDisplayObserver()

    init(
        cornerRadius: CGFloat,
        tintColor: NSColor? = nil,
        interactive: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor
        self.interactive = interactive
        self.content = content()
    }

    var body: some View {
        if a11y.reduceTransparency {
            content
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.95))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                )
        } else {
            NativeGlassBridge(
                cornerRadius: cornerRadius,
                tintColor: tintColor,
                interactive: interactive,
                content: content
            )
        }
    }
}

private struct NativeGlassBridge<Content: View>: NSViewRepresentable {
    let cornerRadius: CGFloat
    let tintColor: NSColor?
    let interactive: Bool
    let content: Content

    func makeNSView(context: Context) -> NSView {
        let colorScheme = context.environment.colorScheme
        let targetAppearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        let wrappedContent = AnyView(content.environment(\.colorScheme, colorScheme))

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.appearance = targetAppearance
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = tintColor
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = interactive
            }
            let hosting = ClickableHostingView(rootView: wrappedContent)
            hosting.appearance = targetAppearance
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            glass.contentView = hosting
            context.coordinator.hostingView = hosting
            return glass
        } else {
            let effect = NSVisualEffectView()
            effect.appearance = targetAppearance
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            let hosting = ClickableHostingView(rootView: wrappedContent)
            hosting.appearance = targetAppearance
            hosting.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: effect.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
            context.coordinator.hostingView = hosting
            return effect
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let colorScheme = context.environment.colorScheme
        let targetAppearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        let wrappedContent = AnyView(content.environment(\.colorScheme, colorScheme))

        nsView.appearance = targetAppearance
        context.coordinator.hostingView?.appearance = targetAppearance
        context.coordinator.hostingView?.rootView = wrappedContent
        if #available(macOS 26.0, *), let glass = nsView as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
            glass.tintColor = tintColor
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = interactive
            }
        } else if let effect = nsView as? NSVisualEffectView {
            effect.layer?.cornerRadius = cornerRadius
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var hostingView: ClickableHostingView<AnyView>?
    }
}
