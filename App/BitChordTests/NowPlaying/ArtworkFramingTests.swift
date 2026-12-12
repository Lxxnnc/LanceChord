import XCTest
@testable import BitChord

final class ArtworkFramingTests: XCTestCase {
    private func store() throws -> ArtworkFramingStore {
        let suite = "ArtworkFramingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return ArtworkFramingStore(defaults: defaults)
    }

    func testAnUnzoomedPictureCannotMoveAndAZoomedOneOnlyAsFarAsItsEdges() {
        XCTAssertEqual(ArtworkFraming(zoom: 1, x: 0.4, y: -0.4).clamped(), .identity)
        let zoomed = ArtworkFraming(zoom: 2, x: 0.9, y: -0.9).clamped()
        XCTAssertEqual(zoomed.zoom, 2)
        XCTAssertEqual(zoomed.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(zoomed.y, -0.5, accuracy: 0.0001)
        XCTAssertEqual(ArtworkFraming(zoom: 9).clamped().zoom, ArtworkFraming.maxZoom)
        XCTAssertEqual(ArtworkFraming(zoom: 0.2).clamped().zoom, 1)
    }

    func testAFramingComesBackForItsCoverAndOnlyForIt() throws {
        let store = try store()
        let framing = ArtworkFraming(zoom: 2, x: 0.25, y: -0.1)
        store.save(framing, for: "https://clip.test/a.mp4")
        XCTAssertEqual(store.framing(for: "https://clip.test/a.mp4"), framing)
        XCTAssertEqual(store.framing(for: "https://clip.test/b.mp4"), .identity)
    }

    func testSavingTheIdentityForgetsTheCover() throws {
        let store = try store()
        store.save(ArtworkFraming(zoom: 2, x: 0.1, y: 0), for: "a")
        store.save(.identity, for: "a")
        XCTAssertEqual(store.framing(for: "a"), .identity)
        XCTAssertNil(store.defaults.dictionary(forKey: ArtworkFramingStore.key)?["a"])
    }

    func testOnlyTheNewestFewHundredAreKept() throws {
        let store = try store()
        for index in 0..<(ArtworkFramingStore.kept + 20) {
            store.save(ArtworkFraming(zoom: 2, x: 0.1, y: 0), for: "clip\(index)")
        }
        let kept = store.defaults.dictionary(forKey: ArtworkFramingStore.key)?.count
        XCTAssertEqual(kept, ArtworkFramingStore.kept)
        XCTAssertEqual(store.framing(for: "clip\(ArtworkFramingStore.kept + 19)").zoom, 2)
    }
}
