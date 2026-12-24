import Darwin
import Foundation

/// One backup of a game's saves: a plain folder with the files as they were and a
/// `backup.json` that says where they belong, so it can be put back by hand without ExeHarbor.
public struct SaveBackup: Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case manual, automatic, beforeRestore
    }

    public struct Location: Codable, Sendable, Equatable {
        /// The folder in the backup.
        public var name: String
        /// Where it belongs, as Windows names it in the game's environment.
        public var path: String
        public var files: Int
        public var bytes: Int
    }

    public struct Info: Codable, Sendable, Equatable {
        public var game: String
        public var program: UUID
        public var date: Date
        public var kind: Kind
        public var app: String
        public var locations: [Location]
    }

    public let folder: URL
    public let info: Info

    public var id: String { folder.path }
    public var bytes: Int { info.locations.reduce(0) { $0 + $1.bytes } }

    public enum Failure: Error, Equatable {
        /// The copy does not have what the original has.
        case incomplete(String)
        /// Its folder on this Mac could not be told, as for a drive that is gone.
        case unknownPlace(String)
    }
}

/// The backups of all games, in a folder the user can open, sync and move.
public struct SaveBackupStore: Sendable {
    /// Automatic backups kept of each game; the others stay until they are deleted.
    public static let keptAutomatic = 10
    static let infoName = "backup.json"

    public let root: URL
    private let app: String

    public init(root: URL, app: String) {
        self.root = root
        self.app = app
    }

    // MARK: - Making

    /// Copies the folders at `paths` (as Windows names them), or nil when they hold no file, or for an
    /// automatic one the same as the latest backup. It gets its name only once it is complete.
    public func backUp(game: String, program: UUID, paths: [String], prefix: URL, kind: SaveBackup.Kind, at date: Date = Date()) throws -> SaveBackup? {
        let fm = FileManager.default
        var found: [(path: String, source: URL, files: SaveFiles)] = []
        for path in paths {
            guard let source = Mach9Adapter.macPath(path, prefix: prefix) else { throw SaveBackup.Failure.unknownPlace(path) }
            guard fm.fileExists(atPath: source.path) else { continue }
            let files = try SaveFiles(in: source)
            if !files.files.isEmpty { found.append((path, source, files)) }
        }
        guard !found.isEmpty else { return nil }
        if kind == .automatic, let latest = backups(of: program, game: game).first, latest.info.locations.map(\.path) == found.map(\.path),
           zip(latest.info.locations, found).allSatisfy({ location, now in
               (try? SaveFiles(in: latest.folder.appendingPathComponent(location.name)))?.matches(now.files) == true
           }) { return nil }

        let parent = gameFolder(program: program, game: game)
        let building = parent.appendingPathComponent(".building-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: building, withIntermediateDirectories: true)
        do {
            var locations: [SaveBackup.Location] = []
            for item in found {
                var name = item.source.lastPathComponent, number = 2
                while locations.contains(where: { SaveFiles.key($0.name) == SaveFiles.key(name) }) || name == Self.infoName {
                    name = "\(item.source.lastPathComponent) \(number)"
                    number += 1
                }
                let copy = building.appendingPathComponent(name, isDirectory: true)
                try Self.copy(item.files, from: item.source, to: copy)
                guard try SaveFiles(in: copy).matches(item.files) else { throw SaveBackup.Failure.incomplete(item.path) }
                locations.append(.init(name: name, path: item.path, files: item.files.files.count, bytes: item.files.bytes))
            }
            let info = SaveBackup.Info(game: game, program: program, date: date, kind: kind, app: app, locations: locations)
            try Self.encoder.encode(info).write(to: building.appendingPathComponent(Self.infoName))
            var folder = parent.appendingPathComponent(Self.name(of: kind, at: date), isDirectory: true), number = 2
            while fm.fileExists(atPath: folder.path) {
                folder = parent.appendingPathComponent("\(Self.name(of: kind, at: date)) \(number)", isDirectory: true)
                number += 1
            }
            try fm.moveItem(at: building, to: folder)
            if kind == .automatic { trim(program, game: game) }
            return SaveBackup(folder: folder, info: info)
        } catch {
            try? fm.removeItem(at: building)
            throw error
        }
    }

    private static func copy(_ files: SaveFiles, from source: URL, to destination: URL) throws {
        let fm = FileManager.default, source = source.resolvingSymlinksInPath()
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for folder in files.folders { try fm.createDirectory(at: destination.appendingPathComponent(folder), withIntermediateDirectories: true) }
        for file in files.files.values {
            try copyFile(source.appendingPathComponent(file.path), to: destination.appendingPathComponent(file.path))
        }
    }

    /// A clone on APFS, which takes no room until one of the two changes; a copy on another disk. A link stays a link.
    private static func copyFile(_ source: URL, to destination: URL) throws {
        if clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) != 0 { try FileManager.default.copyItem(at: source, to: destination) }
    }

    private func trim(_ program: UUID, game: String) {
        for old in backups(of: program, game: game).filter({ $0.info.kind == .automatic }).dropFirst(Self.keptAutomatic) { try? delete(old) }
    }

    // MARK: - Finding

    /// Newest first, read from the folder itself: it may come from another Mac, or from before the
    /// game was added to the library again under the same name.
    public func backups(of program: UUID, game: String) -> [SaveBackup] {
        let fm = FileManager.default
        return folders(of: program, game: game).flatMap { folder in
            ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.compactMap { name in
                let url = folder.appendingPathComponent(name, isDirectory: true)
                return (try? Data(contentsOf: url.appendingPathComponent(Self.infoName)))
                    .flatMap { try? Self.decoder.decode(SaveBackup.Info.self, from: $0) }.map { SaveBackup(folder: url, info: $0) }
            }
        }
        .sorted { $0.info.date > $1.info.date }
    }

    /// Everything of one game goes in one folder, also after the game got another name.
    public func gameFolder(program: UUID, game: String) -> URL {
        let own = folders(of: program, game: game)
        return own.first { $0.lastPathComponent.hasSuffix(Self.suffix(program)) } ?? own.first
            ?? root.appendingPathComponent(Self.fileName(game) + Self.suffix(program), isDirectory: true)
    }

    private func folders(of program: UUID, game: String) -> [URL] {
        let named = Self.fileName(game)
        return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted().filter { name in
            name.hasSuffix(Self.suffix(program)) || name.dropLast(Self.suffix(program).count) == named && name.hasSuffix(")")
        }
        .map { root.appendingPathComponent($0, isDirectory: true) }
    }

    public func delete(_ backup: SaveBackup) throws { try FileManager.default.removeItem(at: backup.folder) }

    // MARK: - Restoring

    /// Puts a backup back in its places in the environment, after what is there now went into a
    /// backup of its own. Touches nothing but the files a backup of those places holds: logs and
    /// caches beside them stay. The game must not run.
    /// - Returns: the backup of what was there, or nil when nothing was.
    @discardableResult
    public func restore(_ backup: SaveBackup, program: UUID, game: String, prefix: URL, at date: Date = Date()) throws -> SaveBackup? {
        let places = try backup.info.locations.map { location in
            guard let url = Self.place(of: location.path, prefix: prefix) else { throw SaveBackup.Failure.unknownPlace(location.path) }
            let files = try SaveFiles(in: backup.folder.appendingPathComponent(location.name))
            guard files.files.count == location.files, files.bytes == location.bytes else { throw SaveBackup.Failure.incomplete(location.path) }
            return (location: location, url: url, files: files)
        }
        let before = try backUp(game: game, program: program, paths: places.map { Mach9Adapter.windowsPath($0.url, prefix: prefix) }, prefix: prefix, kind: .beforeRestore, at: date)
        for place in places { try Self.replace(place.url, with: place.files, from: backup.folder.appendingPathComponent(place.location.name)) }
        return before
    }

    /// A backup from another Mac names a Windows user that is not in this environment: then this one's.
    private static func place(of path: String, prefix: URL) -> URL? {
        guard let url = Mach9Adapter.macPath(path, prefix: prefix) else { return nil }
        let users = prefix.appendingPathComponent("drive_c/users").path + "/"
        guard url.path.lowercased().hasPrefix(users.lowercased()) else { return url }
        let parts = url.path.dropFirst(users.count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2, !FileManager.default.fileExists(atPath: users + parts[0]), let user = SaveRoots.profiles(in: prefix).first else { return url }
        return user.appendingPathComponent(String(parts[1]), isDirectory: true)
    }

    /// Each file is put in place whole before any other goes, so a restore that stops halfway loses nothing.
    private static func replace(_ place: URL, with files: SaveFiles, from source: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: place, withIntermediateDirectories: true)
        let place = place.resolvingSymlinksInPath(), present = try SaveFiles(in: place)
        for folder in files.folders { try fm.createDirectory(at: place.appendingPathComponent(folder), withIntermediateDirectories: true) }
        for (key, file) in files.files {
            let target = place.appendingPathComponent(present.files[key]?.path ?? file.path)
            let new = target.deletingLastPathComponent().appendingPathComponent(".exeharbor-\(UUID().uuidString)")
            try copyFile(source.appendingPathComponent(file.path), to: new)
            if rename(new.path, target.path) != 0 {
                let code = errno
                try? fm.removeItem(at: new)
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
        for (key, file) in present.files where files.files[key] == nil { try fm.removeItem(at: place.appendingPathComponent(file.path)) }
        guard try SaveFiles(in: place).matches(files) else { throw SaveBackup.Failure.incomplete(place.path) }
    }

    // MARK: - Names

    private static func suffix(_ program: UUID) -> String { " (\(program.uuidString.prefix(8)))" }

    static func fileName(_ game: String) -> String {
        let name = game.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "-" : String($0) }.joined().trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return name.isEmpty ? "Game" : String(name.prefix(100))
    }

    static func name(of kind: SaveBackup.Kind, at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let label = switch kind {
        case .manual: "Manual"
        case .automatic: "After playing"
        case .beforeRestore: "Before restore"
        }
        return "\(formatter.string(from: date)) \(label)"
    }

    private static let encoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
    private static let decoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
