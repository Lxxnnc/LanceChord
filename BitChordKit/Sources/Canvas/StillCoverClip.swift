import AVFoundation
import CoreGraphics
import CoreVideo
import CryptoKit
import Foundation
import ImageIO

/// A still cover made into a few seconds of video, so the lock screen can draw it full screen.
///
/// The lock screen's full-screen cover is `MPMediaItemAnimatedArtwork`: a video the system plays
/// behind the controls. A track with no Canvas has no video, so the iPhone's lock screen falls
/// back to the small square cover. This writes the cover into a clip of itself, filled to the tall
/// 3:4 shape the system's `MPNowPlayingInfoProperty3x4AnimatedArtwork` key takes — the lock-screen
/// counterpart of the player's full-bleed banner, which also fills the cover to the screen rather
/// than fitting it.
///
/// iOS addition with no Android counterpart, like the animated artwork it rides on. The app
/// decides when a clip is wanted and fetches the cover; this only turns one into a file.
public enum StillCoverClip {
    /// Bumped whenever the picture a cover becomes changes, so a clip made the old way is not
    /// served again from the cache.
    static let version = 1

    /// The clip's size. 3:4, the shape the tall key takes: the system may reject an asset that
    /// diverges from it, and `NowPlayingInfoBuilder` places a clip under the key by this shape.
    public static let pixels = CGSize(width: 1080, height: 1440)

    /// Seconds of video before the system loops it, and the rate they are written at. Plain
    /// constant-rate video, like every other clip the lock screen is given, rather than a
    /// two-frame file with an odd timeline.
    static let seconds: Int32 = 3
    static let framesPerSecond: Int32 = 10

    public enum WriteError: Error, Equatable {
        case noFrame
        case writer(String)
    }

    /// Where the clip made from `cover` lives in a ``CanvasClipCache``: a key of its own that names
    /// the cover and the clip's version. It is never fetched; the cache only hashes it into a file
    /// name, which keeps this clip beside the downloaded ones under the same eviction.
    public static func cacheKey(for cover: URL) -> URL {
        let digest = SHA256.hash(data: Data("still-cover-v\(version)|\(cover.absoluteString)".utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return URL(string: "https://still-cover.invalid/\(name).mp4")!
    }

    /// Where an image of `image` size lands in a `frame`: scaled up until both sides are covered
    /// and centred, so what overflows is cropped evenly. The same fill as `scaledToFill` on the
    /// player's banner. A degenerate size fills the frame as it is.
    public static func fillRect(for image: CGSize, in frame: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, frame.width > 0, frame.height > 0 else {
            return CGRect(origin: .zero, size: frame)
        }
        let scale = max(frame.width / image.width, frame.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (frame.width - size.width) / 2, y: (frame.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// The first image in downloaded cover data, or nil when it isn't one.
    public static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// One frame: black, with `image` filled over it (black shows only through transparency).
    static func frame(of image: CGImage) throws -> CVPixelBuffer {
        let width = Int(pixels.width), height = Int(pixels.height)
        var created: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                            attributes as CFDictionary, &created)
        guard let buffer = created else { throw WriteError.noFrame }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw WriteError.noFrame }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: pixels))
        context.interpolationQuality = .high
        context.draw(image, in: fillRect(for: CGSize(width: image.width, height: image.height), in: pixels))
        return buffer
    }

    /// Writes `image` as the clip at `url` (replacing any file there): H.264 in an MP4, no audio,
    /// `seconds` long. A file that fails half-way is removed, never left for the cache to serve.
    public static func write(_ image: CGImage, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let buffer = try frame(of: image)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(pixels.width),
            AVVideoHeightKey: Int(pixels.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 4_000_000,
                AVVideoExpectedSourceFrameRateKey: Int(framesPerSecond),
                AVVideoMaxKeyFrameIntervalKey: Int(framesPerSecond) * Int(seconds),
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: Int(pixels.width),
                kCVPixelBufferHeightKey as String: Int(pixels.height),
            ])
        do {
            guard writer.canAdd(input) else { throw WriteError.writer("the writer takes no video input") }
            writer.add(input)
            guard writer.startWriting() else {
                throw WriteError.writer(writer.error?.localizedDescription ?? "could not start writing")
            }
            writer.startSession(atSourceTime: .zero)
            let count = Int(seconds) * Int(framesPerSecond)
            for index in 0..<count {
                // Offline writing is ready at once; this only waits out a busy encoder.
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                try Task.checkCancellation()
                let time = CMTime(value: CMTimeValue(index), timescale: framesPerSecond)
                guard adaptor.append(buffer, withPresentationTime: time) else {
                    throw WriteError.writer(writer.error?.localizedDescription ?? "could not append a frame")
                }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: framesPerSecond))
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw WriteError.writer(writer.error?.localizedDescription ?? "writing did not complete")
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
