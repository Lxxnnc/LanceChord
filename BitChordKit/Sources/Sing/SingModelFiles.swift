import CryptoKit
import Foundation

/// The voice model on the phone: the light Mel-band separator (the vocals of HiDolen's
/// Mini-BS-RoFormer-18M, MIT, exported in float16 for Core ML by the Vitrine project), the five
/// files of a compiled model, each kept only once its size and SHA-256 are the ones pinned here.
/// About 31 MB. iOS addition with no Android counterpart.
public struct SingModelFiles: Sendable {
    public struct File: Sendable, Equatable {
        public let path: String
        public let size: Int
        public let sha256: String
    }

    public static let folderName = "separator-light.mlmodelc"
    static let repository = URL(string: "https://huggingface.co/My-Name-Is-Jeff/vitrine-sing/resolve/main/")!

    public static let light: [File] = [
        File(path: "metadata.json", size: 2383, sha256: "757200c870bd4c5e5b70130c9edbd60029bd81c779b504c57ddcd624597f30e9"),
        File(path: "coremldata.bin", size: 484, sha256: "e533e0c22c3f185e5b8871d2b897111e64420736daa7dc7c239206ca2519d428"),
        File(path: "analytics/coremldata.bin", size: 243, sha256: "205b1d1d16603c69b4abdfa54b29df71164a16ca4f16a1cf436e7e33ce0b1407"),
        File(path: "model.mil", size: 715_945, sha256: "d3b62a7972344d1a8eec5de8a21130a19272738bce1135871d8bab098585a841"),
        File(path: "weights/weight.bin", size: 30_040_968, sha256: "ad460549f68898eab7fe946e9675efaa2551d37b93f73796958c73d4881897fc"),
    ]

    public enum DownloadError: Error, Equatable {
        case badAnswer(String)
        case checksum(String)
    }

    public let folder: URL
    private let files: [File]
    private let session: URLSession

    /// `directory` holds the model's folder; the app passes its Application Support.
    public init(directory: URL, files: [File] = SingModelFiles.light, session: URLSession = .shared) {
        self.folder = directory.appendingPathComponent(Self.folderName, isDirectory: true)
        self.files = files
        self.session = session
    }

    /// Whether every file is there at its pinned size (the checksum was checked as it came in).
    public var isInstalled: Bool {
        files.allSatisfy { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.path).path)[.size]) as? Int
            return size == file.size
        }
    }

    public var totalBytes: Int { files.reduce(0) { $0 + $1.size } }

    public func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Downloads what is missing, one file at a time, `progress` told the share done (0 to 1).
    /// A file that doesn't match its pin is thrown away. Cancelling keeps the files already in.
    public func download(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        var done = 0
        for file in files {
            try Task.checkCancellation()
            let target = folder.appendingPathComponent(file.path)
            if let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size]) as? Int, size == file.size {
                done += file.size
                progress(Double(done) / Double(totalBytes))
                continue
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let url = Self.repository.appendingPathComponent("\(Self.folderName)/\(file.path)")
            let (location, response) = try await session.download(from: url)
            defer { try? FileManager.default.removeItem(at: location) }
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                throw DownloadError.badAnswer(file.path)
            }
            guard try Self.sha256(of: location) == file.sha256 else { throw DownloadError.checksum(file.path) }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: location, to: target)
            done += file.size
            progress(Double(done) / Double(totalBytes))
        }
    }

    /// The file's SHA-256, read a megabyte at a time: the weights are too big to read whole.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
