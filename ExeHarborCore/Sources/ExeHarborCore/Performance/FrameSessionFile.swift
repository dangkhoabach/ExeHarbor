import Foundation

/// The frame times of one run on disk: the HUD's own lines, written as they come and
/// compressed once the run is over. Kept as they are, they can be read again by a later version.
public struct FrameSessionFile: Sendable {
    /// `Sessions/<program>/<session>.hud.z`.
    public let url: URL

    public init(session: UUID, program: UUID, storage: StorageLayout) {
        url = storage.frameSessions(of: program).appendingPathComponent("\(session.uuidString).hud.z")
    }

    /// The run still going.
    private var open: URL { url.deletingPathExtension() }

    public func append(_ lines: [Data]) throws {
        guard !lines.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: open.path) {
            try FileManager.default.createDirectory(at: open.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: open.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: open)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: lines.reduce(into: Data()) { $0 += $1 + [FrameLog.newline] })
    }

    /// Compresses what was written and reads it; nil when nothing was.
    public func finish() throws -> FrameTimeline? {
        guard let data = FileManager.default.contents(atPath: open.path) else { return nil }
        try (data as NSData).compressed(using: .zlib).write(to: url, options: .atomic)
        try FileManager.default.removeItem(at: open)
        return FrameTimeline(FrameLog.frames(in: data))
    }

    public func read() throws -> FrameTimeline {
        let data = try (NSData(contentsOf: url)).decompressed(using: .zlib) as Data
        return FrameTimeline(FrameLog.frames(in: data))
    }

    public func remove() {
        for file in [url, open] { try? FileManager.default.removeItem(at: file) }
    }

    /// Runs that were still being written when ExeHarbor last ended, which nothing lists.
    public static func removeUnfinished(in storage: StorageLayout) {
        let fm = FileManager.default
        for program in (try? fm.contentsOfDirectory(at: storage.frameSessions, includingPropertiesForKeys: nil)) ?? [] {
            for file in (try? fm.contentsOfDirectory(at: program, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "hud" {
                try? fm.removeItem(at: file)
            }
        }
    }
}
