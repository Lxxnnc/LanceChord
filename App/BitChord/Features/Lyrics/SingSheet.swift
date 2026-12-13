import Sing
import SwiftUI

/// Sing: a karaoke slider over the playing song. All the way up is the vocals alone, all the way
/// down the beat alone, the middle the song as it is. Needs a 31 MB voice model, downloaded here.
struct SingSheet: View {
    @State private var sing = SingRuntime.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Sing").font(.title2.bold())
            Text("Slide up for the vocals only, down for the beat only. The sound runs about 3 seconds behind while the voice is separated, and the lyrics follow it.")
                .font(.subheadline).foregroundStyle(.secondary)
            Picker("Voice model", selection: $sing.kind) {
                Text("Light · \(sing.megabytes(of: .light)) MB").tag(SingModelFiles.Kind.light)
                Text("Full · \(sing.megabytes(of: .full)) MB").tag(SingModelFiles.Kind.full)
            }
            .pickerStyle(.segmented)
            switch sing.model {
            case .missing, .failed:
                if case .failed(let message) = sing.model {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
                Button("Download voice model (\(sing.megabytes(of: sing.kind)) MB)") { sing.download(sing.kind) }
                    .buttonStyle(.borderedProminent)
            case .downloading(let fraction):
                ProgressView(value: fraction) { Text("Downloading…") }
            case .ready:
                Toggle("Sing", isOn: $sing.enabled)
                VStack(alignment: .leading) {
                    HStack {
                        Label("Beat", systemImage: "drum")
                        Spacer()
                        Label("Vocals", systemImage: "mic")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Slider(value: $sing.level, in: 0...1)
                        .disabled(!sing.enabled)
                }
                status
                Button("Remove voice model", role: .destructive) { sing.removeModel(sing.kind) }
                    .font(.footnote)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var status: some View {
        if sing.enabled {
            switch sing.control.state {
            case .starting: Text("Starting…").font(.footnote).foregroundStyle(.secondary)
            case .failed: Text("The model could not be loaded.").font(.footnote).foregroundStyle(.red)
            case .running: Text("Running · \(sing.control.lastWindowMilliseconds) ms per 2 s").font(.footnote).foregroundStyle(.secondary)
            default: EmptyView()
            }
        }
    }
}
