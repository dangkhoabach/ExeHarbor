import Darwin
import Foundation

/// What becomes of everything in the folders of a prefix when it is brought into a new environment.
/// The programs and what belongs to the user come over, Windows' own part stays behind: the
/// environment has its own, made for its engine. Every file is in one of the lists, or in a folder
/// that is. Only read, and never past a link: in a prefix one leads to the whole disk.
public struct PrefixSurvey: Sendable, Equatable {
    /// A file or folder that is copied as a whole.
    public struct Item: Sendable, Equatable {
        /// Within the prefix, as in `drive_c/Program Files/Example App`.
        public var path: String
        /// Within the environment. Another one than `path` in the user's profile.
        public var destination: String
        public var files = 0
        public var bytes = 0
    }

    public enum Reason: Sendable, Equatable {
        /// Windows' own files, which the environment has from its engine.
        case windows
        /// The environment has a file at this place, which is kept.
        case alreadyThere
        case temporary
        /// A link to a folder of the Mac, such as Documents: what is in there is not part of the prefix.
        case sharedWithMac
        /// The profile of another user.
        case otherProfile
    }

    public struct Left: Sendable, Equatable {
        public var path: String
        public var reason: Reason
    }

    /// A link that leads somewhere else, which is not followed.
    public struct Link: Sendable, Equatable {
        public var path: String
        public var target: String
    }

    /// A drive letter besides C: and Z:.
    public struct Drive: Sendable, Equatable {
        public var letter: String
        public var target: URL
        /// The folder is there, as it is not on a disk that is not connected.
        public var isThere: Bool
    }

    public private(set) var items: [Item] = []
    public private(set) var left: [Left] = []
    public private(set) var links: [Link] = []
    public private(set) var drives: [Drive] = []
    /// Files in `system32` and `syswow64` that come neither with Wine nor with an environment: an
    /// installer put them there, and they stay behind.
    public internal(set) var foreignFiles: [String] = []
    /// Folders that could not be read.
    public private(set) var unreadable: [String] = []
    /// Links in the items that name a place in the prefix by its Mac path, which is another one in the environment.
    private(set) var ownLinks: [String] = []
    /// Folders in the items with so many files that copying one in a single step takes long.
    private(set) var bigFolders: Set<String> = []
    /// The `.exe` files in the items, by their path in the prefix.
    private(set) var executables: [(path: String, bytes: Int)] = []
    /// The names of the profile folder in the prefix and in the environment.
    public private(set) var profile: (old: String, new: String)

    public var bytes: Int { items.reduce(0) { $0 + $1.bytes } }
    public var files: Int { items.reduce(0) { $0 + $1.files } }

    public static func == (a: Self, b: Self) -> Bool {
        a.items == b.items && a.left == b.left && a.links == b.links && a.drives == b.drives
            && a.foreignFiles == b.foreignFiles && a.unreadable == b.unreadable && a.profile == b.profile
    }

    /// - Parameter template: an environment as it is when it is new.
    public init(of prefix: URL, into template: URL) throws {
        profile = Self.profile(of: prefix, into: template)
        self.prefix = prefix
        self.template = template
        try merge("drive_c", into: "drive_c")
        for index in items.indices { items[index] = try measured(items[index]) }
        readDrives()
        foreignFiles = Self.foreignFiles(in: prefix).subtracting(Self.foreignFiles(in: template)).sorted()
    }

    private let prefix: URL
    private let template: URL

    static func profile(of prefix: URL, into template: URL) -> (old: String, new: String) {
        let names = SaveRoots.profiles(in: prefix).map(\.lastPathComponent)
        // CrossOver's Wine, which Whisky uses, names every user so.
        return (names.first { $0 == "crossover" } ?? names.first ?? "crossover",
                SaveRoots.profiles(in: template).first?.lastPathComponent ?? NSUserName())
    }

    /// The place in the environment of a file in the prefix, or nil when the file stays behind.
    func destination(of path: String) -> String? {
        let key = path.lowercased()
        for item in items {
            let start = item.path.lowercased()
            if key == start || key.hasPrefix(start + "/") { return item.destination + path.dropFirst(item.path.count) }
        }
        return FileManager.default.fileExists(atPath: template.appendingPathComponent(path).path) ? path : nil
    }

    // MARK: - Folders

    /// Windows' own folders, and ones with nothing to keep. By their path in `drive_c` in lowercase,
    /// with `*` for the user's profile.
    private static let known: [String: Reason] = {
        var known: [String: Reason] = ["windows": .windows, "users/default": .windows, "users/*/appdata/local/temp": .temporary, "users/*/temp": .temporary]
        for programs in ["program files", "program files (x86)"] {
            for name in ["internet explorer", "windows media player", "windows nt", "common files/microsoft shared", "common files/system"] {
                known["\(programs)/\(name)"] = .windows
            }
        }
        for folder in ["programdata", "users/*/appdata/roaming", "users/*/appdata/local", "users/*/appdata/locallow"] {
            known["\(folder)/microsoft"] = .windows
        }
        return known
    }()
    /// Whether a file is Windows' own, by its path in `drive_c` in lowercase.
    static func isWindows(_ path: String) -> Bool { known.contains { $0.value == .windows && path.hasPrefix($0.key + "/") } }

    /// What is taken from inside of those.
    private static let taken = ["windows/fonts", "programdata/microsoft/windows/start menu", "users/*/appdata/roaming/microsoft/windows/start menu"]

    private func key(_ path: String) -> String {
        let key = path.lowercased().dropFirst("drive_c/".count), user = "users/" + profile.old.lowercased()
        return key == user || key.hasPrefix(user + "/") ? "users/*" + key.dropFirst(user.count) : String(key)
    }

    /// Goes through a folder that both have. What only the prefix has comes over as a whole.
    private mutating func merge(_ folder: String, into destination: String, isWindows: Bool = false) throws {
        try Task.checkCancellation()
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: prefix.appendingPathComponent(folder).path).sorted() } catch {
            unreadable.append(folder)
            return
        }
        for name in names where name != ".DS_Store" {
            let path = folder + "/" + name, key = key(path)
            var place = destination + "/" + name
            if key == "users/*" { place = destination + "/" + profile.new }
            let isParent = Self.taken.contains { $0.hasPrefix(key + "/") }
            if let target = linkTarget(prefix, path) {
                if key.hasPrefix("users/"), key.split(separator: "/").count == 3, Self.userFolders.contains(name) {
                    left.append(Left(path: path, reason: .sharedWithMac))
                } else {
                    links.append(Link(path: path, target: target))
                }
            } else if let reason = Self.known[key], !isParent {
                left.append(Left(path: path, reason: reason))
            } else if Self.known[key] != nil || isWindows && isParent {
                try merge(path, into: place, isWindows: true)
            } else if isWindows, !Self.taken.contains(key) {
                left.append(Left(path: path, reason: .windows))
            } else if key.hasPrefix("users/"), !key.contains("*"), key != "users/public", !key.hasPrefix("users/public/") {
                left.append(Left(path: path, reason: .otherProfile))
            } else {
                let isLinked = linkTarget(template, place) != nil
                if !isLinked, isFolder(prefix, path), isFolder(template, place) {
                    try merge(path, into: place)
                } else if isLinked || !FileManager.default.fileExists(atPath: template.appendingPathComponent(place).path) {
                    // A folder of the Mac in the environment takes the place of one of its own, unless that holds something.
                    if !isLinked || !isEmpty(path) { items.append(Item(path: path, destination: place)) }
                } else {
                    left.append(Left(path: path, reason: .alreadyThere))
                }
            }
        }
    }

    private static let userFolders = Set(UserFolders.links.keys).union(UserFolders.neverLinked)

    private func linkTarget(_ root: URL, _ path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent(path).path)
    }

    private func isFolder(_ root: URL, _ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isFolder) && isFolder.boolValue
    }

    private func isEmpty(_ path: String) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: prefix.appendingPathComponent(path).path))?.contains { $0 != ".DS_Store" } == false
    }

    private mutating func measured(_ item: Item) throws -> Item {
        var item = item
        var arguments = [strdup(prefix.appendingPathComponent(item.path).path), nil]
        defer { free(arguments[0]) }
        guard let walk = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            unreadable.append(item.path)
            return item
        }
        defer { fts_close(walk) }
        var open: [(before: Int, entries: Int)] = []
        func path(_ entry: UnsafeMutablePointer<FTSENT>) -> String {
            String(String(cString: entry.pointee.fts_path).dropFirst(prefix.path.count + 1))
        }
        while let entry = fts_read(walk) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_F:
                let bytes = Int(entry.pointee.fts_statp.pointee.st_size)
                item.files += 1
                item.bytes += bytes
                if entry.pointee.fts_pathlen > 4, strcasecmp(entry.pointee.fts_path + Int(entry.pointee.fts_pathlen) - 4, ".exe") == 0 {
                    executables.append((path(entry), bytes))
                }
            case FTS_D:
                try Task.checkCancellation()
                open.append((item.files, 0))
                continue
            case FTS_DP:
                // One with many files right in it is not worth it: they would be copied one by one.
                let folder = open.removeLast()
                if item.files - folder.before > 20_000, folder.entries < 1000 { bigFolders.insert(path(entry)) }
            case FTS_SL:
                let link = path(entry)
                if linkTarget(prefix, link)?.hasPrefix(prefix.path + "/") == true { ownLinks.append(link) }
            case FTS_DNR:
                _ = open.popLast()      // It comes in the place of the folder's end.
                unreadable.append(path(entry))
            case FTS_ERR, FTS_NS:
                unreadable.append(path(entry))
            default: break
            }
            if !open.isEmpty { open[open.count - 1].entries += 1 }
        }
        return item
    }

    // MARK: - The rest

    private mutating func readDrives() {
        let folder = prefix.appendingPathComponent("dosdevices")
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
            guard name.count == 2, name.hasSuffix(":"), let letter = name.first, letter.isLetter, name != "c:", name != "z:",
                  let target = Mach9Adapter.macPath(name, prefix: prefix) else { continue }
            drives.append(Drive(letter: letter.uppercased(), target: target, isThere: FileManager.default.fileExists(atPath: target.path)))
        }
    }

    /// The programs and DLLs in Windows' two system folders without the mark Wine puts in its own.
    private static func foreignFiles(in prefix: URL) -> Set<String> {
        var found = Set<String>()
        for folder in ["system32", "syswow64"] {
            let url = prefix.appendingPathComponent("drive_c/windows/\(folder)")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] {
                let file = open(url.appendingPathComponent(name).path, O_RDONLY | O_NOFOLLOW)
                guard file >= 0 else { continue }
                defer { close(file) }
                guard let head = try? FileHandle(fileDescriptor: file).read(upToCount: 0x60), head.starts(with: Data("MZ".utf8)),
                      head.range(of: Data("Wine builtin DLL".utf8)) == nil, head.range(of: Data("Wine placeholder DLL".utf8)) == nil else { continue }
                found.insert("\(folder)/\(name.lowercased())")
            }
        }
        return found
    }
}
