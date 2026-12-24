import Foundation

/// The files of a folder of saves that count: without the logs, caches, crash reports and
/// temporary files games keep beside them, which are neither copied nor touched.
struct SaveFiles: Equatable {
    struct File: Equatable {
        /// Within the folder.
        var path: String
        var bytes: Int
        var modified: Date
    }

    /// By their path as Windows tells them apart, without upper and lower case.
    var files: [String: File] = [:]
    /// Folders on the way to them and empty ones, parents first.
    var folders: [String] = []

    var bytes: Int { files.values.reduce(0) { $0 + $1.bytes } }

    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    static func isPassedOver(folder name: String) -> Bool {
        let name = name.lowercased()
        return ["log", "logs", "temp", "tmp"].contains(name) || name.contains("cache") || name.hasPrefix("crash")
    }

    static func isPassedOver(file name: String) -> Bool {
        let name = name.lowercased()
        return [".log", ".dmp", ".mdmp", ".tmp"].contains(where: name.hasSuffix) || name == ".ds_store"
    }

    /// Throws when a part of it cannot be read, so a copy never misses files without a word.
    /// - Parameter changed: only files last written in it.
    init(in folder: URL, changed: ClosedRange<Date>? = nil) throws {
        let folder = folder.resolvingSymlinksInPath()
        _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var failure: (any Error)?
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), errorHandler: {
            failure = $1
            return false
        }) else { return }
        for case let url as URL in walker {
            let name = url.lastPathComponent, values = try url.resourceValues(forKeys: keys)
            let path = url.pathComponents.suffix(walker.level).joined(separator: "/")
            if values.isDirectory == true {
                if Self.isPassedOver(folder: name) { walker.skipDescendants() } else { folders.append(path) }
            } else if !Self.isPassedOver(file: name) {
                let modified = values.contentModificationDate ?? .distantPast
                if let changed, !changed.contains(modified) { continue }
                files[Self.key(path)] = File(path: path, bytes: values.isSymbolicLink == true ? 0 : values.fileSize ?? 0, modified: modified)
            }
        }
        if let failure { throw failure }
    }

    /// Same files of the same size, written at the same time. Two seconds apart is the same
    /// time: a disk of another format keeps it no finer.
    func matches(_ other: SaveFiles) -> Bool {
        files.count == other.files.count && files.allSatisfy { key, file in
            other.files[key].map { $0.bytes == file.bytes && abs($0.modified.timeIntervalSince(file.modified)) <= 2 } ?? false
        }
    }
}
