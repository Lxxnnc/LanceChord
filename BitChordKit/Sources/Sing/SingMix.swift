import Foundation

/// The Sing slider: one number from 0 to 1 that moves the song from its beat alone, through the
/// song as it is, to its vocals alone. iOS addition with no Android counterpart.
///
///     0.0  the beat only (the song with its vocals taken out)
///     0.5  the song as recorded
///     1.0  the vocals only
///
/// Below the middle the vocals fall away, above it the beat does. The beat is what is left when
/// the separated vocals are taken from the song, so at the middle the two add back to exactly the
/// song, and a model that is a little off costs nothing there.
public struct SingMix: Equatable, Sendable {
    public static let beatOnly = 0.0
    public static let balanced = 0.5
    public static let vocalsOnly = 1.0

    /// 0 through 1, as above; anything else is held to that.
    public var level: Double {
        didSet { level = Self.clamp(level) }
    }

    public init(level: Double = SingMix.balanced) {
        self.level = Self.clamp(level)
    }

    /// How much of the separated vocals goes out.
    public var vocalsGain: Float { Float(min(1, 2 * level)) }
    /// How much of the rest (the song less its vocals) goes out.
    public var beatGain: Float { Float(min(1, 2 * (1 - level))) }

    /// The song itself comes out untouched: the model need not run.
    public var isTransparent: Bool { abs(level - Self.balanced) < 0.0005 }

    /// `song` and the vocals taken out of it, mixed at this level, into `output`; all three
    /// `count` samples long. `output` may be `song`.
    public func mix(
        song: UnsafePointer<Float>, vocals: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, count: Int
    ) {
        let vocalsGain = self.vocalsGain, beatGain = self.beatGain
        for index in 0..<count {
            let voice = vocals[index]
            output[index] = vocalsGain * voice + beatGain * (song[index] - voice)
        }
    }

    private static func clamp(_ level: Double) -> Double {
        level.isFinite ? min(max(level, 0), 1) : balanced
    }
}
