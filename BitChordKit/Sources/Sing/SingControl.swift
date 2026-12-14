import Darwin
import Foundation

/// A 64-bit word shared between the audio thread, the separation thread and the main actor, read
/// and written with barriers and never a lock (libkern's OSAtomic functions, which deploy to the
/// package's iOS 17 where `Synchronization.Atomic` does not).
final class SingWord: @unchecked Sendable {
    private let cell: UnsafeMutablePointer<Int64>

    init(_ value: Int64 = 0) {
        cell = .allocate(capacity: 1)
        cell.initialize(to: value)
    }

    deinit { cell.deallocate() }

    @inline(__always)
    func load() -> Int64 { OSAtomicAdd64Barrier(0, cell) }

    @inline(__always)
    func store(_ value: Int64) {
        while true {
            let current = load()
            if OSAtomicCompareAndSwap64Barrier(current, value, cell) { return }
        }
    }

    @inline(__always)
    @discardableResult
    func add(_ delta: Int64) -> Int64 { OSAtomicAdd64Barrier(delta, cell) }
}

/// What Sing is doing, for the screen that switches it on.
public enum SingState: Int, Sendable {
    /// Off, or the song is at the level that needs no separating.
    case idle
    /// The voice model is not on the phone yet.
    case needsModel
    /// The model is loading, or the first two seconds are still coming in.
    case starting
    /// The song plays with its vocals and its beat set by the slider.
    case running
    /// The model could not be loaded.
    case failed
}

/// The one place the switch, the slider and the state of Sing live, shared by both decks' streams
/// and read by the screens. Every member can be used from any thread.
public final class SingControl: @unchecked Sendable {
    /// How far the sound is held back while the model works: two seconds for a window of the song
    /// to be in, and a second for the model to answer. The lyrics are shifted by the same amount.
    public static let delaySeconds = 2.6

    private let enabledWord = SingWord(0)
    private let levelWord = SingWord(Int64(bitPattern: SingMix.balanced.bitPattern))
    private let stateWord = SingWord(Int64(SingState.idle.rawValue))
    private let millisecondsWord = SingWord(0)
    private let activeWord = SingWord(0)
    let framesSeen = SingWord(0)
    let windowsDone = SingWord(0)
    let tapRate = SingWord(0)
    private let errorLock = NSLock()
    private var errorText = ""

    /// The last thing that went wrong, for the screen that switches Sing on.
    public var lastError: String {
        errorLock.lock(); defer { errorLock.unlock() }
        return errorText
    }

    public func setError(_ text: String) {
        errorLock.lock(); errorText = text; errorLock.unlock()
    }

    /// What the stream has seen, in a line: whether the tap feeds it, at what rate, and how many
    /// windows the model has answered.
    public var report: String {
        "tap \(tapRate.load()) Hz · \(framesSeen.load() / 1_000)k frames · \(windowsDone.load()) windows"
            + (lastError.isEmpty ? "" : " · \(lastError)")
    }
    private let modelLocation: @Sendable () -> URL?

    /// `modelURL` is asked when Sing needs the model: nil while it isn't downloaded.
    public init(modelURL: @escaping @Sendable () -> URL?) {
        modelLocation = modelURL
    }

    public var isEnabled: Bool {
        get { enabledWord.load() != 0 }
        set { enabledWord.store(newValue ? 1 : 0) }
    }

    /// The slider: 0 the beat only, 0.5 the song, 1 the vocals only.
    public var level: Double {
        get { Double(bitPattern: UInt64(bitPattern: levelWord.load())) }
        set { levelWord.store(Int64(bitPattern: SingMix(level: newValue).level.bitPattern)) }
    }

    public internal(set) var state: SingState {
        get { SingState(rawValue: Int(stateWord.load())) ?? .idle }
        set { stateWord.store(Int64(newValue.rawValue)) }
    }

    /// What the last window took the model, for the log and the screen.
    public internal(set) var lastWindowMilliseconds: Int {
        get { Int(millisecondsWord.load()) }
        set { millisecondsWord.store(Int64(newValue)) }
    }

    /// Whether the audio is being held back, so the lyrics should be too.
    public var isDelaying: Bool { isEnabled && activeWord.load() != 0 }

    /// Set by the stream: the sound is being held back now, not still playing as it was while the
    /// model loads.
    var isActive: Bool {
        get { activeWord.load() != 0 }
        set {
            let changed = (activeWord.load() != 0) != newValue
            activeWord.store(newValue ? 1 : 0)
            if changed { activationLock.lock(); let tell = onActivationChange; activationLock.unlock(); tell?(newValue) }
        }
    }

    private let activationLock = NSLock()
    private var onActivationChange: (@Sendable (Bool) -> Void)?

    /// Called, from any thread, when the sound starts or stops being held back.
    public func setActivationHandler(_ handler: (@Sendable (Bool) -> Void)?) {
        activationLock.lock(); onActivationChange = handler; activationLock.unlock()
    }

    var modelURL: URL? { modelLocation() }
}
