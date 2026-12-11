import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import CryptoKit
import Foundation
import ImageIO

/// A still cover made into a short looping video, so the lock screen can draw it full screen.
///
/// The lock screen's full-screen cover is `MPMediaItemAnimatedArtwork`: a video the system plays
/// behind the controls. A track with no Canvas has no video, so the iPhone's lock screen falls
/// back to the small square cover. This writes a 3:4 clip (the shape of
/// `MPNowPlayingInfoProperty3x4AnimatedArtwork`): the cover, sharp, over copies of itself blurred
/// and slowly turning, so the screen carries on in the cover's own colours. Every copy sways and
/// drifts through whole cycles over the loop, so it repeats without a seam.
///
/// The picture is the one the Lancey tweak's lock screen draws for a song with no moving artwork
/// (`SGFluidClip.m`), ported as it is: a still picture does not make a clip the system will play,
/// and a phone's lock screen is taller than 3:4 and cuts the clip's sides off, so the cover keeps
/// to the middle rather than being filled to the edges.
///
/// Core Graphics, Core Image on the CPU and AVFoundation only: the system asks for the clip while
/// the app is in the background, where GPU work gets a process killed. iOS addition with no
/// Android counterpart. The app decides when a clip is wanted and fetches the cover; this only
/// turns one into a file.
public enum StillCoverClip {
    /// Bumped whenever the picture a cover becomes changes, so a clip made the old way is not
    /// served again from the cache.
    static let version = 2

    /// The clip's size: exactly 3:4, which the system's tall key wants (it may turn down a clip
    /// that diverges), and a multiple of 16 on both sides, which the encoder likes.
    public static let pixels = CGSize(width: 864, height: 1152)

    /// An eight second loop: long enough that the sway reads as slow, short enough to write in a
    /// few seconds.
    public static let seconds = 8
    public static let framesPerSecond = 24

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

    /// Where the cover's picture goes in a clip of `size`, shadow margin included, in Core Graphics'
    /// coordinates (counted up from the bottom). The picture is half the clip's width, centred, with
    /// its middle 45% of the way down: a phone's taller screen cuts the clip's sides off.
    static func coverFrame(in size: CGSize) -> CGRect {
        let side = (size.width * coverSide).rounded()
        let margin = (side * shadowBlur * 1.5).rounded(.up)
        let x = ((size.width - side) / 2).rounded()
        let top = (size.height * coverY - side / 2).rounded()
        return CGRect(x: x - margin, y: size.height - top - side - margin,
                      width: side + 2 * margin, height: side + 2 * margin)
    }

    /// The first image in downloaded cover data, or nil when it isn't one.
    public static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - Drawing

    /// Each blurred copy: its side as a share of the field's longer side, its centre as shares of
    /// the field, its opacity and its resting angle. Over the loop it sways by `sway` either side of
    /// that angle and its centre circles `drift` of the field, a quarter cycle after the copy before.
    private struct Copy {
        let side: CGFloat, x: CGFloat, y: CGFloat, opacity: CGFloat, angle: CGFloat
    }

    private static let copies: [Copy] = [
        Copy(side: 2.2, x: 0.25, y: 0.20, opacity: 1.0, angle: 0.0),
        Copy(side: 2.0, x: 0.80, y: 0.35, opacity: 0.7, angle: 1.1),
        Copy(side: 2.4, x: 0.30, y: 0.75, opacity: 0.7, angle: 2.3),
        Copy(side: 1.8, x: 0.70, y: 0.85, opacity: 0.7, angle: 4.0),
    ]
    private static let sway: CGFloat = 0.35
    private static let drift: CGFloat = 0.06
    /// The blurred cover is small, and the field is drawn at this fraction of the clip's size: it
    /// has no detail to lose.
    private static let blurSide: CGFloat = 128
    private static let blurRadius: Double = 10
    private static let saturation: Double = 1.5
    private static let brightness: Double = -0.08
    private static let fieldScale: CGFloat = 0.125
    /// The shade over the bottom, where the lock screen's controls are.
    private static let shadeFrom: CGFloat = 0.55
    private static let shadeAlpha: CGFloat = 0.45
    /// The cover's side as a share of the clip's width, its middle's height from the top, its
    /// corner radius and its shadow's blur as shares of its side.
    private static let coverSide: CGFloat = 0.5
    private static let coverY: CGFloat = 0.45
    private static let coverRadius: CGFloat = 0.035
    private static let shadowBlur: CGFloat = 0.08

    /// On the CPU, for the reason in the type's note.
    nonisolated(unsafe) private static let renderer = CIContext(options: [.useSoftwareRenderer: true])

    private static func newContext(
        width: Int, height: Int, data: UnsafeMutableRawPointer? = nil, bytesPerRow: Int = 0
    ) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// The cover small, blurred and saturated.
    private static func blurred(_ cover: CGImage) -> CGImage? {
        var input = CIImage(cgImage: cover)
        let scale = blurSide / max(input.extent.width, input.extent.height)
        input = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = input.extent
        let output = input.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: saturation, kCIInputBrightnessKey: brightness,
            ])
            .cropped(to: extent)
        return renderer.createCGImage(output, from: extent)
    }

    /// The cover with its rounded corners and a soft shadow, on a clear image the size of
    /// ``coverFrame(in:)``. Filled into its square, should the cover not be one.
    private static func shadowedCover(_ cover: CGImage, size: CGSize) -> CGImage? {
        let frame = coverFrame(in: size)
        let side = (size.width * coverSide).rounded()
        let margin = (frame.width - side) / 2
        guard let context = newContext(width: Int(frame.width), height: Int(frame.height)) else { return nil }
        let picture = CGRect(x: margin, y: margin, width: side, height: side)
        let rounded = CGPath(roundedRect: picture, cornerWidth: side * coverRadius,
                             cornerHeight: side * coverRadius, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -side * 0.02), blur: side * shadowBlur,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.5))
        context.addPath(rounded)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fillPath()
        context.restoreGState()
        context.addPath(rounded)
        context.clip()
        context.interpolationQuality = .high
        let filled = fillRect(for: CGSize(width: cover.width, height: cover.height),
                              in: CGSize(width: side, height: side))
        context.draw(cover, in: filled.offsetBy(dx: margin, dy: margin))
        return context.makeImage()
    }

    /// What a loop is drawn from, made once: the blurred cover, the shadowed one, the small canvas
    /// the field is drawn on, and the shade.
    private struct Parts {
        let blurred: CGImage
        let cover: CGImage
        let coverFrame: CGRect
        let field: CGContext
        let fieldSize: CGSize
        let shade: CGGradient
    }

    private static func parts(for cover: CGImage, size: CGSize) throws -> Parts {
        let fieldSize = CGSize(width: (size.width * fieldScale).rounded(.up),
                               height: (size.height * fieldScale).rounded(.up))
        guard let blurred = blurred(cover),
              let shadowed = shadowedCover(cover, size: size),
              let field = newContext(width: Int(fieldSize.width), height: Int(fieldSize.height)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let shade = CGGradient(colorSpace: space,
                                     colorComponents: [0, 0, 0, 0, 0, 0, 0, shadeAlpha],
                                     locations: [0, 1], count: 2)
        else { throw WriteError.noFrame }
        return Parts(blurred: blurred, cover: shadowed, coverFrame: coverFrame(in: size),
                     field: field, fieldSize: fieldSize, shade: shade)
    }

    /// A frame `phase` of the way through the loop, 0 to 1, into `context`.
    private static func drawFrame(into context: CGContext, parts: Parts, size: CGSize, phase: Double) {
        let field = parts.field
        let small = parts.fieldSize
        let longer = max(small.width, small.height)
        field.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        field.fill(CGRect(origin: .zero, size: small))
        field.interpolationQuality = .medium
        for (index, copy) in copies.enumerated() {
            let turn = 2 * Double.pi * phase + Double(index) * Double.pi / 2
            let side = longer * copy.side
            let x = small.width * (copy.x + drift * CGFloat(cos(turn)))
            let y = small.height * (1 - copy.y + drift * CGFloat(sin(turn)))
            field.saveGState()
            field.setAlpha(copy.opacity)
            field.translateBy(x: x, y: y)
            field.rotate(by: copy.angle + (index % 2 == 1 ? -sway : sway) * CGFloat(sin(turn)))
            field.draw(parts.blurred, in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
            field.restoreGState()
        }
        // From shadeFrom of the way down to the bottom, which Core Graphics counts up from.
        field.drawLinearGradient(
            parts.shade, start: CGPoint(x: 0, y: small.height * (1 - shadeFrom)), end: .zero,
            options: .drawsAfterEndLocation)
        guard let drawn = field.makeImage() else { return }
        context.interpolationQuality = .high
        context.draw(drawn, in: CGRect(origin: .zero, size: size))
        context.draw(parts.cover, in: parts.coverFrame)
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
                AVAverageBitRateKey: 2_000_000,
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
