import BitChordCore
import PlaybackQueue
import SwiftUI

/// The player in a landscape window — a phone on its side, or a tablet (ports
/// ui/player/LandscapePlayer.kt).
///
/// Two columns of equal width. The left one is the same in every state: the artwork, filling the
/// column edge to edge and blending into the row under it, then the lyrics / output / queue row —
/// the controls for which of three things the right column shows. The right one is that thing: the
/// credits and transport, the lyrics, or the queue, turned like a page. Nothing is drawn twice and
/// nothing moves between columns. The whole screen stands on one blurred copy of the cover: the
/// artwork's own blended foot is the only other edge here.
struct LandscapePlayer: View {
    let song: Song
    let model: NowPlayingModel
    let size: CGSize

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.layoutDirection) private var layoutDirection
    /// True while the player's drag is alive. SwiftUI resets it even when the system cancels the
    /// drag and `onEnded` never runs.
    @GestureState private var dragging = false
    @GestureState private var swiping = false
    /// The animated cover's own framing, set by a long press on it: drag to move, pinch to zoom,
    /// a tap to finish. Kept per cover (``ArtworkFramingStore``).
    @State private var framing = ArtworkFraming.identity
    @State private var adjusting = false
    @State private var dragBase: ArtworkFraming?
    @State private var zoomBase: ArtworkFraming?
    private let framings = ArtworkFramingStore()
    /// The playing cover's address, nil for a still one, which keeps the full-screen look as it is.
    private var framingID: String? { model.canvas.canvas?.url }

    /// The widest the two columns get between them; lyrics are read down, not across.
    static let maxWidth: CGFloat = 1100

    var body: some View {
        let compact = size.height < NowPlayingLayout.landscapeCompactHeight
        let gutter: CGFloat = compact ? 20 : NowPlayingLayout.gutter
        ZStack(alignment: .top) {
            PlayerArtworkBlurBackdrop(url: PlayerArtworkLoader.url(for: song), palettes: app.palettes)
                .dockFade()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    // Unpadded: the artwork runs to both edges of the column, the way the banner
                    // already does above the portrait deck. Only the row under it keeps the gutter.
                    GeometryReader { geo in
                        sleeve(in: geo.size)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    // Down at the screen's foot, into the margin the row would otherwise leave, so the
                    // cover above it gets that height.
                    VStack(spacing: 0) {
                        Spacer().frame(height: compact ? 2 : 6)
                        PlayerActions(song: song, model: model)
                    }
                    .padding(.horizontal, gutter)
                    .padding(.bottom, compact ? -6 : -16)
                }
                .frame(maxWidth: .infinity)

                ZStack {
                    switch model.panes.pane {
                    case .main:
                        mainPane(compact: compact)
                            .padding(.horizontal, gutter)
                            .transition(.opacity)
                    case .lyrics:
                        LyricsPanel()
                            .padding(.horizontal, NowPlayingLayout.gutter)
                            .transition(.opacity)
                    case .queue:
                        QueuePanel()
                            .padding(.horizontal, NowPlayingLayout.gutter)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .animation(.easeInOut(duration: 0.22), value: model.panes.pane)
            }
            .frame(maxWidth: Self.maxWidth)
            .padding(.top, 24)
            .padding(.bottom, compact ? 8 : 20)
            .dockFade()

            Button {
                router.nowPlaying.close()
            } label: {
                Capsule()
                    .fill(Color.white.opacity(0.7))
                    .frame(width: 38, height: 5)
                    .frame(width: 88, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            .accessibilityLabel(L10n.close)
            .accessibilityIdentifier("nowPlaying.close")
            .dockFade()

            DockEdgeShade()
                .ignoresSafeArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlayPreferenceValue(ArtworkSlotKey.self) { slots in
            artworkOverlay(slots)
        }
        .gesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in
                    let down = value.translation.height > 0 && abs(value.translation.width) < value.translation.height
                    let dock = router.nowPlaying
                    let reach = PlayerDockMotion.reach(value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
                    dock.hold(offset: down ? reach : 0)
                }
                .onEnded { value in
                    if value.translation.height > 120, abs(value.translation.width) < value.translation.height {
                        router.nowPlaying.close(velocity: value.velocity.height)
                    } else {
                        router.nowPlaying.open(velocity: value.velocity.height)
                    }
                }
        )
        .onChange(of: framingID, initial: true) { _, id in
            adjusting = false
            framing = id.map { framings.framing(for: $0) } ?? .identity
        }
        .onChange(of: model.panes.panelOpen) { _, open in
            if open { finishAdjusting() }
        }
        .onChange(of: dragging) { _, now in
            if !now { router.nowPlaying.abandonHold(settlingOpen: true) }
        }
        .onChange(of: swiping) { _, now in
            if !now { withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 } }
        }
    }

    /// The sleeve's place: the whole of this column above the actions row, the same in every
    /// state. The artwork itself is drawn by ``artworkOverlay``: the still cover with the clip
    /// over it, which keeps playing whichever pane is up. With a panel up, tapping it is the way
    /// back. Sideways drags skip, here only: the right column is full of horizontal sliders.
    private func sleeve(in size: CGSize) -> some View {
        let panelOpen = model.panes.panelOpen
        return Color.clear
            .artworkSlot(.landscape)
            .contentShape(Rectangle())
            .onTapGesture {
                if adjusting {
                    finishAdjusting()
                } else if panelOpen {
                    withAnimation(.easeInOut(duration: 0.22)) { model.panes.showMain() }
                }
            }
            .onLongPressGesture(minimumDuration: 0.7) {
                guard framingID != nil, !panelOpen, !adjusting else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.easeOut(duration: 0.2)) { adjusting = true }
            }
            .gesture(skipSwipe, including: adjusting ? .none : .all)
            .gesture(adjustDrag(in: size).simultaneously(with: adjustZoom), including: adjusting ? .all : .none)
            .accessibilityIdentifier("nowPlaying.landscapeArtwork")
    }

    /// Sideways drags skip, here only: the right column is full of horizontal sliders.
    private var skipSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($swiping) { _, state, _ in state = true }
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                model.swipeTranslation = value.translation.width
            }
            .onEnded { value in
                switch PlayerSkipSwipe.outcome(translation: model.swipeTranslation, controlsLocked: player.controlsLocked, rightToLeft: layoutDirection == .rightToLeft) {
                case .next:
                    Haptics.shared.play(.skipNext)
                    player.next()
                case .previous:
                    Haptics.shared.play(.skipPrevious)
                    player.previous()
                case .blocked:
                    player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
                case .none:
                    break
                }
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 }
            }
    }

    private func adjustDrag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard size.width > 0, size.height > 0 else { return }
                let base = dragBase ?? framing
                dragBase = base
                var next = framing
                next.x = base.x + value.translation.width / size.width
                next.y = base.y + value.translation.height / size.height
                framing = next.clamped()
            }
            .onEnded { _ in
                dragBase = nil
                persistFraming()
            }
    }

    private var adjustZoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = zoomBase ?? framing
                zoomBase = base
                var next = framing
                next.zoom = base.zoom * value.magnification
                framing = next.clamped()
            }
            .onEnded { _ in
                zoomBase = nil
                persistFraming()
            }
    }

    /// The instructions and the way back to the cover's own framing, over the column's top.
    private var adjustBar: some View {
        HStack(spacing: 8) {
            Text("Drag to move · Pinch to zoom · Tap to finish")
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.55), in: Capsule())
            Button {
                withAnimation(.easeOut(duration: 0.25)) { framing = .identity }
                persistFraming()
            } label: {
                Text("Reset")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("nowPlaying.landscapeArtworkReset")
        }
        .foregroundStyle(.white)
        .padding(.top, 12)
        .padding(.horizontal, 8)
        .transition(.opacity)
    }

    private func persistFraming() {
        if let id = framingID { framings.save(framing, for: id) }
    }

    private func finishAdjusting() {
        guard adjusting else { return }
        persistFraming()
        withAnimation(.easeOut(duration: 0.2)) { adjusting = false }
    }

    /// The sleeve, once, above the player and outside its fade, and the stats on its foot. Paused,
    /// scrubbing and playing are its three settled poses.
    ///
    /// Drawn as the full-bleed banner (``PlayerHeroBanner``), not the square card: the slot is the
    /// whole column, so a square sleeve centred in it would letterbox. The banner fills it, crops
    /// to cover like the card does, and blends into the actions row under it the same way it
    /// blends into the portrait deck — `dissolves: true` is what buys that gradient foot, on both
    /// the still cover and the clip.
    private func artworkOverlay(_ slots: [ArtworkSlot]) -> some View {
        GeometryReader { proxy in
            if let slot = slots.last(where: { $0.surface == .landscape }) {
                let slotRect = proxy[slot.bounds]
                // The cover, animated or still, runs to the screen's top and left and fades out to the
                // right into the blurred backdrop, so it has no hard edge.
                let animated = true
                let rect = animated ? CGRect(x: 0, y: 0, width: slotRect.maxX, height: slotRect.maxY) : slotRect
                let fadeFrom = max(0, min(1, rect.maxX * 0.72 / max(proxy.size.width, 1)))
                let fadeTo = max(fadeFrom + 0.001, min(1, rect.maxX / max(proxy.size.width, 1)))
                let image = model.artwork.image ?? PlayerArtworkLoader.standIn(for: song)
                let pose = ArtworkPose(
                    scale: PlayerArtworkPose.landscapeScale(isPlaying: player.playWhenReady, scrubbing: model.scrub.scrubbing),
                    offset: CGSize(width: PlayerSkipSwipe.artworkOffset(translation: model.swipeTranslation), height: 0)
                )
                ZStack {
                    PlayerHeroBanner(
                        image: image,
                        canvas: model.canvas.canvas,
                        isPlaying: player.isPlaying,
                        pausedForTransition: router.nowPlaying.isMoving,
                        onCanvasRendered: { model.canvas.rendered = $0 },
                        framing: framing
                    )
                    .docked(open: rect, shape: ArtworkShape(corner: 0, castsShadow: false, dissolves: true), pose: pose)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: player.playWhenReady)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: model.scrub.scrubbing)
                    .mask {
                        if animated {
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: fadeFrom),
                                    .init(color: .clear, location: fadeTo),
                                    .init(color: .clear, location: 1),
                                ],
                                startPoint: .leading, endPoint: .trailing
                            )
                        } else {
                            Color.black
                        }
                    }
                    .allowsHitTesting(false)
                    if settings.showNerdStats && !model.panes.panelOpen {
                        PlayerNerdStatsOverlay(
                            statsLine: PlayerNerdStatsText.line(PlayerQuality.snapshot(player: player)),
                            automixLine: PlayerNerdStatsText.automixLine(smartFadeEnabled: settings.smartFadeEnabled, inParty: model.party.inParty, song: song),
                            lockArt: app.currentCanvas.diagnostic
                        )
                        .frame(width: rect.width, height: rect.height, alignment: .bottom)
                        .scaleEffect(pose.scale)
                        .offset(pose.offset)
                        .position(x: rect.midX, y: rect.midY)
                        .dockStats()
                        .allowsHitTesting(false)
                    }
                    // Over the banner, which would hide them from the sleeve; the bar's Reset takes
                    // touches and the rest of the overlay does not.
                    if adjusting && !model.panes.panelOpen {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(.white.opacity(0.85), lineWidth: 2)
                            .frame(width: max(rect.width - 8, 0), height: max(rect.height - 8, 0))
                            .position(x: rect.midX, y: rect.midY)
                            .allowsHitTesting(false)
                        adjustBar
                            .frame(width: rect.width)
                            .position(x: rect.midX, y: rect.minY + 44)
                    }
                }
            }
        }
        .ignoresSafeArea()
    }

    /// Where the session came from, the credits, the scrubber, the transport and the volume — the
    /// portrait deck less the row the left column already has. Centred: there's no artwork above
    /// it to hand spare height to.
    private func mainPane(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 8) {
            if !settings.hideSongStatus, let caption = player.playingFrom?.caption {
                // Tappable, as LandscapeMainPane's `onOpenCaption`: back to where the music came from.
                Button {
                    PlayerPlaybackOrigin.open(song: song, player: player, router: router, model: model)
                } label: {
                    Text(caption)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("nowPlaying.playingFrom")
            }
            PlayerCredits(song: song, model: model)
            PlayerDeck(song: song, model: model, showsActions: false, compact: compact)
        }
        .frame(maxWidth: NowPlayingLayout.maxWidth)
        .frame(maxHeight: .infinity)
    }
}
