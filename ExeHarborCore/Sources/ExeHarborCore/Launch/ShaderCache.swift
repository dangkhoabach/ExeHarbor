import Darwin
import Foundation

/// The compiled shaders a program leaves behind. DXMT keeps one folder per
/// executable name, `dxmt/<file name>`, and Metal one per bundle (the
/// program's Mac shortcut). Both sit in the per-user cache folder that
/// `getconf DARWIN_USER_CACHE_DIR` prints; macOS may empty it at any time,
/// and a program only compiles its shaders again (slower first frames).
public struct ShaderCache: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static var standard: ShaderCache? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return ShaderCache(root: URL(fileURLWithPath: path, isDirectory: true))
    }

    /// The folders of one program: DXMT's by file name, Metal's by bundle ID.
    public func folders(executableName: String, bundleID: String) -> [URL] {
        // A file name with a slash or "." would point outside the cache.
        guard !executableName.isEmpty, !executableName.contains("/"), executableName != ".", executableName != ".." else {
            return [root.appendingPathComponent(bundleID, isDirectory: true)]
        }
        return [root.appendingPathComponent("dxmt", isDirectory: true).appendingPathComponent(executableName, isDirectory: true),
                root.appendingPathComponent(bundleID, isDirectory: true)]
    }

    /// Bytes on disk of the folders (allocated size, so sparse databases count right).
    public func size(of folders: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        var total: Int64 = 0
        for folder in folders {
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { continue }
            for case let file as URL in walker {
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                total += Int64(values.totalFileAllocatedSize ?? 0)
            }
        }
        return total
    }

    /// Deletes the folders. Only while the program is not running: DXMT holds
    /// its database open.
    public func clear<Folders: Sequence<URL>>(_ folders: Folders) {
        for folder in folders where folder.path.hasPrefix(root.path) {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
