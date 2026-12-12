import Accelerate
import Foundation

/// What the voice model reads and writes, and the numbers around it.
///
/// The model (Mel-Band RoFormer with KimberleyJensen's vocal checkpoint, MIT, exported for Core
/// ML by the Vitrine project) is the spectral core only, so the STFT around it is done here the
/// way the checkpoint's reference code does it: 44.1 kHz stereo, n_fft 2048, hop 441, a periodic
/// Hann window of 2048, unnormalized, centered with reflect padding (torch.stft's defaults), so
/// two seconds (88200 frames) make 201 frames of 1025 bins. Its `spectrum` and `vocals_spectrum`
/// are float32 [1, 2050, 201, 2]: axis 1 is bin-major with the two channels interleaved (bin f of
/// channel c at 2f + c), the last axis real then imaginary.
public enum SingGeometry {
    public static let sampleRate = 44_100
    /// Two seconds, what the model takes.
    public static let windowFrames = 88_200
    public static let fft = 2_048
    public static let hop = 441
    public static let bins = fft / 2 + 1
    public static let stftFrames = windowFrames / hop + 1
    public static let spectrumCount = bins * 2 * stftFrames * 2
    static let half = fft / 2
    static let pad = fft / 2
    static let padded = windowFrames + 2 * pad
}

/// The STFT and its inverse around the model, for one window at a time. Not thread safe: it owns
/// its buffers, so one instance serves one thread.
public final class SingSpectrogram {
    private var forward: vDSP_DFT_Setup?
    private var inverse: vDSP_DFT_Setup?
    private var window = [Float](repeating: 0, count: SingGeometry.fft)
    /// 1 / the squared window's overlap-add, per output frame.
    private var envelope = [Float](repeating: 0, count: SingGeometry.windowFrames)
    private var padded = [Float](repeating: 0, count: SingGeometry.padded)
    private var frame = [Float](repeating: 0, count: SingGeometry.fft)
    private var windowed = [Float](repeating: 0, count: SingGeometry.fft)
    private var real = [Float](repeating: 0, count: SingGeometry.half)
    private var imag = [Float](repeating: 0, count: SingGeometry.half)
    private var outReal = [Float](repeating: 0, count: SingGeometry.half)
    private var outImag = [Float](repeating: 0, count: SingGeometry.half)
    private var sum = [Float](repeating: 0, count: SingGeometry.padded)

    public init?() {
        forward = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(SingGeometry.fft), .FORWARD)
        guard let forward else { return nil }
        inverse = vDSP_DFT_zrop_CreateSetup(forward, vDSP_Length(SingGeometry.fft), .INVERSE)
        guard inverse != nil else { return nil }
        // torch.hann_window's default, periodic: the denominator is N, not N - 1.
        let n = SingGeometry.fft
        for index in 0..<n { window[index] = 0.5 * (1 - cosf(2 * Float.pi * Float(index) / Float(n))) }
        var squares = [Float](repeating: 0, count: n)
        vDSP_vsq(window, 1, &squares, 1, vDSP_Length(n))
        for t in 0..<SingGeometry.stftFrames {
            let start = t * SingGeometry.hop
            for index in 0..<n { sum[start + index] += squares[index] }
        }
        for index in 0..<SingGeometry.windowFrames { envelope[index] = 1 / sum[index + SingGeometry.pad] }
    }

    deinit {
        if let inverse { vDSP_DFT_DestroySetup(inverse) }
        if let forward { vDSP_DFT_DestroySetup(forward) }
    }

    /// Where bin `bin` of `channel` at STFT `frame` starts in the model's layout (its real part;
    /// the imaginary part follows).
    @inline(__always)
    static func offset(bin: Int, channel: Int, frame: Int) -> Int {
        ((2 * bin + channel) * SingGeometry.stftFrames + frame) * 2
    }

    /// The window's spectrum in the model's layout: `spectrum` holds `SingGeometry.spectrumCount`.
    /// `left` and `right` each hold `windowFrames` samples.
    public func analyze(left: UnsafePointer<Float>, right: UnsafePointer<Float>, into spectrum: UnsafeMutablePointer<Float>) {
        analyze(channel: 0, samples: left, into: spectrum)
        analyze(channel: 1, samples: right, into: spectrum)
    }

    private func analyze(channel: Int, samples: UnsafePointer<Float>, into spectrum: UnsafeMutablePointer<Float>) {
        let pad = SingGeometry.pad, frames = SingGeometry.windowFrames, fft = SingGeometry.fft, half = SingGeometry.half
        // Reflect padding, the edge sample itself not repeated (torch's "reflect").
        for index in 0..<frames { padded[pad + index] = samples[index] }
        for index in 1...pad {
            padded[pad - index] = samples[index]
            padded[pad + frames - 1 + index] = samples[frames - 1 - index]
        }
        guard let forward else { return }
        for t in 0..<SingGeometry.stftFrames {
            padded.withUnsafeBufferPointer { source in
                vDSP_vmul(source.baseAddress! + t * SingGeometry.hop, 1, window, 1, &frame, 1, vDSP_Length(fft))
            }
            frame.withUnsafeBufferPointer { interleaved in
                interleaved.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                    real.withUnsafeMutableBufferPointer { re in
                        imag.withUnsafeMutableBufferPointer { im in
                            var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                            vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                }
            }
            vDSP_DFT_Execute(forward, real, imag, &outReal, &outImag)
            // vDSP's real transform comes out twice the DFT, with the Nyquist bin's real part
            // where the DC bin's imaginary part would be.
            let dc = spectrum + Self.offset(bin: 0, channel: channel, frame: t)
            dc[0] = outReal[0] * 0.5
            dc[1] = 0
            let nyquist = spectrum + Self.offset(bin: half, channel: channel, frame: t)
            nyquist[0] = outImag[0] * 0.5
            nyquist[1] = 0
            for k in 1..<half {
                let bin = spectrum + Self.offset(bin: k, channel: channel, frame: t)
                bin[0] = outReal[k] * 0.5
                bin[1] = outImag[k] * 0.5
            }
        }
    }

    /// The inverse: `windowFrames` frames per channel out of a spectrum in the model's layout.
    public func synthesize(_ spectrum: UnsafePointer<Float>, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        synthesize(channel: 0, from: spectrum, into: left)
        synthesize(channel: 1, from: spectrum, into: right)
    }

    private func synthesize(channel: Int, from spectrum: UnsafePointer<Float>, into samples: UnsafeMutablePointer<Float>) {
        let pad = SingGeometry.pad, frames = SingGeometry.windowFrames, fft = SingGeometry.fft, half = SingGeometry.half
        guard let inverse else { return }
        for index in 0..<sum.count { sum[index] = 0 }
        // The inverse of a true DFT comes out N times the signal, so 1/N with the window applied again.
        var scale = 1.0 / Float(fft)
        for t in 0..<SingGeometry.stftFrames {
            real[0] = spectrum[Self.offset(bin: 0, channel: channel, frame: t)]
            imag[0] = spectrum[Self.offset(bin: half, channel: channel, frame: t)]
            for k in 1..<half {
                let bin = spectrum + Self.offset(bin: k, channel: channel, frame: t)
                real[k] = bin[0]
                imag[k] = bin[1]
            }
            vDSP_DFT_Execute(inverse, real, imag, &outReal, &outImag)
            outReal.withUnsafeMutableBufferPointer { re in
                outImag.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    frame.withUnsafeMutableBufferPointer { interleaved in
                        interleaved.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                            vDSP_ztoc(&split, 1, complex, 2, vDSP_Length(half))
                        }
                    }
                }
            }
            vDSP_vmul(frame, 1, window, 1, &windowed, 1, vDSP_Length(fft))
            let start = t * SingGeometry.hop
            sum.withUnsafeMutableBufferPointer { target in
                vDSP_vsma(windowed, 1, &scale, target.baseAddress! + start, 1, target.baseAddress! + start, 1, vDSP_Length(fft))
            }
        }
        sum.withUnsafeBufferPointer { source in
            vDSP_vmul(source.baseAddress! + pad, 1, envelope, 1, samples, 1, vDSP_Length(frames))
        }
    }
}
