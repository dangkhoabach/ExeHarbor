import CryptoKit
import Foundation

/// Builds the folder Whisky keeps its bottles in, with made-up bottles, in a temporary folder.
struct WhiskyFixture {
    /// Stands for the user's home folder.
    let home: URL
    var folder: URL { home.appendingPathComponent("Library/Containers/com.isaacmarovitz.Whisky", isDirectory: true) }

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }

    static func version(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) -> [String: Any] {
        ["major": major, "minor": minor, "patch": patch, "preRelease": "", "build": ""]
    }

    /// Whisky writes an address as a dictionary, with percent encoding.
    static func address(_ url: URL) -> [String: Any] { ["relative": url.absoluteString] }

    static func write(_ plist: [String: Any], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: file)
    }

    func writeList(_ bottles: [URL], version: [String: Any] = version(1)) throws {
        // Whisky writes these without the slash at the end.
        let paths = bottles.map { Self.address(URL(fileURLWithPath: $0.path, isDirectory: false)) }
        try Self.write(["fileVersion": version, "paths": paths], to: folder.appendingPathComponent("BottleVM.plist"))
    }

    /// A bottle folder in Whisky's own place, or in `parent`. `metadata` nil leaves out `Metadata.plist`.
    func bottle(in parent: URL? = nil, metadata: [String: Any]?) throws -> URL {
        let bottle = (parent ?? folder.appendingPathComponent("Bottles")).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: bottle.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        if let metadata { try Self.write(metadata, to: bottle.appendingPathComponent("Metadata.plist")) }
        return bottle
    }

    /// Makes an empty file, and gives its address.
    static func program(_ path: String, in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
        return file
    }

    /// What there is under the home folder: path, size, permissions, date, attributes and content of every item.
    func signature() throws -> [String] {
        let walker = FileManager.default.enumerator(atPath: home.path)
        return try (walker?.compactMap { $0 as? String } ?? []).sorted().map { path in
            let file = home.appendingPathComponent(path)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            let isFile = attributes[.type] as? FileAttributeType == .typeRegular
            let digest = isFile ? SHA256.hash(data: try Data(contentsOf: file)).description : ""
            let extended = (attributes[FileAttributeKey("NSFileExtendedAttributes")] as? [String: Any])?.keys.sorted() ?? []
            return "\(path) \(attributes[.size] ?? 0) \(attributes[.posixPermissions] ?? 0) \(attributes[.modificationDate] ?? 0) \(extended) \(digest)"
        }
    }
}
