import Sing
import SwiftUI

/// Sing on the lyrics page: a round microphone button that, tapped, grows upward into a vertical
/// pill. Dragging the pill sets the mix (top vocals only, bottom beat only, the middle the song
/// as it is); the microphone at the foot collapses it again. Held, the microphone opens Sing's
/// sheet, where the voice model is downloaded and chosen.
struct SingSlider: View {
    @State private var sing = SingRuntime.shared
    @Environment(AppRouter.self) private var router
    @State private var open = false
    @State private var dragStart: Double?

    private let width: CGFloat = 56
    private let tall: CGFloat = 220

    var body: some View {
        let ready = sing.model == .ready
        ZStack(alignment: .bottom) {
            // The track and, over it, the share set: it fills up from the foot.
            RoundedRectangle(cornerRadius: width / 2, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.white.opacity(0.94))
                        .frame(height: open ? tall * sing.level : 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: width / 2, style: .continuous))
                .opacity(open ? 1 : 0)
            microphone(ready: ready)
        }
        .frame(width: width, height: open ? tall : width)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: width / 2, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: width / 2, style: .continuous))
        .gesture(open ? drag : nil)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: open)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
    }

    private func microphone(ready: Bool) -> some View {
        let filled = open && sing.level > (24 / tall)
        return ZStack {
            Image(systemName: "mic.fill").font(.system(size: 20, weight: .medium))
            Image(systemName: "sparkle").font(.system(size: 9, weight: .bold)).offset(x: -13, y: -11)
            Image(systemName: "sparkle").font(.system(size: 8, weight: .bold)).offset(x: 12, y: 12)
        }
        .foregroundStyle(filled ? Color.black.opacity(0.75) : Color.white.opacity(sing.enabled ? 1 : 0.7))
        .frame(width: width, height: width)
        .contentShape(Circle())
        .onTapGesture {
            guard ready else { return router.present(.sing) }
            if !open { sing.enabled = true }
            open.toggle()
        }
        .onLongPressGesture { router.present(.sing) }
        .accessibilityLabel("Sing")
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let start = dragStart ?? sing.level
                dragStart = start
                sing.level = min(1, max(0, start - value.translation.height / tall))
                if !sing.enabled { sing.enabled = true }
            }
            .onEnded { _ in dragStart = nil }
    }
}
