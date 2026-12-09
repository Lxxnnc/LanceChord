import AVFoundation
import CoreGraphics
import Foundation

/// Center-crops a canvas clip to a target aspect ratio.
///
/// The lock screen only accepts animated artwork under two shapes (1:1 and 3:4 — see
/// `NowPlayingInfoBuilder.AnimatedArtworkKey`), and a clip whose shape doesn't land close enough
/// to either is dropped entirely: the lock screen falls back to the static cover. Spotify's own
/// Canvas clips are 9:16, which fits neither — they're the common case this crops for, trimming
/// off the top and bottom to fit the 3:4 "tall" key instead of publishing nothing.
public enum CanvasClipCropper {
    /// Crops `source` to `targetAspect` (width / height), keeping the full width and trimming
    /// evenly off the top and bottom — right for a clip narrower than the target (9:16 against
    /// 3:4), never for one wider. Writes an `.mp4` to `destination`, overwriting anything already
    /// there. Returns the cropped pixel size, or nil on any failure (a corrupt or already-narrow
    /// clip, a full disk, an export the system declined) — callers fall back to not publishing
    /// that key rather than surfacing an export error to the person.
    public static func centerCropped(
        from source: URL, to destination: URL, targetAspect: CGFloat
    ) async -> CGSize? {
        let asset = AVURLAsset(url: source)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform),
              let duration = try? await asset.load(.duration), duration.isValid, duration > .zero
        else { return nil }

        // The upright box the preferred transform draws the track into — its origin isn't
        // necessarily (0, 0) after a rotation, so later steps correct for that explicitly rather
        // than assuming it.
        let uprightBox = CGRect(origin: .zero, size: natural).applying(transform)
        let size = CGSize(width: abs(uprightBox.width), height: abs(uprightBox.height))
        guard size.width > 0, size.height > 0 else { return nil }

        let cropHeight = (size.width / targetAspect).rounded(.down)
        guard cropHeight > 0, cropHeight < size.height - 1 else { return nil } // already fits, or too small to usefully crop
        let cropSize = CGSize(width: size.width, height: cropHeight)
        let yOffset = ((size.height - cropHeight) / 2).rounded(.down)

        // Upright the track first (moving its rotated bounding box to the origin), then slide it
        // up by the crop's top band so the render rect — anchored at (0, 0), sized `cropSize` —
        // keeps only the centered band.
        let toOrigin = CGAffineTransform(translationX: -uprightBox.minX, y: -uprightBox.minY)
        let finalTransform = transform
            .concatenating(toOrigin)
            .concatenating(CGAffineTransform(translationX: 0, y: -yOffset))

        let composition = AVMutableVideoComposition()
        composition.renderSize = cropSize
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layerInstruction.setTransform(finalTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        composition.instructions = [instruction]

        try? FileManager.default.removeItem(at: destination)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
        else { return nil }
        export.outputURL = destination
        export.outputFileType = .mp4
        export.videoComposition = composition
        await export.export()
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
        return cropSize
    }
}
