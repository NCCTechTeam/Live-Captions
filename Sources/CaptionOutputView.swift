import SwiftUI

/// The keyable caption output. Capture this window in OBS (macOS Screen Capture → Window),
/// or drag it to a second display that feeds your switcher, then key out the background.
struct CaptionOutputView: View {
    @EnvironmentObject var engine: CaptionEngine
    @ObservedObject var display: CaptionDisplay

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.height / 720
            ZStack(alignment: .bottom) {
                engine.style.key.color

                if !engine.captionsHidden && !display.lines.isEmpty {
                    VStack(alignment: .leading, spacing: 6 * scale) {
                        ForEach(Array(display.lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .font(.system(size: engine.style.fontSize * scale, weight: .semibold))
                    .foregroundStyle(engine.style.textColor)
                    .padding(.horizontal, 28 * scale)
                    .padding(.vertical, 14 * scale)
                    .background(
                        engine.style.boxColor.opacity(engine.style.boxOpacity),
                        in: RoundedRectangle(cornerRadius: 10 * scale))
                    .padding(.bottom, geo.size.height * engine.style.bottomMargin)
                    .animation(.easeOut(duration: 0.15), value: display.lines)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .frame(minWidth: 480, minHeight: 270)
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
    }
}
