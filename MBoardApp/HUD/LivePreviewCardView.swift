import MBoardCore
import SwiftUI

struct LivePreviewCardView: View {
    let committedText: String
    let interimText: String
    let isEnhancing: Bool
    let isBurmeseOnlyEngine: Bool
    let reduceMotion: Bool

    @State private var shimmerPhase: CGFloat = -0.8
    @State private var isScrolledFromTop = false

    private let viewportHeight: CGFloat = 78

    private var hasText: Bool {
        !committedText.isEmpty || !interimText.isEmpty
    }

    var body: some View {
        if hasText {
            VStack(alignment: .leading, spacing: 4) {
                if isBurmeseOnlyEngine {
                    Text("Burmese preview")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(MBoardTheme.secondaryInk)
                }

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            previewAttributedText
                                .font(.system(size: 13.5, weight: .regular))
                                .lineSpacing(8) // ~24 pt Myanmar-safe line height
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 2)
                                .padding(.bottom, 2)
                            Color.clear
                                .frame(height: 1)
                                .id("preview-bottom")
                        }
                    }
                    .frame(maxHeight: viewportHeight)
                    .onScrollGeometryChange(for: Bool.self) { geo in
                        geo.contentOffset.y > geo.contentInsets.top + 2
                    } action: { _, scrolled in
                        isScrolledFromTop = scrolled
                    }
                    .mask(
                        VStack(spacing: 0) {
                            if isScrolledFromTop {
                                LinearGradient(
                                    colors: [.clear, .black],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: 10)
                            }
                            Rectangle().fill(.black)
                        }
                    )
                    .onChange(of: committedText) { _, _ in
                        scrollToBottom(proxy: proxy)
                    }
                    .onChange(of: interimText) { _, _ in
                        scrollToBottom(proxy: proxy)
                    }
                    .onAppear {
                        scrollToBottom(proxy: proxy)
                    }
                }
            }
            .padding(12)
            .frame(width: 320)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(MBoardTheme.card.opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
            )
            .overlay {
                if isEnhancing && !reduceMotion {
                    shimmerOverlay
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var previewAttributedText: Text {
        let committed = Text(committedText).foregroundColor(MBoardTheme.primaryInk)
        if interimText.isEmpty {
            return committed
        }
        let separator = committedText.isEmpty ? "" : " "
        let interim = Text(separator + interimText).foregroundColor(MBoardTheme.secondaryInk)
        return committed + interim
    }

    private var shimmerOverlay: some View {
        GeometryReader { geo in
            LinearGradient(
                colors: [
                    .clear,
                    MBoardTheme.primaryInk.opacity(0.08),
                    .clear,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: geo.size.width * 0.42)
            .offset(x: shimmerPhase * geo.size.width)
            .onAppear {
                shimmerPhase = -0.5
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                    shimmerPhase = 1.15
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo("preview-bottom", anchor: .bottom)
        } else {
            withAnimation(.easeOut(duration: 0.14)) {
                proxy.scrollTo("preview-bottom", anchor: .bottom)
            }
        }
    }
}
