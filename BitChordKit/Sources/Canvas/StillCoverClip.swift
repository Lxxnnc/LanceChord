import AVFoundation
import CoreGraphics
import CoreVideo
import CryptoKit
import Foundation
import ImageIO

/// A still cover made into a short looping video, so the lock screen can draw it full screen.
///
/// The lock screen's full-screen cover is `MPMediaItemAnimatedArtwork`: a video the system plays
/// behind the controls. A track with no Canvas has no video, so the iPhone's lock screen falls
/// back to the small square cover. This writes a 3:4 clip (the shape of
/// `MPNowPlayingInfoProperty3x4AnimatedArtwork`): the cover filled to the whole
/// frame, breathing slowly in and out so the clip is a video and not a picture, and looping without a seam.
///
/// A square cover filled to 3:4 loses its sides, and a phone's taller lock screen crops a little
/// more: that is what fills the whole screen. A shade over the bottom keeps the controls legible.
///
/// Core Graphics on the CPU and AVFoundation only: the system asks for the clip while
/// the app is in the background, where GPU work gets a process killed. iOS addition with no
/// Android counterpart. The app decides when a clip is wanted and fetches the cover; this only
/// turns one into a file.
public enum StillCoverClip {
    /// Bumped whenever the picture a cover becomes changes, so a clip made the old way is not
    /// served again from the cache.
    static let version = 4

    /// The clip's size: exactly 3:4, which the system's tall key wants (it may turn down a clip
    /// that diverges), and a multiple of 16 on both sides, which the encoder likes.
    public static let pixels = CGSize(width: 864, height: 1152)

    /// A four second loop at 20 frames a second: 80 frames, a third of the first version's 192, so it is ready in a
    /// few seconds.
    public static let seconds = 4
    public static let framesPerSecond = 20

    public enum WriteError: Error, Equatable {
        case noFrame
        case writer(String)
    }

    // MARK: - Cache key and geometry (pure)

    /// Where the clip made from `cover` lives in a ``CanvasClipCache``: a key of its own that names
    /// the cover and the clip's version. It is never fetched; the cache only hashes it into a file
    /// name, which keeps this clip beside the downloaded ones under the same eviction.
    public static func cacheKey(for cover: URL) -> URL {
        let digest = SHA256.hash(data: Data("still-cover-v\(version)|\(cover.absoluteString)".utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return URL(string: "https://still-cover.invalid/\(name).mp4")!
    }

    /// Where an image of `image` size lands in a `frame`: scaled up until both sides are covered
    /// and centred, so what overflows is cropped evenly. A degenerate size fills the frame as it is.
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

    // MARK: - Drawing

    /// The shade over the bottom, where the lock screen's controls are.
    private static let shadeFrom: CGFloat = 0.55
    private static let shadeAlpha: CGFloat = 0.45
    private static func newContext(
        width: Int, height: Int, data: UnsafeMutableRawPointer? = nil, bytesPerRow: Int = 0
    ) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// What a loop is drawn from, made once: the cover and the shade over its bottom.
    private struct Parts {
        let cover: CGImage
        let shade: CGGradient
    }

    private static func parts(for cover: CGImage, size: CGSize) throws -> Parts {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let shade = CGGradient(colorSpace: space,
                                     colorComponents: [0, 0, 0, 0, 0, 0, 0, shadeAlpha],
                                     locations: [0, 1], count: 2)
        else { throw WriteError.noFrame }
        return Parts(cover: cover, shade: shade)
    }

    /// How far the picture breathes in and out over a loop, as a share of its size.
    private static let zoom: CGFloat = 0.06

    /// A frame `phase` of the way through the loop, 0 to 1, into `context`: the cover filled to the
    /// whole frame, slowly drifting in and back out, with a shade over the bottom.
    private static func drawFrame(into context: CGContext, parts: Parts, size: CGSize, phase: Double) {
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        let base = fillRect(for: CGSize(width: parts.cover.width, height: parts.cover.height), in: size)
        let scale = 1 + zoom * CGFloat(0.5 - 0.5 * cos(2 * Double.pi * phase))
        let rect = CGRect(x: size.width / 2 - base.width * scale / 2,
                          y: size.height / 2 - base.height * scale / 2,
                          width: base.width * scale, height: base.height * scale)
        context.draw(parts.cover, in: rect)
        context.drawLinearGradient(
            parts.shade, start: CGPoint(x: 0, y: size.height * (1 - shadeFrom)), end: .zero,
            options: .drawsAfterEndLocation)
    }

    /// The clip's first frame, for a preview or a test. Nil when the cover can't be drawn.
    static func firstFrame(of cover: CGImage) -> CGImage? {
        guard let parts = try? parts(for: cover, size: pixels),
              let context = newContext(width: Int(pixels.width), height: Int(pixels.height))
        else { return nil }
        drawFrame(into: context, parts: parts, size: pixels, phase: 0)
        return context.makeImage()
    }

    // MARK: - Writing

    /// Writes the loop for `cover` to `url` (replacing any file there): H.264 in an MP4, no audio,
    /// `seconds` long. Written beside the file and moved over it once whole, so a clip cut off
    /// halfway is never found; a write that fails or is cancelled leaves nothing behind.
    public static func write(_ cover: CGImage, to url: URL, seconds: Int = StillCoverClip.seconds) async throws {
        let partial = url.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        let parts = try parts(for: cover, size: pixels)
        let width = Int(pixels.width), height = Int(pixels.height)
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_000_000,
                AVVideoMaxKeyFrameIntervalKey: framesPerSecond,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        do {
            guard writer.canAdd(input) else { throw WriteError.writer("the writer takes no video input") }
            writer.add(input)
            guard writer.startWriting() else {
                throw WriteError.writer(writer.error?.localizedDescription ?? "could not start writing")
            }
            writer.startSession(atSourceTime: .zero)
            let frames = seconds * framesPerSecond
            for index in 0..<frames {
                // Offline writing is ready at once; this only waits out a busy encoder.
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                try Task.checkCancellation()
                if index % 12 == 0 { await Task.yield() }
                let buffer = try pixelBuffer(from: adaptor, width: width, height: height)
                CVPixelBufferLockBaseAddress(buffer, [])
                guard let context = newContext(
                    width: width, height: height, data: CVPixelBufferGetBaseAddress(buffer),
                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
                else {
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    throw WriteError.noFrame
                }
                drawFrame(into: context, parts: parts, size: pixels, phase: Double(index) / Double(frames))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                let time = CMTime(value: CMTimeValue(index), timescale: CMTimeScale(framesPerSecond))
                guard adaptor.append(buffer, withPresentationTime: time) else {
                    throw WriteError.writer(writer.error?.localizedDescription ?? "could not append a frame")
                }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw WriteError.writer(writer.error?.localizedDescription ?? "writing did not complete")
            }
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: partial, to: url)
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: partial)
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// A blank frame: from the writer's pool when it has one, else one of its own.
    private static func pixelBuffer(
        from adaptor: AVAssetWriterInputPixelBufferAdaptor, width: Int, height: Int
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        }
        if buffer == nil {
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        }
        guard let buffer else { throw WriteError.noFrame }
        return buffer
    }
}
