import AppKit
import ExeHarborCore
import Observation

/// Finds where games keep their saves by what they wrote while they ran, and keeps backups of
/// them in a folder of the user's.
@MainActor @Observable
final class SaveKeeper {
    static let shared = SaveKeeper(database: Library.shared.database,
                                   store: { SaveBackupStore(root: AppSettings.saveBackupFolder, app: AboutInfo(info: Bundle.main.infoDictionary ?? [:]).version) },
                                   prefix: { Library.shared.prefix(of: $0.environmentID) }, isRunning: { Library.shared.hasProcesses($0) })

    enum Failure: Error, Equatable {
        case running(String)
        case tooWide
    }

    /// A folder with more in it is found but not backed up until the user turns it on.
    nonisolated static let largest = 500_000_000

    /// Counts up when a location or a backup came or went.
    private(set) var revision = 0
    /// Programs whose saves are being copied.
    private(set) var busy: Set<UUID> = []
    @ObservationIgnored private var looking: Set<UUID> = []
    private let database: AppDatabase?
    private let store: () -> SaveBackupStore
    private let prefix: (ProgramRecord) -> URL
    private let isRunning: (ProgramRecord) -> Bool

    init(database: AppDatabase?, store: @escaping () -> SaveBackupStore, prefix: @escaping (ProgramRecord) -> URL,
         isRunning: @escaping (ProgramRecord) -> Bool) {
        self.database = database
        self.store = store
        self.prefix = prefix
        self.isRunning = isRunning
    }

    // MARK: - After a run

    /// Looks once everything of the game has ended: a launcher may end long before the game it started.
    func runEnded(_ programID: UUID, from start: Date) {
        guard Library.shared.programs.first(where: { $0.id == programID })?.isGame == true, looking.insert(programID).inserted else { return }
        Task {
            defer { looking.remove(programID) }
            repeat {
                try? await Task.sleep(for: .seconds(2))
                guard let program = Library.shared.programs.first(where: { $0.id == programID }) else { return }
                if !isRunning(program) {
                    let steam = program.steamAppID == nil ? nil : Library.shared.steamClient(in: program.environmentID)?.executable
                    return await look(program, steam: steam, from: start, to: Date())
                }
            } while true
        }
    }

    func look(_ program: ProgramRecord, steam: URL?, from start: Date, to end: Date) async {
        let prefix = prefix(program), game = Self.searchedFolder(of: program, prefix: prefix)
        let found = await Task.detached {
            let userdata = program.steamAppID.flatMap { id in steam.map { SaveRoots.steamFolders(appID: id, steam: $0) } } ?? []
            return SessionChanges.folders(in: prefix, steam: userdata, game: game, from: start, to: end)
        }.value
        let added = try? database?.insertNew(found.map {
            // What changes in the game's own folder is as likely a cache or an update.
            SaveLocationRecord(programID: program.id, path: Mach9Adapter.windowsPath($0.folder.url, prefix: prefix), root: $0.folder.root,
                               isOn: $0.folder.root != .game && $0.bytes <= Self.largest, isAdded: false)
        })
        if added?.isEmpty == false { revision += 1 }
        guard program.overrides.backsUpSaves == true else { return }
        do {
            try await backUp(program, kind: .automatic)
        } catch {
            Library.shared.errorMessage = String(localized: "The saves of \(program.name) were not backed up. \(ErrorText.describe(error))", bundle: AppLocale.bundle)
        }
    }

    /// The game's folder when it can be looked through unasked: in Documents, Downloads or on the
    /// Desktop macOS would ask the user for permission, after a run and out of nowhere.
    static func searchedFolder(of program: ProgramRecord, prefix: URL) -> URL? {
        gameFolder(of: program, prefix: prefix).flatMap { ProgramInspector.isSharedUserFolder($0) ? nil : $0 }
    }

    /// The folder to look in beside the Windows profile, unless it holds more than the game.
    static func gameFolder(of program: ProgramRecord, prefix: URL) -> URL? {
        let folder = SteamLibrary.gameFolder(of: program.executable) ?? program.executable.deletingLastPathComponent()
        return isTooWide(folder, prefix: prefix) ? nil : folder
    }

    /// Drive C:, a profile, the home folder or one of its standard ones, or anything around them.
    static func isTooWide(_ folder: URL, prefix: URL, backups: URL? = nil) -> Bool {
        func path(_ url: URL) -> String {
            let path = url.resolvingSymlinksInPath().path.lowercased()
            return path.hasSuffix("/") ? path : path + "/"
        }
        let home = FileManager.default.homeDirectoryForCurrentUser, drive = prefix.appendingPathComponent("drive_c")
        var places = [drive, drive.appendingPathComponent("Program Files"), drive.appendingPathComponent("Program Files (x86)"),
                      drive.appendingPathComponent("windows/system32"), home]
            + ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures"].map { home.appendingPathComponent($0) }
        for user in (try? FileManager.default.contentsOfDirectory(atPath: drive.appendingPathComponent("users").path)) ?? [] {
            places += ["AppData/Local", "AppData/LocalLow", "AppData/Roaming", "Saved Games"].map { drive.appendingPathComponent("users/\(user)/\($0)") }
        }
        if let backups { places.append(backups) }
        let folder = path(folder)
        return places.contains { path($0).hasPrefix(folder) }
    }

    // MARK: - Locations

    func locations(of program: ProgramRecord) -> [SaveLocationRecord] {
        _ = revision
        return (try? database?.saveLocations(of: program.id)) ?? []
    }

    func save(_ location: SaveLocationRecord) {
        try? database?.save(location)
        revision += 1
    }

    func remove(_ location: SaveLocationRecord) {
        try? database?.deleteSaveLocation(location.id)
        revision += 1
    }

    /// Chosen by the user, which lets ExeHarbor read it.
    func add(_ folder: URL, root: SaveRoot = .other, to program: ProgramRecord) throws {
        let prefix = prefix(program)
        guard !Self.isTooWide(folder, prefix: prefix, backups: store().root) else { throw Failure.tooWide }
        let path = Mach9Adapter.windowsPath(folder, prefix: prefix)
        if var known = locations(of: program).first(where: { $0.path.lowercased() == path.lowercased() }) {
            known.isOn = true
            return save(known)
        }
        save(SaveLocationRecord(programID: program.id, path: path, root: root, isOn: true, isAdded: true))
    }

    /// Folders of the game's name in Documents that are not among its locations.
    func documents(of program: ProgramRecord) -> [URL] {
        let known = Set(locations(of: program).map { $0.path.lowercased() }), prefix = prefix(program)
        var names = [program.name, program.executable.deletingPathExtension().lastPathComponent]
        if let folder = Self.gameFolder(of: program, prefix: prefix) { names.append(folder.lastPathComponent) }
        return SaveRoots.documentsFolders(names: names, company: program.company, in: prefix).map(\.url)
            .filter { !known.contains(Mach9Adapter.windowsPath($0, prefix: prefix).lowercased()) }
    }

    func url(of location: SaveLocationRecord, in program: ProgramRecord) -> URL? { Mach9Adapter.macPath(location.path, prefix: prefix(program)) }

    /// By location, what a backup would hold; none for a folder that is not there.
    func sizes(of program: ProgramRecord) async -> [UUID: Int] {
        let folders = locations(of: program).compactMap { location in url(of: location, in: program).map { (location.id, $0) } }
        return await Task.detached {
            Dictionary(folders.compactMap { id, url in SaveFolder.bytes(in: url).map { (id, $0) } }) { $1 }
        }.value
    }

    /// The games of an environment whose saves would go with it.
    func gamesWithSaves(in environmentID: UUID, of programs: [ProgramRecord]) -> [ProgramRecord] {
        programs.filter { program in
            program.environmentID == environmentID
                && locations(of: program).contains { $0.isOn && $0.root != .documents && $0.path.uppercased().hasPrefix("C:") }
        }
    }

    // MARK: - Backups

    func backups(of program: ProgramRecord) async -> [SaveBackup] {
        let store = store()
        return await Task.detached { store.backups(of: program.id, game: program.name) }.value
    }

    /// Nil when there is nothing to copy, or nothing new for an automatic one.
    @discardableResult
    func backUp(_ program: ProgramRecord, kind: SaveBackup.Kind = .manual) async throws -> SaveBackup? {
        let store = store(), prefix = prefix(program), paths = locations(of: program).filter(\.isOn).map(\.path)
        return try await working(on: program) { try store.backUp(game: program.name, program: program.id, paths: paths, prefix: prefix, kind: kind) }
    }

    /// The state before it goes into a backup of its own first.
    func restore(_ backup: SaveBackup, of program: ProgramRecord) async throws {
        guard !isRunning(program) else { throw Failure.running(program.name) }
        let store = store(), prefix = prefix(program)
        try await working(on: program) { _ = try store.restore(backup, program: program.id, game: program.name, prefix: prefix) }
    }

    func delete(_ backup: SaveBackup) throws {
        try store().delete(backup)
        revision += 1
    }

    /// One copy at a time for each program, off the main thread.
    private func working<T: Sendable>(on program: ProgramRecord, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        while busy.contains(program.id) { try await Task.sleep(for: .milliseconds(200)) }
        busy.insert(program.id)
        defer {
            busy.remove(program.id)
            revision += 1
        }
        return try await Task.detached(operation: work).value
    }
}

extension ProgramRecord {
    /// A 3D program or a game of Steam's, not Steam itself.
    var isGame: Bool { (steamAppID != nil || !graphicsAPIs.isDisjoint(with: Library.threeD)) && !isSteamClient }
}
