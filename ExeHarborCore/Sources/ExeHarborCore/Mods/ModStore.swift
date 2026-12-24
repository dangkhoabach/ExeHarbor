import Darwin
import Foundation

/// A mod of a game, unpacked in ExeHarbor's own folder.
public struct Mod: Codable, Sendable, Identifiable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        /// Within the mod's source folder.
        public var path: String
        public var bytes: Int
        public var sha256: String
        public var modified: Date
    }

    public var id: UUID
    public var name: String
    public var archive: String
    public var added: Date
    public var isOn: Bool
    public var kind: ModContents.Kind
    public var source: String
    public var target: String
    public var files: [File]

    public var bytes: Int { files.reduce(0) { $0 + $1.bytes } }
    public func path(of file: File) -> String { GameFolder.join(target, file.path) }
}

/// The mods of one game, in the order they are put into its folder, and an account of every file
/// put there, so all of it can be taken back: each file goes in as a copy, one it replaces is set
/// aside first, and one that something else changed since is never deleted or written over.
public struct ModStore: Sendable {
    /// What was not taken back, by path in the game.
    public struct Report: Sendable, Equatable {
        /// Changed since by the game, an update or the user.
        public var changed: [String] = []
        /// Folders of mods in which the game or a loader has made files since.
        public var folders: [String] = []
        public init() {}
    }

    public enum Failure: Error, Equatable {
        case gameMissing
        /// A folder of the game leads elsewhere, or is a file.
        case blocked(String)
    }

    struct Ledger: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var path: String
            var mod: UUID
            var bytes: Int
            var sha256: String
            var modified: Date
            /// The game had a file here, which is among the originals once it was moved.
            var replaces: Bool
        }
        var files: [Entry] = []
        var folders: [String] = []
    }

    public let folder: URL
    public let game: GameFolder

    public init(folder: URL, game: GameFolder) {
        self.folder = folder
        self.game = game
    }

    private var staging: URL { folder.appendingPathComponent("staging", isDirectory: true) }
    private var originals: URL { folder.appendingPathComponent("originals", isDirectory: true) }
    /// Where a mod is unpacked.
    public func files(of mod: Mod) -> URL { staging.appendingPathComponent(mod.id.uuidString).appendingPathComponent(mod.source) }
    /// When the game's folder was last changed.
    public var changed: Date? {
        try? folder.appendingPathComponent("deployment.json").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
    /// Originals whose place has another file by now, as after an update of the game.
    public var outdated: URL { folder.appendingPathComponent("outdated", isDirectory: true) }

    // MARK: - The list

    public func mods() throws -> [Mod] { try read([Mod].self, "mods.json") ?? [] }

    func ledger() throws -> Ledger { try read(Ledger.self, "deployment.json") ?? Ledger() }

    /// Whether anything of a mod is in the game's folder.
    public var isDeployed: Bool { (try? ledger().files.isEmpty) == false }

    private func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        let file = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: file))
    }

    private func write(_ value: some Encodable, _ name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    // MARK: - Adding

    /// A mod unpacked but not yet among the game's.
    public struct Candidate: Sendable, Identifiable {
        public let id: UUID
        public let archive: String
        public var contents: ModContents
        /// A folder's as it is: "Mod 1.2" has no extension.
        public var name: String {
            let name = archive as NSString
            return ["zip", "7z", "rar"].contains(name.pathExtension.lowercased()) ? name.deletingPathExtension : archive
        }
    }

    public func unpack(_ archive: URL) async throws -> Candidate {
        let id = UUID(), place = staging.appendingPathComponent(id.uuidString, isDirectory: true)
        try await ModArchive.extract(archive, to: place)
        do {
            let loaders = try mods().compactMap { if case .loader(let name) = $0.kind { name } else { nil } }
            return Candidate(id: id, archive: archive.lastPathComponent, contents: try ModContents.read(place, for: game, loaders: Set(loaders)))
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }

    public func discard(_ candidate: Candidate) { try? FileManager.default.removeItem(at: staging.appendingPathComponent(candidate.id.uuidString)) }

    /// The last in the order, and put into the game with the others. When that fails, it is not added.
    public func add(_ candidate: Candidate, target: String) throws -> Report {
        let source = staging.appendingPathComponent(candidate.id.uuidString).appendingPathComponent(candidate.contents.source)
        let files = try candidate.contents.files.map { path in
            let url = source.appendingPathComponent(path), values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return Mod.File(path: path, bytes: values.fileSize ?? 0, sha256: try Downloader.sha256Hex(of: url), modified: values.contentModificationDate ?? .distantPast)
        }
        let mod = Mod(id: candidate.id, name: candidate.name, archive: candidate.archive, added: Date(), isOn: true, kind: candidate.contents.kind,
                      source: candidate.contents.source, target: target, files: files)
        do { return try set(try mods() + [mod]) } catch {
            discard(candidate)
            throw error
        }
    }

    /// The files of the game that a mod would replace, those of other mods not counted.
    public func replaced(by candidate: Candidate, target: String) throws -> [String] {
        let known = Set(try ledger().files.filter { !$0.replaces }.map { SaveFiles.key($0.path) })
        var resolver = GameFolder.Resolver(game)
        return candidate.contents.files.map { resolver.actual(GameFolder.join(target, $0)) }
            .filter { !known.contains(SaveFiles.key($0)) && FileManager.default.fileExists(atPath: game.url($0).path) }
    }

    /// By mod, how many of its files another one after it puts its own in place of.
    public static func covered(_ mods: [Mod]) -> [UUID: Int] {
        var covered: [UUID: Int] = [:], holder: [String: UUID] = [:]
        for mod in mods where mod.isOn {
            for file in mod.files {
                if let before = holder.updateValue(mod.id, forKey: SaveFiles.key(mod.path(of: file))) { covered[before, default: 0] += 1 }
            }
        }
        return covered
    }

    // MARK: - The game's folder

    /// Makes `mods` the game's: takes back what is no longer wanted, then puts in what is new.
    /// When putting in fails, the mods before are the game's again.
    @discardableResult
    public func set(_ mods: [Mod]) throws -> Report {
        let before = try self.mods()
        do {
            let report = try deploy(mods)
            try write(mods, "mods.json")
            for gone in before where !mods.contains(where: { $0.id == gone.id }) {
                try? FileManager.default.removeItem(at: staging.appendingPathComponent(gone.id.uuidString))
            }
            return report
        } catch {
            _ = try? deploy(before)
            throw error
        }
    }

    /// The game's folder as it was, as far as nothing else changed it; the mods stay in the list, off.
    @discardableResult
    public func takeAllBack() throws -> Report {
        try set(try mods().map { var mod = $0; mod.isOn = false; return mod })
    }

    /// Everything out of the game and out of here, but for originals the game could not have back.
    /// With the game's folder gone there is nothing to take out; one on a disk that is not
    /// connected is not gone, and this throws.
    public func clear() throws {
        let above = game.root.deletingLastPathComponent().path
        if FileManager.default.fileExists(atPath: game.root.path) || !FileManager.default.fileExists(atPath: above) { try takeAllBack() }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name != outdated.lastPathComponent {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        rmdir(folder.path)
    }

    func deploy(_ mods: [Mod]) throws -> Report {
        guard FileManager.default.fileExists(atPath: game.root.path) else { throw Failure.gameMissing }
        var wanted: [String: (mod: Mod, file: Mod.File)] = [:]
        for mod in mods where mod.isOn { for file in mod.files { wanted[SaveFiles.key(mod.path(of: file))] = (mod, file) } }

        var ledger = try ledger(), report = Report()
        // One the game changed since (a mod's settings) stays as it is. Without its original, the file
        // there is the game's own: a run of this that ended early.
        let stays = ledger.files.filter { entry in
            guard let want = wanted[SaveFiles.key(entry.path)] else { return false }
            return want.mod.id == entry.mod && want.file.sha256 == entry.sha256 && FileManager.default.fileExists(atPath: game.url(entry.path).path)
                && (!entry.replaces || FileManager.default.fileExists(atPath: originals.appendingPathComponent(entry.path).path))
        }
        let kept = Set(stays.map { SaveFiles.key($0.path) })
        for entry in ledger.files where !kept.contains(SaveFiles.key(entry.path)) { if try !takeBack(entry) { report.changed.append(entry.path) } }

        // The whole account first: whatever part of it is done when the power goes, it can be taken back.
        var resolver = GameFolder.Resolver(game), folders = Set(ledger.folders), fresh: [(Ledger.Entry, URL)] = []
        for (_, want) in wanted.filter({ !kept.contains($0.key) }).sorted(by: { $0.key < $1.key }) {
            let path = resolver.actual(want.mod.path(of: want.file))
            try checkWay(to: path)
            for folder in Self.folders(to: path) where !FileManager.default.fileExists(atPath: game.url(folder).path) { folders.insert(folder) }
            let source = files(of: want.mod).appendingPathComponent(want.file.path)
            fresh.append((.init(path: path, mod: want.mod.id, bytes: want.file.bytes, sha256: want.file.sha256, modified: want.file.modified,
                                replaces: FileManager.default.fileExists(atPath: game.url(path).path)), source))
        }
        ledger.files = stays + fresh.map(\.0)
        ledger.folders = folders.sorted()
        try write(ledger, "deployment.json")
        for (entry, source) in fresh { try put(entry, from: source) }

        // Folders made for mods, the deepest first.
        let used = Set(ledger.files.flatMap { Self.folders(to: $0.path) })
        var left: [String] = []
        for folder in ledger.folders.sorted(by: >) where !used.contains(folder) {
            try? FileManager.default.removeItem(at: game.url(folder).appendingPathComponent(".DS_Store"))
            if rmdir(game.url(folder).path) != 0, errno == ENOTEMPTY { left.append(folder) }
        }
        report.folders = left.filter { folder in !left.contains(GameFolder.parent(folder)) }.sorted()
        ledger.folders.removeAll { !used.contains($0) && !left.contains($0) }
        try write(ledger, "deployment.json")
        return report
    }

    private func put(_ entry: Ledger.Entry, from source: URL) throws {
        let fm = FileManager.default, place = game.url(entry.path)
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if entry.replaces {
            let original = originals.appendingPathComponent(entry.path)
            try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: original.path) { try setOutdated(entry.path) }
            try fm.moveItem(at: place, to: original)
        }
        try Self.copy(source, to: place)
    }

    /// - Returns: false when something else changed the file since: then it stays.
    private func takeBack(_ entry: Ledger.Entry) throws -> Bool {
        let fm = FileManager.default, place = game.url(entry.path), original = originals.appendingPathComponent(entry.path)
        let isThere = fm.fileExists(atPath: place.path), hasOriginal = fm.fileExists(atPath: original.path)
        // Its original never left its place, or is back in it: a run of this that ended early.
        if entry.replaces, !hasOriginal { return true }
        if isThere, try !isOwn(place, entry) {
            if hasOriginal { try setOutdated(entry.path) }
            return false
        }
        if hasOriginal {
            try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            if isThere { try fm.removeItem(at: place) }
            try fm.moveItem(at: original, to: place)
        } else if isThere {
            try fm.removeItem(at: place)
        }
        return true
    }

    private func setOutdated(_ path: String) throws {
        let fm = FileManager.default, place = outdated.appendingPathComponent(path)
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: place)
        try fm.moveItem(at: originals.appendingPathComponent(path), to: place)
    }

    private func isOwn(_ url: URL, _ entry: Ledger.Entry) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard values.fileSize == entry.bytes else { return false }
        return values.contentModificationDate == entry.modified ? true : try Downloader.sha256Hex(of: url) == entry.sha256
    }

    /// Every folder on the way is one of the game's, no link out of it.
    private func checkWay(to path: String) throws {
        for folder in Self.folders(to: path) {
            var isFolder: ObjCBool = false
            let url = game.url(folder)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            if !isFolder.boolValue || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { throw Failure.blocked(folder) }
        }
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: game.url(path).path, isDirectory: &isFolder), isFolder.boolValue { throw Failure.blocked(path) }
    }

    /// The folders a path goes through, the outermost first.
    private static func folders(to path: String) -> [String] {
        let parts = path.split(separator: "/").dropLast()
        return parts.indices.map { parts[...$0].joined(separator: "/") }
    }

    /// Into place only once it is whole.
    private static func copy(_ source: URL, to place: URL) throws {
        let new = place.deletingLastPathComponent().appendingPathComponent(".exeharbor-\(UUID().uuidString)")
        do {
            if clonefile(source.path, new.path, UInt32(CLONE_NOFOLLOW)) != 0 { try FileManager.default.copyItem(at: source, to: new) }
            try FileManager.default.moveItem(at: new, to: place)
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
    }

    // MARK: - Loaders

    private static func loaderStem(_ path: String) -> String? {
        guard path.lowercased().hasSuffix(".dll"), let name = path.split(separator: "/").last else { return nil }
        let stem = String(name.dropLast(4)).lowercased()
        return ModContents.loaderNames.contains(stem) ? stem : nil
    }

    /// The DLLs that mods put beside the program under the names of Windows' own, for the engine's
    /// rule (`Mach9Adapter.nativeDLLRule`).
    public func loaderDLLs() -> [String] {
        ((try? ledger().files) ?? []).filter { SaveFiles.key(GameFolder.parent($0.path)) == SaveFiles.key(game.programPath) }
            .compactMap { Self.loaderStem($0.path) }.sorted()
    }

    /// The loader among `mods` that has a DLL in the same place as this one: only one of them can work.
    public static func rival(of contents: ModContents, target: String, among mods: [Mod]) -> Mod? {
        rival(contents.kind, contents.files.map { GameFolder.join(target, $0) }, among: mods)
    }

    public static func rival(of mod: Mod, among mods: [Mod]) -> Mod? {
        rival(mod.kind, mod.files.map(mod.path), among: mods.filter { $0.id != mod.id })
    }

    private static func rival(_ kind: ModContents.Kind, _ paths: [String], among mods: [Mod]) -> Mod? {
        guard case .loader = kind else { return nil }
        let own = Set(paths.filter { loaderStem($0) != nil }.map(SaveFiles.key))
        return mods.first { mod in
            guard mod.isOn, case .loader = mod.kind else { return false }
            return mod.files.contains { own.contains(SaveFiles.key(mod.path(of: $0))) }
        }
    }

    /// Whether the last run, which began at `start`, loaded the game's loader: from the program's
    /// log, or from the log the loader itself writes. Nil when neither says.
    public func wasLoaded(log: String?, since start: Date) -> Bool? {
        let own = ["BepInEx/LogOutput.log", "MelonLoader/Latest.log", "UE4SS.log", "ue4ss/UE4SS.log"].contains { name in
            let url = game.url(GameFolder.join(game.programPath, name))
            return (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { $0 >= start } ?? false
        }
        if own { return true }
        // A run from the Dock goes on in the log of the runs before; the engine's line for its program starts it.
        guard var log = log.map({ Substring($0) }) else { return nil }
        if let line = log.range(of: "compatdb: \(game.program.lastPathComponent) [", options: .backwards) { log = log[line.lowerBound...] }
        guard log.contains(":loaddll:") else { return nil }
        let names = Set(loaderDLLs().map { $0 + ".dll" })
        return Self.nativeModules(in: log).contains { names.contains($0) }
    }

    /// `…:trace:loaddll:build_module Loaded L"C:\\\\Game\\\\version.dll" at 0000000180000000: native`
    static func nativeModules(in log: Substring) -> Set<String> {
        Set(log.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.contains(":loaddll:"), line.hasSuffix(": native"), let quoted = line.split(separator: "\"").dropFirst().first else { return nil }
            return quoted.split(separator: "\\").last.map { $0.lowercased() }
        })
    }
}
