import XCTest
@testable import Sing

final class SingMixTests: XCTestCase {
    func testTheEndsAndTheMiddle() {
        XCTAssertEqual(SingMix(level: 0).vocalsGain, 0)
        XCTAssertEqual(SingMix(level: 0).beatGain, 1)
        XCTAssertEqual(SingMix(level: 1).vocalsGain, 1)
        XCTAssertEqual(SingMix(level: 1).beatGain, 0)
        XCTAssertEqual(SingMix(level: 0.5).vocalsGain, 1)
        XCTAssertEqual(SingMix(level: 0.5).beatGain, 1)
        XCTAssertTrue(SingMix().isTransparent)
        XCTAssertFalse(SingMix(level: 0.7).isTransparent)
    }

    func testTheLevelIsHeldToItsRange() {
        XCTAssertEqual(SingMix(level: 7).level, 1)
        XCTAssertEqual(SingMix(level: -3).level, 0)
        XCTAssertEqual(SingMix(level: .nan).level, 0.5)
        var mix = SingMix()
        mix.level = 9
        XCTAssertEqual(mix.level, 1)
    }

    func testMixingPutsVocalsAndBeatWhereTheLevelSays() {
        let song: [Float] = [1, 2, 3, 4]
        let vocals: [Float] = [0.5, 0.5, 1, 1]
        var out = [Float](repeating: 0, count: 4)
        SingMix(level: 0).mix(song: song, vocals: vocals, into: &out, count: 4)
        XCTAssertEqual(out, [0.5, 1.5, 2, 3])        // the beat: song less vocals
        SingMix(level: 1).mix(song: song, vocals: vocals, into: &out, count: 4)
        XCTAssertEqual(out, vocals)                   // the vocals alone
        SingMix(level: 0.5).mix(song: song, vocals: vocals, into: &out, count: 4)
        XCTAssertEqual(out, song)                     // the song, to the sample
    }

    func testMixingInPlace() {
        var song: [Float] = [1, 2, 3, 4]
        let vocals: [Float] = [1, 1, 1, 1]
        SingMix(level: 0).mix(song: song, vocals: vocals, into: &song, count: 4)
        XCTAssertEqual(song, [0, 1, 2, 3])
    }
}

final class SingSpectrogramTests: XCTestCase {
    /// The STFT and its inverse give back what went in: the layout and the scaling are one pair.
    func testAWindowComesBackFromItsSpectrum() throws {
        let spectrogram = try XCTUnwrap(SingSpectrogram())
        let n = SingGeometry.windowFrames
        var left = [Float](repeating: 0, count: n), right = left
        for i in 0..<n {
            left[i] = 0.4 * sinf(2 * .pi * 440 * Float(i) / 44_100) + 0.1 * sinf(2 * .pi * 3_000 * Float(i) / 44_100)
            right[i] = 0.3 * sinf(2 * .pi * 220 * Float(i) / 44_100)
        }
        var spectrum = [Float](repeating: 0, count: SingGeometry.spectrumCount)
        spectrogram.analyze(left: left, right: right, into: &spectrum)
        var backLeft = [Float](repeating: 0, count: n), backRight = backLeft
        spectrogram.synthesize(spectrum, left: &backLeft, right: &backRight)
        // The edges of a window are the least certain frames; the rest must match closely.
        for i in 2_000..<(n - 2_000) {
            XCTAssertEqual(backLeft[i], left[i], accuracy: 0.002)
            XCTAssertEqual(backRight[i], right[i], accuracy: 0.002)
        }
    }

    func testAToneLandsInItsBinAndChannel() throws {
        let spectrogram = try XCTUnwrap(SingSpectrogram())
        let n = SingGeometry.windowFrames
        let tone = (0..<n).map { sinf(2 * .pi * 1_000 * Float($0) / 44_100) }
        let silence = [Float](repeating: 0, count: n)
        var spectrum = [Float](repeating: 0, count: SingGeometry.spectrumCount)
        spectrogram.analyze(left: tone, right: silence, into: &spectrum)
        let bin = Int((1_000 / 44_100.0 * Double(SingGeometry.fft)).rounded())   // about 46
        func magnitude(_ bin: Int, _ channel: Int) -> Float {
            let at = SingSpectrogram.offset(bin: bin, channel: channel, frame: 100)
            return hypotf(spectrum[at], spectrum[at + 1])
        }
        XCTAssertGreaterThan(magnitude(bin, 0), 100)
        XCTAssertLessThan(magnitude(bin, 1), 0.001)
        XCTAssertLessThan(magnitude(bin + 60, 0), magnitude(bin, 0) / 100)
    }
}

final class SingModelFilesTests: XCTestCase {
    func testTheLightModelsFilesArePinned() {
        XCTAssertEqual(SingModelFiles.light.count, 5)
        XCTAssertTrue(SingModelFiles.light.allSatisfy { $0.sha256.count == 64 })
        XCTAssertEqual(SingModelFiles.light.map(\.size).reduce(0, +), 30_760_023)
    }

    func testNothingIsInstalledBeforeADownload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = SingModelFiles(directory: directory)
        XCTAssertFalse(files.isInstalled)
        XCTAssertTrue(files.folder.path.hasSuffix("separator-light.mlmodelc"))
    }
}
