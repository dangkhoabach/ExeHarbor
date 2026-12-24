import Foundation

/// Unpacks a mod with the Mac's own bsdtar, which reads zip, 7z and most rar files.
public enum ModArchive {
    public enum Failure: Error, Equatable {
        case password
        /// With what bsdtar said.
        case unreadable(String)
        /// An entry that points out of its folder, or a link.
        case unsafe(String)
        case empty
    }

    /// `file` is an archive, or a folder already unpacked. `folder` is new, and gone again when it fails.
    public static func extract(_ file: URL, to folder: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var isFolder: ObjCBool = false
            if fm.fileExists(atPath: file.path, isDirectory: &isFolder), isFolder.boolValue {
                for name in try fm.contentsOfDirectory(atPath: file.path) {
                    try fm.copyItem(at: file.appendingPathComponent(name), to: folder.appendingPathComponent(name))
                }
            } else {
                let names = try await run(["-tf", file.path])
                if let bad = names.split(whereSeparator: \.isNewline).first(where: { leavesItsFolder(String($0)) }) { throw Failure.unsafe(String(bad)) }
                // Some password (it takes no empty one), or it would ask for one.
                _ = try await run(["-xf", file.path, "-C", folder.path, "--no-same-permissions", "--no-same-owner", "--passphrase", "none"])
            }
            try check(folder)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    static func leavesItsFolder(_ entry: String) -> Bool {
        let parts = entry.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        return parts.first == "" || parts.contains("..") || parts.first?.last == ":"
    }

    /// Names in UTF-8, or bsdtar gives up on one that is not ASCII.
    private static func run(_ arguments: [String]) async throws -> String {
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/bsdtar"), arguments, environment: ["LC_ALL": "en_US.UTF-8"])
        guard result.status != 0 else { return result.output }
        let text = result.output.lowercased()
        if ["passphrase", "encrypt", "password"].contains(where: text.contains) { throw Failure.password }
        throw Failure.unreadable(result.output.split(whereSeparator: \.isNewline).first { $0.hasPrefix("bsdtar:") }.map { String($0.dropFirst(8)) } ?? "")
    }

    /// Windows mods hold no links; one could lead a file out of the game's folder.
    private static func check(_ folder: URL) throws {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey]
        var hasFile = false
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) ?? .init() {
            let values = try url.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true { throw Failure.unsafe(url.lastPathComponent) }
            if values.isDirectory != true { hasFile = true }
        }
        if !hasFile { throw Failure.empty }
    }
}
