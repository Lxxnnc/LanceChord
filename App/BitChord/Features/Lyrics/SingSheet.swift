import Sing
import SwiftUI

/// Sing: a karaoke slider over the playing song. All the way up is the vocals alone, all the way
/// down the beat alone, the middle the song as it is. Needs a 31 MB voice model, downloaded here.
struct SingSheet: View {
    @ObservedObject private var sing = SingRuntime.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Sing").font(.title2.bold())
            Text("Slide up for the vocals only, down for the beat only. The sound runs about 2.6 seconds behind while the voice is separated, and the lyrics follow it.")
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
                Button { sing.download(sing.kind) } label: {
                    Text("Download voice model · \(sing.megabytes(of: sing.kind)) MB")
                        .font(.headline)
                        .foregroundStyle(Color.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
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
                Button(role: .destructive) { sing.removeModel(sing.kind) } label: {
                    Text("Remove voice model").font(.footnote).foregroundStyle(Color.red)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var status: some View {
            // Read once a second: the audio side changes state on its own threads.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading, spacing: 4) {
                    if !sing.enabled { Text("Sing is off. Turn the switch on.").foregroundStyle(.orange) }
                    switch sing.control.state {
                    case .needsModel: Text("The voice model is not on the phone.").foregroundStyle(.red)
                    case .starting: Text("Starting…").foregroundStyle(.secondary)
                    case .failed: Text("The model could not be loaded.").foregroundStyle(.red)
                    case .running: Text("Running · \(sing.control.lastWindowMilliseconds) ms per 2 s").foregroundStyle(.secondary)
                    case .idle: Text("Waiting for a song to play. Slide away from the middle.").foregroundStyle(.secondary)
                    }
                    Text(sing.control.report).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                }
                .font(.footnote)
            }
    }
}
