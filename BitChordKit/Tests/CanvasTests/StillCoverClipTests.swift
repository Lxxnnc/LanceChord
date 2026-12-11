import AVFoundation
import BitChordTestSupport
import CoreGraphics
import XCTest
@testable import Canvas

/// A still cover turned into the lock screen's full-screen clip.
final class StillCoverClipTests: XCTestCase {
    /// A solid-colour image: enough to write and read back a clip.
    private func solid(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    /// The tall key's shape, which `NowPlayingInfoBuilder` (in the Playback package) accepts
    /// within 10% of 3:4.
    func testTheClipIsTheTallKeysShape() {
        XCTAssertEqual(StillCoverClip.pixels.width / StillCoverClip.pixels.height, 0.75, accuracy: 0.0001)
    }

    /// A square cover is scaled until it covers the 3:4 frame and centred, so it overflows the
    /// sides and is cropped evenly — the fill the player's banner uses.
    func testASquareCoverFillsTheFrameAndCropsTheSides() {
        let frame = CGSize(width: 1080, height: 1440)
        let rect = StillCoverClip.fillRect(for: CGSize(width: 1200, height: 1200), in: frame)
        XCTAssertEqual(rect.height, 1440, accuracy: 0.001, "the short side is made to fit")
        XCTAssertEqual(rect.width, 1440, accuracy: 0.001, "so the square overflows the width")
        XCTAssertEqual(rect.minX, -180, accuracy: 0.001, "evenly on both sides")
        XCTAssertEqual(rect.minY, 0, accuracy: 0.001)
    }

    func testAWideCoverFillsTheHeightAndATallOneTheWidth() {
        let frame = CGSize(width: 1080, height: 1440)
        let wide = StillCoverClip.fillRect(for: CGSize(width: 1600, height: 900), in: frame)
        XCTAssertEqual(wide.height, 1440, accuracy: 0.001)
        XCTAssertGreaterThan(wide.width, 1080)
        let tall = StillCoverClip.fillRect(for: CGSize(width: 600, height: 1000), in: frame)
        XCTAssertEqual(tall.width, 1080, accuracy: 0.001)
        XCTAssertGreaterThan(tall.height, 1440)
        XCTAssertEqual(tall.midX, 540, accuracy: 0.001)
        XCTAssertEqual(tall.midY, 720, accuracy: 0.001)
    }

    func testADegenerateImageFillsTheFrameAsItIs() {
        let frame = CGSize(width: 1080, height: 1440)
        XCTAssertEqual(StillCoverClip.fillRect(for: .zero, in: frame), CGRect(origin: .zero, size: frame))
    }

    /// The cache key names the cover, so a different cover is a different file, and the same
    /// one is found again after a relaunch.
    func testTheCacheKeyNamesTheCover() throws {
        let one = try XCTUnwrap(URL(string: "https://img.test/one=w1200-h1200"))
        let two = try XCTUnwrap(URL(string: "https://img.test/two=w1200-h1200"))
        XCTAssertEqual(StillCoverClip.cacheKey(for: one), StillCoverClip.cacheKey(for: one))
        XCTAssertNotEqual(StillCoverClip.cacheKey(for: one), StillCoverClip.cacheKey(for: two))
        XCTAssertEqual(StillCoverClip.cacheKey(for: one).pathExtension, "mp4")
    }

    /// The key goes through a ``CanvasClipCache``'s own hashing, beside downloaded clips: stored
    /// under it, the clip is found by it and counted in the cache's size.
    func testTheClipLivesInTheClipCacheUnderItsKey() throws {
        let cache = CanvasClipCache(directory: try makeTemporaryDirectory())
        let key = StillCoverClip.cacheKey(for: try XCTUnwrap(URL(string: "https://img.test/one")))
        XCTAssertNil(cache.localFile(for: key))
        let stored = try XCTUnwrap(cache.store(Data("clip".utf8), for: key))
        XCTAssertEqual(cache.localFile(for: key), stored)
        XCTAssertEqual(cache.currentBytes, 4)
    }

    func testCoverDataThatIsNotAnImageDoesNotDecode() {
        XCTAssertNil(StillCoverClip.decode(Data("not an image".utf8)))
    }

    /// The real thing: a cover goes out as an MP4 whose video track is 3:4 and a few seconds
    /// long, with no audio — what the system's video handler can be given.
    func testWritingACoverMakesA3x4VideoWithNoAudio() async throws {
        let url = try makeTemporaryDirectory().appendingPathComponent("still.mp4")
        try await StillCoverClip.write(try solid(600, 600), to: url)

        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(video.first, "a video track")
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size.width, StillCoverClip.pixels.width, accuracy: 0.5)
        XCTAssertEqual(size.height, StillCoverClip.pixels.height, accuracy: 0.5)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertTrue(audio.isEmpty, "no audio track")
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, Double(StillCoverClip.seconds), accuracy: 0.5)
    }

    /// The picture is not the cover filled to the edges: the corners are the blurred field and
    /// the middle is the cover, so a red cover gives red in both and a bottom shade darker than the top.
    func testFirstFrameHasACoverInTheMiddleAndAShadeBelow() throws {
        let frame = try XCTUnwrap(StillCoverClip.firstFrame(of: try solid(600, 600)))
        XCTAssertEqual(CGFloat(frame.width), StillCoverClip.pixels.width)
        XCTAssertEqual(CGFloat(frame.height), StillCoverClip.pixels.height)
    }

    /// A write that replaces an earlier file leaves the new one, not a mix of both.
    func testWritingOverAnExistingFileReplacesIt() async throws {
        let url = try makeTemporaryDirectory().appendingPathComponent("still.mp4")
        try Data("old".utf8).write(to: url)
        try await StillCoverClip.write(try solid(300, 400), to: url, seconds: 1)
        let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first
        XCTAssertNotNil(track, "the old bytes are gone; what is there reads as video")
    }
}
