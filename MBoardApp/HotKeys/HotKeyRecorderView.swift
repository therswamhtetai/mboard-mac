import AppKit
import Carbon
import MBoardCore
import SwiftUI

struct HotKeyRecorderView: View {
    @Binding var binding: HotKeyBinding
    let registrationError: String?

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var validationWarning: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 8) {
                if isRecording {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(MBoardTheme.primaryInk)
                            .frame(width: 6, height: 6)
                        Text("Press shortcut… (Esc to cancel)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MBoardTheme.primaryInk)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MBoardTheme.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MBoardTheme.primaryInk, lineWidth: 1.25)
                    )
                    .onTapGesture {
                        stopRecording()
                    }
                } else {
                    HStack(spacing: 4) {
                        ForEach(binding.displayTokens, id: \.self) { token in
                            KeyCapView(label: token)
                        }
                    }

                    Button("Change") {
                        startRecording()
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                }

                if binding != .defaultBinding && !isRecording {
                    Button("Reset") {
                        binding = .defaultBinding
                        validationWarning = nil
                    }
                    .buttonStyle(NotionSecondaryButtonStyle(compact: true))
                }
            }

            if let warning = validationWarning ?? registrationError ?? binding.potentialSystemConflict {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(warning)
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(registrationError != nil ? MBoardTheme.destructiveInk : MBoardTheme.secondaryInk)
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        validationWarning = nil
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !flags.isEmpty else {
                validationWarning = "Include at least one modifier key (⌘, ⌥, ⌃, or ⇧)."
                return nil
            }
            let carbonMods = Self.carbonModifiers(from: flags)
            let label = Self.keyLabel(for: event)
            binding = HotKeyBinding(
                keyCode: UInt32(event.keyCode),
                carbonModifiers: carbonMods,
                keyLabel: label
            )
            validationWarning = nil
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }

    private static func keyLabel(for event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case 49: return "Space"
        case 36: return "Return"
        case 48: return "Tab"
        case 51: return "Delete"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        default:
            let chars = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return chars.isEmpty ? "Key \(event.keyCode)" : chars.uppercased()
        }
    }
}

struct KeyCapView: View {
    let label: String
    var translucent: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let ink = translucent
            ? (isDark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.08, blue: 0.08))
            : MBoardTheme.primaryInk
        let fill = translucent
            ? (isDark ? Color.white.opacity(0.085) : Color.black.opacity(0.055))
            : MBoardTheme.cardSubtle
        let border = translucent
            ? (isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.10))
            : MBoardTheme.hairline

        Text(label)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(ink)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            )
    }
}
