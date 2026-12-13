import MBoardCore
import SwiftUI

struct WaveformBarsView: View {
    let levels: [Float]
    let isListening: Bool
    var reduceMotion: Bool = false

    private let barWidth: CGFloat = 3
    private let barSpacing: CGFloat = 3
    private let minHeight: CGFloat = 4
    private let maxHeight: CGFloat = 22

    var body: some View {
        Canvas { context, size in
            let count = max(1, levels.count)
            let totalWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * barSpacing
            let startX = (size.width - totalWidth) / 2
            let midY = size.height / 2

            for index in 0..<count {
                let raw = index < levels.count ? CGFloat(levels[index]) : 0
                let clamped = min(1, max(0, raw))
                let height: CGFloat
                if !isListening {
                    height = minHeight
                } else if reduceMotion {
                    let center = CGFloat(count - 1) / 2.0
                    let dist = abs(CGFloat(index) - center) / max(1, center)
                    height = minHeight + (maxHeight - minHeight) * (0.28 + 0.50 * (1 - dist * dist))
                } else {
                    height = minHeight + (maxHeight - minHeight) * clamped
                }
                let x = startX + CGFloat(index) * (barWidth + barSpacing)
                let rect = CGRect(
                    x: x,
                    y: midY - height / 2,
                    width: barWidth,
                    height: height
                )
                let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                let opacity = isListening ? (0.48 + 0.52 * clamped) : 0.35
                context.fill(path, with: .color(Color.white.opacity(opacity)))
            }
        }
        .frame(
            width: CGFloat(SpeechCapture.barCount) * barWidth + CGFloat(SpeechCapture.barCount - 1) * barSpacing,
            height: 24
        )
        .accessibilityLabel("Audio level waveform")
    }
}
