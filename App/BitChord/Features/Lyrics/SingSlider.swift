import Sing
import SwiftUI

/// Sing on the lyrics page: a small round microphone, the size of the translate disc beneath it,
/// that grows upward into a slim vertical pill when tapped. Dragging the pill sets the mix (top
/// the vocals only, bottom the beat only, the middle the song as it is); the microphone at its
/// foot folds it back. Held, the microphone opens Sing's sheet, where the voice model is chosen.
struct SingSlider: View {
    /// The tap area of the disc this sits above, so the two line up on their centres.
    var discSize: CGFloat = 44

    @State private var sing = SingRuntime.shared
    @Environment(AppRouter.self) private var router
    @State private var open = false
    @State private var dragStart: Double?

    private let closed: CGFloat = 34
    private let opened: CGFloat = 40
    private let tall: CGFloat = 170
    private let spring = Animation.spring(response: 0.4, dampingFraction: 0.78)

    var body: some View {
        let ready = sing.model == .ready
        let width = open ? opened : closed
        let height = open ? tall : closed
        ZStack(alignment: .bottom) {
            Capsule().fill(.white.opacity(open ? 0.16 : 0.18))
            // A straight edge: the pill's own shape clips the ends.
            Rectangle()
                .fill(Color.white.opacity(0.94))
                .frame(height: open ? tall * sing.level : 0)
                .opacity(open ? 1 : 0)
            microphone(ready: ready)
                .frame(width: width, height: closed)
        }
        .frame(width: width, height: height)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .highPriorityGesture(open ? drag : nil)
        .padding(.trailing, (discSize - width) / 2)
        // The change is animated by the tap's own transaction and by this, in case the lyrics page
        // has switched its own animations off.
        .animation(spring, value: open)
        .transaction { transaction in
            if transaction.animation == nil, !transaction.disablesAnimations { transaction.animation = nil }
        }
        .environment(\.colorScheme, .dark)
    }

    private func microphone(ready: Bool) -> some View {
        let covered = open && tall * sing.level > closed * 0.8
        return ZStack {
            Image(systemName: "mic.fill").font(.system(size: 14, weight: .medium))
            Image(systemName: "sparkle").font(.system(size: 6, weight: .bold)).offset(x: -8, y: -7)
            Image(systemName: "sparkle").font(.system(size: 5, weight: .bold)).offset(x: 7, y: 8)
        }
        .foregroundStyle(covered ? Color.black.opacity(0.75) : Color.white.opacity(sing.enabled ? 1 : 0.78))
        .frame(width: closed, height: closed)
        .contentShape(Circle())
        .onTapGesture {
            guard ready else { return router.present(.sing) }
            withAnimation(spring) {
                if !open { sing.enabled = true }
                open.toggle()
            }
        }
        .onLongPressGesture { router.present(.sing) }
        .accessibilityLabel("Sing")
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                let start = dragStart ?? sing.level
                dragStart = start
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    sing.level = min(1, max(0, start - value.translation.height / (tall - closed)))
                    if !sing.enabled { sing.enabled = true }
                }
            }
            .onEnded { _ in dragStart = nil }
    }
}
