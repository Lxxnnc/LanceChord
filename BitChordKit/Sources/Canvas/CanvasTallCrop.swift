import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation

/// A Spotify Canvas (9:16) cut about its middle to 3:4, the shape the lock screen's full-screen
/// key takes. The system takes no 9:16 clip, so without this a Canvas never reaches the lock
/// screen at all. The same cut Lancey makes (`SGMotionClipShape`). iOS addition with no Android
/// counterpart.
public enum CanvasTallCrop {
    public static let ratio: CGFloat = 0.75

    public enum CropError: Error, Equatable {
        case noVideo
        case noCrop
        case export(String)
    }

    /// Where the cut of `clip` lives in a ``CanvasClipCache``: a key of its own, never fetched.
    public static func cacheKey(for clip: URL) -> URL {
        let digest = SHA256.hash(data: Data("tall-crop-v1|\(clip.lastPathComponent)".utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return URL(string: "https://tall-crop.invalid/\(name).mp4")!
    }

    /// The largest 3:4 piece of a picture of `size`, about its middle, in even pixels; nil for a
    /// size with nothing in it.
    public static func cropRect(for size: CGSize) -> CGRect? {
        guard size.width >= 4, size.height >= 4 else { return nil }
        var width = size.width
        var height = width / ratio
        if height > size.height {
            height = size.height
            width = height * ratio
        }
        let even: (CGFloat) -> CGFloat = { ($0 / 2).rounded(.down) * 2 }
        let w = even(width), h = even(w / ratio)
        return CGRect(x: even((size.width - w) / 2), y: even((size.height - h) / 2), width: w, height: h)
    }

    /// Writes `source` cut to 3:4 to `destination` (H.264 in an MP4, no audio), replacing any file.
    public static func write(from source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CropError.noVideo }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let duration = try await asset.load(.duration)
        let frameRate = try await track.load(.nominalFrameRate)
        let shown = CGRect(origin: .zero, size: natural).applying(transform)
        guard let crop = cropRect(for: CGSize(width: abs(shown.width), height: abs(shown.height))) else {
            throw CropError.noCrop
        }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CropError.noVideo
        }
        try video.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        layer.setTransform(
            transform.concatenating(CGAffineTransform(translationX: -shown.minX - crop.minX, y: -shown.minY - crop.minY)),
            at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = crop.size
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate > 1 ? CMTimeScale(frameRate.rounded()) : 30)
        videoComposition.instructions = [instruction]
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CropError.export("no export session")
        }
        try? FileManager.default.removeItem(at: destination)
        export.outputURL = destination
        export.outputFileType = .mp4
        export.videoComposition = videoComposition
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { continuation.resume() }
        }
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            throw CropError.export(export.error?.localizedDescription ?? "the export did not complete")
        }
    }
}
