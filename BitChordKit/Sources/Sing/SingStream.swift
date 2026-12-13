import AVFoundation
import Foundation

/// Sing on one deck's audio: the vocals of the song turned up or down by the slider, in real time.
///
/// The model needs two seconds of the song at once, so the sound is held back (``SingControl/delaySeconds``)
/// while a background thread separates overlapping windows of what has come in; the audio thread
/// only copies samples between rings and mixes. Where the vocals aren't ready in time the song
/// plays as it is. While Sing is off, or the slider is at the middle, the audio isn't touched and
/// isn't delayed. iOS addition with no Android counterpart.
///
/// Threading: ``process(left:right:frames:sourceFramePosition:)``, ``configure(sampleRate:)`` and
/// ``reset()`` come from the audio thread and never wait; everything else runs on the separation
/// thread, which talks to the audio thread through ring buffers and atomic positions.
public final class SingStream: @unchecked Sendable {
    /// Windows last two seconds and start every 1.5 s, so each frame of the song is in one or two
    /// of them and the 0.5 s overlap fades from one into the next.
    static let windowSeconds = 2.0
    static let hopSeconds = 1.5
    /// The rings hold this much at the highest rate taken, 48 kHz, whatever the item's own.
    static let ringSeconds = 14.0
    static let maximumRate = 48_000.0
    static let ringFrames = Int(ringSeconds * maximumRate)

    private let control: SingControl

    // Audio thread's.
    private var sampleRate = 0.0
    private var delay = 0
    private let dryL: UnsafeMutablePointer<Float>
    private let dryR: UnsafeMutablePointer<Float>
    private let voiceL: UnsafeMutablePointer<Float>
    private let voiceR: UnsafeMutablePointer<Float>
    private var position = 0
    private var wasActive = false
    private var lastSource: Int64?
    private var lastFrames = 0
    /// False while the model is still loading: the song plays on as it was until it is ready.
    private var delayActive = false
    /// Where in the stream the held-back sound begins: 0 from a start, the moment the model was
    /// ready when it came up mid-song (what plays before that was already heard).
    private var activationPosition = 0

    // Shared with the separation thread.
    private let rateWord = SingWord(0)
    private let inPosition = SingWord(0)
    private let voiceReady = SingWord(0)
    private let epoch = SingWord(0)
    private let layout = SingWord(0)
    private let generation = SingWord(0)
    private var started = false
    private let startLock = NSLock()

    public init(control: SingControl) {
        self.control = control
        func ring() -> UnsafeMutablePointer<Float> {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: Self.ringFrames)
            pointer.initialize(repeating: 0, count: Self.ringFrames)
            return pointer
        }
        dryL = ring(); dryR = ring(); voiceL = ring(); voiceR = ring()
    }

    deinit {
        generation.add(1)
        for pointer in [dryL, dryR, voiceL, voiceR] { pointer.deallocate() }
    }

    // MARK: - Audio thread

    /// The format changed. A rate the rings can't hold leaves the audio alone.
    public func configure(sampleRate rate: Double) {
        let usable = rate > 0 && rate <= Self.maximumRate ? rate : 0
        if usable != sampleRate {
            sampleRate = usable
            delay = Int(usable * SingControl.delaySeconds)
            rateWord.store(Int64(bitPattern: usable.bitPattern))
            control.tapRate.store(Int64(usable))
            layout.add(1)
        }
        reset()
    }

    /// The stream restarted (a seek, a new item): what was held back no longer belongs to it.
    public func reset() {
        position = 0
        // A song always starts playing as it is; the held-back sound begins once the voice is ready.
        delayActive = false
        activationPosition = 0
        control.isActive = delayActive
        lastSource = nil
        epoch.add(1)
        inPosition.store(0)
        voiceReady.store(0)
    }

    /// Mixes `frames` frames of stereo in place. `sourceFramePosition` is where the first of them
    /// sits in the item, when the tap knows, which is how a seek is told from the next buffer.
    public func process(
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int, sourceFramePosition: Int64?
    ) {
        control.framesSeen.add(Int64(frames))
        guard sampleRate > 0 else { return }
        let mix = SingMix(level: control.level)
        let active = control.isEnabled && !mix.isTransparent
        if !active {
            if wasActive {
                wasActive = false
                reset()
            }
            if control.state == .running || control.state == .starting { control.state = .idle }
            control.isActive = false
            return
        }
        if !wasActive {
            wasActive = true
            reset()
            startWorker()
        }
        if let source = sourceFramePosition {
            if let last = lastSource {
                let jump = source - last - Int64(lastFrames)
                let slack = Int64(sampleRate * 0.5)
                // Forward by more than the buffer's own speed-up, or back at all: a seek.
                if jump > Int64(lastFrames) * 2 + slack || jump < -Int64(lastFrames) - slack { reset() }
            }
            lastSource = source
            lastFrames = frames
        }
        let capacity = Self.ringFrames
        let base = position
        for index in 0..<frames {
            let slot = (base + index) % capacity
            dryL[slot] = left[index]
            dryR[slot] = right[index]
        }
        position = base + frames
        inPosition.store(Int64(position))
        let ready = Int(voiceReady.load())
        if !delayActive {
            guard ready > 0, control.state == .running else { return }
            delayActive = true
            activationPosition = base
            control.isActive = true
        }
        let vocalsGain = mix.vocalsGain, beatGain = mix.beatGain
        for index in 0..<frames {
            let at = base + index - delay
            // Before the song's own start the live sound stays, never silence.
            if at < 0 { continue }
            let slot = at % capacity
            let songL = dryL[slot], songR = dryR[slot]
            if at < ready {
                let vL = voiceL[slot], vR = voiceR[slot]
                left[index] = vocalsGain * vL + beatGain * (songL - vL)
                right[index] = vocalsGain * vR + beatGain * (songR - vR)
            } else {
                left[index] = songL
                right[index] = songR
            }
        }
    }

    // MARK: - Separation thread

    private func startWorker() {
        startLock.lock()
        defer { startLock.unlock() }
        guard !started else { return }
        started = true
        let mine = generation.add(1)
        let thread = Thread { [self] in work(generation: mine) }
        thread.name = "Sing"
        thread.qualityOfService = .userInitiated
        thread.stackSize = 4 << 20
        thread.start()
    }

    private func work(generation mine: Int64) {
        var separator: SingSeparator?
        var loadedURL: URL?
        var localEpoch = Int64(-1), localLayout = Int64(-1)
        var nextStart = 0
        var first = true
        var failures = 0
        var rate = 0.0
        var resampler: SingResampler?
        let window = SingGeometry.windowFrames
        var songL = [Float](repeating: 0, count: window), songR = songL
        var voiceBufferL = songL, voiceBufferR = songL
        // At the tap's rate, which can be a window longer than the model's.
        var tapL: [Float] = [], tapR: [Float] = [], accL: [Float] = [], accR: [Float] = []
        var outL: [Float] = [], outR: [Float] = []
        let capacity = Self.ringFrames

        while generation.load() == mine {
            guard control.isEnabled, !SingMix(level: control.level).isTransparent else {
                Thread.sleep(forTimeInterval: 0.1)
                continue
            }
            if control.state != .running, control.state != .failed { control.state = .starting }
            let wanted = control.modelURL
            if separator != nil, wanted != loadedURL { separator = nil }
            if separator == nil {
                guard let url = wanted else {
                    control.state = .needsModel
                    Thread.sleep(forTimeInterval: 0.5)
                    continue
                }
                do {
                    control.setError("loading the model…")
                    let loadStart = CFAbsoluteTimeGetCurrent()
                    separator = try SingSeparator(modelURL: url)
                    control.setError(String(format: "model loaded in %.1f s", CFAbsoluteTimeGetCurrent() - loadStart))
                    loadedURL = url
                    failures = 0
                } catch {
                    failures += 1
                    control.setError("load: \(error)")
                    control.state = .failed
                    Thread.sleep(forTimeInterval: min(5, Double(failures)))
                    continue
                }
            }
            if layout.load() != localLayout {
                localLayout = layout.load()
                rate = Double(bitPattern: UInt64(bitPattern: rateWord.load()))
                guard rate > 0 else {
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                }
                resampler = rate == Double(SingGeometry.sampleRate) ? nil : SingResampler(from: rate, to: Double(SingGeometry.sampleRate))
                let size = Int((Self.windowSeconds * rate).rounded()) + 8
                tapL = [Float](repeating: 0, count: size); tapR = tapL
                accL = tapL; accR = tapL
                outL = tapL; outR = tapL
                localEpoch = -1
            }
            guard rate > 0, let model = separator else { continue }
            let needed = Int((Self.windowSeconds * rate).rounded())
            let hop = Int((Self.hopSeconds * rate).rounded())
            let tapOverlap = needed - hop
            if epoch.load() != localEpoch {
                localEpoch = epoch.load()
                nextStart = 0
                first = true
                for index in 0..<accL.count { accL[index] = 0; accR[index] = 0 }
            }
            if control.state != .running { control.state = .starting }
            let available = Int(inPosition.load())
            guard available - nextStart >= needed else {
                if control.windowsDone.load() == 0 { control.setError("collecting audio \(available - nextStart)/\(needed)") }
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }
            // The window has fallen out of the ring: skip ahead rather than read what was overwritten.
            if available - nextStart > capacity - needed - Int(rate * SingControl.delaySeconds) {
                nextStart = max(0, (available - needed) / hop * hop)
                first = true
                for index in 0..<accL.count { accL[index] = 0; accR[index] = 0 }
                voiceReady.store(Int64(nextStart))
                continue
            }
            let began = CFAbsoluteTimeGetCurrent()
            for index in 0..<needed {
                let slot = (nextStart + index) % capacity
                tapL[index] = dryL[slot]
                tapR[index] = dryR[slot]
            }
            if let resampler {
                guard resampler.down(left: tapL, right: tapR, count: needed, intoLeft: &songL, intoRight: &songR, capacity: window) else {
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                }
            } else {
                for index in 0..<window { songL[index] = tapL[index]; songR[index] = tapR[index] }
            }
            do {
                try songL.withUnsafeBufferPointer { l in
                    try songR.withUnsafeBufferPointer { r in
                        try voiceBufferL.withUnsafeMutableBufferPointer { vl in
                            try voiceBufferR.withUnsafeMutableBufferPointer { vr in
                                try model.separate(
                                    left: l.baseAddress!, right: r.baseAddress!,
                                    vocalsLeft: vl.baseAddress!, vocalsRight: vr.baseAddress!)
                            }
                        }
                    }
                }
            } catch {
                failures += 1
                control.setError("separate: \(error)")
                control.state = .failed
                if failures > 3 { separator = nil }
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }
            // Back to the tap's rate.
            if let resampler {
                guard resampler.up(left: voiceBufferL, right: voiceBufferR, count: window, intoLeft: &outL, intoRight: &outR, capacity: needed) != nil else {
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                }
            } else {
                for index in 0..<window { outL[index] = voiceBufferL[index]; outR[index] = voiceBufferR[index] }
            }
            // Overlap-add: the first overlap fades in (but the first window of a stream, which has
            // nothing before it, doesn't), the last fades out.
            for index in 0..<needed {
                var weight: Float = 1
                if index < tapOverlap, !first {
                    let fade = sinf(.pi / 2 * (Float(index) + 0.5) / Float(tapOverlap))
                    weight = fade * fade
                } else if index >= hop {
                    let fade = sinf(.pi / 2 * (Float(needed - 1 - index) + 0.5) / Float(tapOverlap))
                    weight = fade * fade
                }
                accL[index] += weight * outL[index]
                accR[index] += weight * outR[index]
            }
            guard epoch.load() == localEpoch else { continue }
            // The first `hop` frames are final: no later window reaches them.
            for index in 0..<hop {
                let slot = (nextStart + index) % capacity
                voiceL[slot] = accL[index]
                voiceR[slot] = accR[index]
            }
            voiceReady.store(Int64(nextStart + hop))
            if epoch.load() != localEpoch { voiceReady.store(0) }
            // The tail waits for the next window to be added to it.
            for index in 0..<tapOverlap {
                accL[index] = accL[index + hop]
                accR[index] = accR[index + hop]
            }
            for index in tapOverlap..<accL.count { accL[index] = 0; accR[index] = 0 }
            nextStart += hop
            first = false
            failures = 0
            control.lastWindowMilliseconds = Int((CFAbsoluteTimeGetCurrent() - began) * 1000)
            control.windowsDone.add(1)
            control.setError("")
            control.state = .running
        }
    }
}

/// The model takes 44.1 kHz; the tap can deliver 48 kHz. Windows are converted on the separation
/// thread, never on the audio thread.
final class SingResampler {
    private let toModel: AVAudioConverter?
    private let toTap: AVAudioConverter?
    private let tapFormat: AVAudioFormat
    private let modelFormat: AVAudioFormat

    init?(from tapRate: Double, to modelRate: Double) {
        guard let tap = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: tapRate, channels: 2, interleaved: false),
              let model = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: modelRate, channels: 2, interleaved: false)
        else { return nil }
        tapFormat = tap
        modelFormat = model
        toModel = AVAudioConverter(from: tap, to: model)
        toTap = AVAudioConverter(from: model, to: tap)
        guard toModel != nil, toTap != nil else { return nil }
    }

    /// `count` frames at the tap's rate into `capacity` frames at the model's, padded with silence
    /// or cut to fit. False when the conversion failed.
    func down(left: [Float], right: [Float], count: Int, intoLeft: inout [Float], intoRight: inout [Float], capacity: Int) -> Bool {
        convert(toModel, from: tapFormat, to: modelFormat, left: left, right: right, count: count,
                intoLeft: &intoLeft, intoRight: &intoRight, capacity: capacity) != nil
    }

    /// The reverse, `count` frames at the model's rate into `capacity` frames at the tap's.
    func up(left: [Float], right: [Float], count: Int, intoLeft: inout [Float], intoRight: inout [Float], capacity: Int) -> Int? {
        convert(toTap, from: modelFormat, to: tapFormat, left: left, right: right, count: count,
                intoLeft: &intoLeft, intoRight: &intoRight, capacity: capacity)
    }

    private func convert(
        _ converter: AVAudioConverter?, from source: AVAudioFormat, to target: AVAudioFormat,
        left: [Float], right: [Float], count: Int, intoLeft: inout [Float], intoRight: inout [Float], capacity: Int
    ) -> Int? {
        guard let converter,
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(count)),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(capacity + 4096))
        else { return nil }
        input.frameLength = AVAudioFrameCount(count)
        guard let channels = input.floatChannelData else { return nil }
        for index in 0..<count {
            channels[0][index] = left[index]
            channels[1][index] = right[index]
        }
        converter.reset()
        var given = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, outStatus in
            if given {
                outStatus.pointee = .endOfStream
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, let produced = output.floatChannelData else { return nil }
        let frames = Int(output.frameLength)
        for index in 0..<capacity {
            let available = index < frames
            if index < intoLeft.count { intoLeft[index] = available ? produced[0][index] : 0 }
            if index < intoRight.count { intoRight[index] = available ? produced[1][index] : 0 }
        }
        return frames
    }
}
