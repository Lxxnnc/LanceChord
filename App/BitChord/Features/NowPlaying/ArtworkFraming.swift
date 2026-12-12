import CoreGraphics
import Foundation

/// How a landscape player's animated cover is moved and zoomed inside its column: the zoom, and
/// where the picture sits as shares of the column's width and height. iOS addition with no
/// Android counterpart.
struct ArtworkFraming: Equatable {
    static let maxZoom: CGFloat = 4
    static let identity = ArtworkFraming()

    var zoom: CGFloat = 1
    var x: CGFloat = 0
    var y: CGFloat = 0

    var isIdentity: Bool { abs(zoom - 1) < 0.0005 && abs(x) < 0.0005 && abs(y) < 0.0005 }

    /// Kept to what leaves no gap at an edge: a picture zoomed to `z` may sit (z - 1) / 2 of the
    /// column off its middle, and an unzoomed one not at all.
    func clamped() -> ArtworkFraming {
        let z = min(max(zoom, 1), Self.maxZoom)
        let room = (z - 1) / 2
        return ArtworkFraming(zoom: z, x: min(max(x, -room), room), y: min(max(y, -room), room))
    }
}

/// The framing each animated cover was left in, by the cover's own address, so it comes back
/// whenever that cover does, after a change of song or a restart. The newest few hundred are kept.
struct ArtworkFramingStore {
    static let key = "landscapeArtworkFraming"
    static let kept = 200

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func framing(for id: String) -> ArtworkFraming {
        guard let values = all[id], values.count == 3 else { return .identity }
        return ArtworkFraming(zoom: values[0], x: values[1], y: values[2]).clamped()
    }

    /// The identity forgets the cover's.
    func save(_ framing: ArtworkFraming, for id: String) {
        var entries = all
        if framing.isIdentity {
            entries[id] = nil
        } else {
            entries[id] = [framing.zoom, framing.x, framing.y].map(Double.init)
        }
        while entries.count > Self.kept, let victim = entries.keys.first(where: { $0 != id }) {
            entries[victim] = nil
        }
        defaults.set(entries, forKey: Self.key)
    }

    private var all: [String: [Double]] {
        defaults.dictionary(forKey: Self.key) as? [String: [Double]] ?? [:]
    }
}
