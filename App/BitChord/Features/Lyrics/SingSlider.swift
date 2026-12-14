import Sing
import SwiftUI

/// Sing on the lyrics page: a small round microphone, the size of the translate disc beneath it,
/// that springs upward into a slim vertical pill when tapped. Dragging the pill sets the mix (top
/// the vocals only, bottom the beat only, the middle the song as it is). Tapping the microphone
/// again turns Sing off and folds the pill; so does letting go of the slider on its middle mark,
/// which the slider snaps to when it is near. Held, the microphone opens Sing's sheet.
///
/// The motion is drawn from the clock rather than from SwiftUI's transactions, so nothing above
/// this view on the lyrics page can switch it off.
struct SingSlider: View {
    /// The tap area of the disc this sits above, so the two line up on their centres.
    var discSize: CGFloat = 44

    @ObservedObject private var sing = SingRuntime.shared
    @Environment(AppRouter.self) private var router

    // Motion: where the pill was when it last changed course, where it is going, and when.
    @State private var target: Bool = SingRuntime.shared.enabled
    @State private var origin: CGFloat = SingRuntime.shared.enabled ? 1 : 0
    @State private var startedAt = Date.distantPast
    @State private var animating = false

    // Drag.
    @State private var dragStart: Double?
    @State private var snapped = false
    @State private var leftMiddle = false
    @State private var glowing = false

    private let closed: CGFloat = 34
    private let opened: CGFloat = 40
    private let tall: CGFloat = 170
    /// Within this much of the middle the slider holds the middle.
    private let snapZone = 0.04

    var body: some View {
        let ready = sing.model == .ready
        TimelineView(.animation(minimumInterval: nil, paused: !animating)) { context in
            pill(progress: progress(at: context.date), ready: ready)
        }
        .onChange(of: sing.enabled) { _, enabled in
            if enabled != target { move(to: enabled) }
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Drawing

    private func pill(progress p: CGFloat, ready: Bool) -> some View {
        let width = closed + (opened - closed) * p
        let height = closed + (tall - closed) * p
        let fillHeight = height * sing.level
        let covered = p > 0.5 && fillHeight > closed * 0.8
        return ZStack(alignment: .bottom) {
            Capsule().fill(.white.opacity(0.18))
            // A straight edge: the pill's own shape clips the ends.
            Rectangle()
                .fill(Color.white.opacity(0.94))
                .frame(height: fillHeight)
                .opacity(min(1, p * 1.5))
            // The middle mark, where the song is as it is.
            Capsule()
                .fill(covered || sing.level > 0.5 ? Color.black.opacity(0.35) : Color.white.opacity(0.55))
                .frame(width: 10, height: 2)
                .position(x: width / 2, y: height * 0.5)
                .opacity(max(0, p * 2 - 1) * (snapped ? 1 : 0.6))
            microphone(progress: p, covered: covered, ready: ready)
                .frame(width: width, height: closed)
        }
        .frame(width: width, height: height)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .scaleEffect(snapped ? 1.03 : 1, anchor: .bottom)
        .highPriorityGesture(target ? drag : nil)
        .padding(.trailing, (discSize - width) / 2)
    }

    private func microphone(progress p: CGFloat, covered: Bool, ready: Bool) -> some View {
        // A small lift as it opens and a settle as it closes.
        let pop = 1 + 0.12 * sin(p * .pi)
        return ZStack {
            Image(systemName: "mic.fill").font(.system(size: 14, weight: .medium))
            Image(systemName: "sparkle").font(.system(size: 6, weight: .bold)).offset(x: -8, y: -7)
                .opacity(1 - 0.5 * p)
            Image(systemName: "sparkle").font(.system(size: 5, weight: .bold)).offset(x: 7, y: 8)
                .opacity(1 - 0.5 * p)
        }
        .scaleEffect(pop * (glowing ? 1.18 : 1))
        .shadow(color: .white.opacity(glowing ? 0.9 : 0), radius: glowing ? 9 : 0)
        .onChange(of: sing.readyPulse) { _, _ in
            glowing = true
            Task { try? await Task.sleep(for: .milliseconds(900)); glowing = false }
        }
        .foregroundStyle(covered ? Color.black.opacity(0.75) : Color.white.opacity(sing.enabled ? 1 : 0.78))
        .frame(width: closed, height: closed)
        .contentShape(Circle())
        .onTapGesture { tapped(ready: ready) }
        .onLongPressGesture { router.present(.sing) }
        .accessibilityLabel("Sing")
    }

    // MARK: - Motion

    /// The pill's openness, 0 closed to 1 open, from a damped spring that starts from wherever the
    /// last move left it, so a second tap mid-flight turns smoothly round.
    private func progress(at date: Date) -> CGFloat {
        let goal: CGFloat = target ? 1 : 0
        guard animating else { return goal }
        let t = date.timeIntervalSince(startedAt)
        if t >= 1.0 { return goal }
        return origin + (goal - origin) * CGFloat(Self.spring(t))
    }

    /// 0 → 1 over about 0.45 s, a little under-damped so it settles with a breath of overshoot.
    private static func spring(_ t: Double) -> Double {
        guard t > 0 else { return 0 }
        let omega = 2 * Double.pi / 0.42, zeta = 0.8
        let damped = omega * (1 - zeta * zeta).squareRoot()
        return 1 - exp(-zeta * omega * t) * (cos(damped * t) + (zeta * omega / damped) * sin(damped * t))
    }

    private func move(to open: Bool) {
        let now = Date()
        origin = progress(at: now)
        target = open
        startedAt = now
        animating = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.05))
            if Date().timeIntervalSince(startedAt) >= 1.0 { animating = false }
        }
    }

    private func tapped(ready: Bool) {
        guard ready else { return router.present(.sing) }
        Haptics.shared.play(target ? .toggleOff : .toggleOn)
        if target {
            sing.enabled = false
            move(to: false)
        } else {
            sing.enabled = true
            move(to: true)
        }
    }

    // MARK: - Dragging

    /// The finger's height on the pill is the level: the fill's top edge follows it exactly.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .local)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = sing.level
                    leftMiddle = abs(sing.level - 0.5) > snapZone
                }
                let raw = min(1, max(0, 1 - Double(value.location.y / tall)))
                let near = abs(raw - 0.5) < snapZone
                if !near { leftMiddle = true }
                if near != snapped {
                    snapped = near
                    if near { Haptics.shared.play(.select) }
                }
                sing.level = near ? 0.5 : raw
                if !sing.enabled { sing.enabled = true }
            }
            .onEnded { _ in
                let atMiddle = snapped
                dragStart = nil
                snapped = false
                // Let go on the middle mark, after leaving it: Sing is off.
                if atMiddle, leftMiddle {
                    Haptics.shared.play(.toggleOff)
                    sing.enabled = false
                    move(to: false)
                }
            }
    }
}
