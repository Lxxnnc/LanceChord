import Foundation
import Observation
import Sing

/// Sing's switch, slider and voice model for the whole app: one control both decks share, and the
/// screens' view of it. The switch and slider are remembered between launches.
@MainActor
@Observable
final class SingRuntime {
    static let shared = SingRuntime()

    enum Model: Equatable {
        case missing
        case downloading(Double)
        case ready
        case failed(String)
    }

    @ObservationIgnored let control: SingControl
    @ObservationIgnored private let files: SingModelFiles
    @ObservationIgnored private let defaults = UserDefaults.standard

    private(set) var model: Model

    var enabled: Bool {
        didSet {
            control.isEnabled = enabled
            defaults.set(enabled, forKey: "singEnabled")
        }
    }

    /// 0 the beat only, 0.5 the song, 1 the vocals only.
    var level: Double {
        didSet {
            control.level = level
            defaults.set(level, forKey: "singLevel")
        }
    }

    private init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let files = SingModelFiles(directory: base.appendingPathComponent("Sing", isDirectory: true))
        self.files = files
        control = SingControl(modelURL: { files.isInstalled ? files.folder : nil })
        model = files.isInstalled ? .ready : .missing
        let saved = UserDefaults.standard
        enabled = saved.bool(forKey: "singEnabled")
        level = saved.object(forKey: "singLevel") as? Double ?? 0.5
        control.isEnabled = enabled
        control.level = level
    }

    var megabytes: Int { Int((Double(files.totalBytes) / 1_000_000).rounded()) }

    /// How far the lyrics are held back right now, in ms.
    var lyricsShiftMs: Int {
        enabled && control.isDelaying ? Int(SingControl.delaySeconds * 1_000) : 0
    }

    func download() {
        if case .downloading = model { return }
        model = .downloading(0)
        let files = files
        Task { [weak self] in
            do {
                try await files.download { fraction in
                    Task { @MainActor in
                        if case .downloading = self?.model { self?.model = .downloading(fraction) }
                    }
                }
                self?.model = .ready
            } catch {
                self?.model = .failed(error.localizedDescription)
            }
        }
    }

    func removeModel() {
        enabled = false
        files.remove()
        model = .missing
    }
}
