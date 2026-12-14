import Foundation
import Combine
import Sing

/// Sing's switch, slider and voice model for the whole app: one control both decks share, and the
/// screens' view of it. The switch and slider are remembered between launches.
@MainActor
final class SingRuntime: ObservableObject {
    static let shared = SingRuntime()

    enum Model: Equatable {
        case missing
        case downloading(Double)
        case ready
        case failed(String)
    }

    let control: SingControl
    private let directory: URL
    private let defaults = UserDefaults.standard

    /// Each model's state, by kind; `model` is the chosen one's.
    @Published private(set) var models: [SingModelFiles.Kind: Model] = [:]
    var model: Model { models[kind] ?? .missing }

    /// Which model Sing runs: the light one is quicker, the full one cleaner.
    @Published var kind: SingModelFiles.Kind = .light {
        didSet { defaults.set(kind.rawValue, forKey: "singModel") }
    }

    @Published var enabled: Bool = false {
        didSet {
            control.isEnabled = enabled
            defaults.set(enabled, forKey: "singEnabled")
            onHeardChange?()
        }
    }

    /// 0 the beat only, 0.5 the song, 1 the vocals only.
    @Published var level: Double = 0.5 {
        didSet {
            control.level = level
            defaults.set(level, forKey: "singLevel")
        }
    }

    /// Ticks each time Sing's separated sound takes over, for the microphone's glow.
    @Published private(set) var readyPulse = 0
    /// Set by the app: republish the lock screen when the sound's delay changes.
    var onHeardChange: (() -> Void)?

    private init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("Sing", isDirectory: true)
        self.directory = directory
        let saved = UserDefaults.standard
        let chosen = SingModelFiles.Kind(rawValue: saved.string(forKey: "singModel") ?? "") ?? .light
        kind = chosen
        // The control asks for whichever model is chosen and on the phone; nil until one is.
        control = SingControl(modelURL: {
            let kind = SingModelFiles.Kind(rawValue: UserDefaults.standard.string(forKey: "singModel") ?? "") ?? .light
            let files = SingModelFiles(directory: directory, kind: kind)
            return files.isInstalled ? files.folder : nil
        })
        enabled = saved.bool(forKey: "singEnabled")
        level = saved.object(forKey: "singLevel") as? Double ?? 0.5
        control.isEnabled = enabled
        control.level = level
        for kind in SingModelFiles.Kind.allCases {
            models[kind] = SingModelFiles(directory: directory, kind: kind).isInstalled ? .ready : .missing
        }
        control.setActivationHandler { [weak self] on in
            DispatchQueue.main.async {
                guard let self else { return }
                if on {
                    self.readyPulse += 1
                    Haptics.shared.play(.toggleOn)
                }
                self.onHeardChange?()
            }
        }
    }

    func megabytes(of kind: SingModelFiles.Kind) -> Int {
        Int((Double(SingModelFiles(directory: directory, kind: kind).totalBytes) / 1_000_000).rounded())
    }

    /// How far the lyrics are held back right now, in ms.
    var lyricsShiftMs: Int {
        enabled && control.isDelaying ? Int(SingControl.delaySeconds * 1_000) : 0
    }

    func download(_ kind: SingModelFiles.Kind) {
        if case .downloading = models[kind] { return }
        models[kind] = .downloading(0)
        let files = SingModelFiles(directory: directory, kind: kind)
        Task { [weak self] in
            do {
                try await files.download { fraction in
                    Task { @MainActor in
                        if case .downloading = self?.models[kind] { self?.models[kind] = .downloading(fraction) }
                    }
                }
                self?.models[kind] = .ready
            } catch {
                self?.models[kind] = .failed(error.localizedDescription)
            }
        }
    }

    func removeModel(_ kind: SingModelFiles.Kind) {
        if kind == self.kind { enabled = false }
        SingModelFiles(directory: directory, kind: kind).remove()
        models[kind] = .missing
    }
}
