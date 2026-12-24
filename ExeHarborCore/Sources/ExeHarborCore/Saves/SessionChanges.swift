import Foundation

/// Finds where a game keeps its saves by looking at what was written while it ran.
public enum SessionChanges {
    public struct Found: Sendable, Equatable {
        public var folder: SaveFolder
        /// Of everything in it that a backup would hold, not only of what changed.
        public var bytes: Int
    }

    /// Folders of other things than games in a Windows profile.
    static let foreign: Set<String> = ["steam", "microsoft", "temp", "crashreportclient", "nvidia", "nvidia corporation", "amd", "intel",
                                       "packages", "programs", "unrealengine", "squirreltemp", "wine", "cef"]

    /// The folders in which files were written between `start` and `end`: those of the Windows
    /// profiles, of Steam's `userdata`, and of the game's own folder. Files right in a root
    /// belong to nobody that could be told. Reads attributes only, off the main thread.
    public static func folders(in prefix: URL, steam: [SaveFolder] = [], game: URL? = nil, from start: Date, to end: Date) -> [Found] {
        let run = start.addingTimeInterval(-2)...max(start, end).addingTimeInterval(2)
        var candidates: [SaveFolder] = []
        for root in SaveRoots.folders(in: prefix) {
            for folder in subfolders(of: root.url) where !foreign.contains(folder.lastPathComponent.lowercased()) {
                // Unity's: the company, then the game.
                let inner = root.root == .localLow ? subfolders(of: folder) : []
                candidates += (inner.isEmpty ? [folder] : inner).map { SaveFolder(root: root.root, url: $0) }
            }
        }
        candidates += steam
        if let game { candidates += subfolders(of: game).map { SaveFolder(root: .game, url: $0) } }
        return candidates.compactMap { folder in
            guard let changed = try? SaveFiles(in: folder.url, changed: run), !changed.files.isEmpty,
                  let all = try? SaveFiles(in: folder.url) else { return nil }
            return Found(folder: folder, bytes: all.bytes)
        }
    }

    /// Named below `folder` as it was given, not by where a link on the way to it leads.
    private static func subfolders(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            .filter { !SaveFiles.isPassedOver(folder: $0) }.map { folder.appendingPathComponent($0, isDirectory: true) }
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }
}
