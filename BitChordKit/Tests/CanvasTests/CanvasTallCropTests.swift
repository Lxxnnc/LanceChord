import XCTest
@testable import Canvas

final class CanvasTallCropTests: XCTestCase {
    func testANineBySixteenCanvasIsCutToThreeByFourAboutItsMiddle() throws {
        let crop = try XCTUnwrap(CanvasTallCrop.cropRect(for: CGSize(width: 720, height: 1280)))
        XCTAssertEqual(crop.width, 720)
        XCTAssertEqual(crop.height, 960)
        XCTAssertEqual(crop.minY, 160)
        XCTAssertEqual(crop.minX, 0)
    }

    func testAWideClipIsCutNarrowAndTheSizesAreEven() throws {
        let crop = try XCTUnwrap(CanvasTallCrop.cropRect(for: CGSize(width: 1281, height: 721)))
        XCTAssertEqual(crop.width.truncatingRemainder(dividingBy: 2), 0)
        XCTAssertEqual(crop.height.truncatingRemainder(dividingBy: 2), 0)
        XCTAssertEqual(crop.width / crop.height, 0.75, accuracy: 0.01)
        XCTAssertLessThanOrEqual(crop.maxX, 1281)
        XCTAssertLessThanOrEqual(crop.maxY, 721)
    }

    func testNothingInAClipIsNothingToCut() {
        XCTAssertNil(CanvasTallCrop.cropRect(for: .zero))
    }

    func testTheCacheKeyNamesTheClip() {
        let one = URL(fileURLWithPath: "/tmp/a.mp4"), two = URL(fileURLWithPath: "/tmp/b.mp4")
        XCTAssertEqual(CanvasTallCrop.cacheKey(for: one), CanvasTallCrop.cacheKey(for: one))
        XCTAssertNotEqual(CanvasTallCrop.cacheKey(for: one), CanvasTallCrop.cacheKey(for: two))
        XCTAssertEqual(CanvasTallCrop.cacheKey(for: one).pathExtension, "mp4")
    }
}
