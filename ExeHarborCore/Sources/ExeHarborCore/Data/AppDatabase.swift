import Foundation
import GRDB

public struct EnvironmentRecord: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "environment"
    public var id: UUID
    public var name: String
    /// `EngineDescriptor.folderName` of the engine it was made for.
    public var engine: String
    public var isDefault: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, engine: String, isDefault: Bool, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.engine = engine
        self.isDefault = isDefault
        self.createdAt = createdAt
    }
}

public struct ProgramRecord: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "program"
    public var id: UUID
    public var environmentID: UUID
    public var name: String
    /// Mac path of the .exe or .msi.
    public var executablePath: String
    public var arguments: [String]
    public var company: String?
    public var version: String?
    /// `x86`, `x64`, `arm64`, ... as `PEFile.Machine` reads.
    public var architecture: String?
    /// `GraphicsAPI` raw values, comma separated.
    public var graphics: String
    public var iconPNG: Data?
    public var shortcutPath: String?
    public var overrides: UserOverrides
    public var addedAt: Date
    public var lastLaunchedAt: Date?
    /// A game of the Steam client in its environment (SteamLibrary): Steam
    /// starts it, and it leaves the library when Steam uninstalls it.
    public var steamAppID: Int?

    public init(id: UUID = UUID(), environmentID: UUID, name: String, executablePath: String, arguments: [String] = [],
                company: String? = nil, version: String? = nil, architecture: String? = nil, graphics: String = "",
                iconPNG: Data? = nil, shortcutPath: String? = nil, overrides: UserOverrides = UserOverrides(),
                addedAt: Date = Date(), lastLaunchedAt: Date? = nil, steamAppID: Int? = nil) {
        self.id = id
        self.environmentID = environmentID
        self.name = name
        self.executablePath = executablePath
        self.arguments = arguments
        self.company = company
        self.version = version
        self.architecture = architecture
        self.graphics = graphics
        self.iconPNG = iconPNG
        self.shortcutPath = shortcutPath
        self.overrides = overrides
        self.addedAt = addedAt
        self.lastLaunchedAt = lastLaunchedAt
        self.steamAppID = steamAppID
    }

    public var executable: URL { URL(fileURLWithPath: executablePath) }
    public var graphicsAPIs: Set<GraphicsAPI> { Set(graphics.split(separator: ",").compactMap { GraphicsAPI(rawValue: String($0)) }) }
}

public struct LaunchRecord: Codable, Sendable, Identifiable, Equatable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "launch"
    public var id: Int64?
    public var programID: UUID
    public var startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int32?
    /// Milliseconds from the start to the program's first window.
    public var firstWindowMs: Int?
    public var logPath: String?

    public init(programID: UUID, startedAt: Date = Date(), logPath: String? = nil) {
        self.programID = programID
        self.startedAt = startedAt
        self.logPath = logPath
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct BenchResultRecord: Codable, Sendable, Identifiable, Equatable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "benchResult"
    public var id: Int64?
    public var bench: String
    public var runtime: String
    public var value: Double
    public var unit: String
    public var date: Date

    public init(bench: String, runtime: String, value: Double, unit: String, date: Date = Date()) {
        self.bench = bench
        self.runtime = runtime
        self.value = value
        self.unit = unit
        self.date = date
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// The frame times of one run of a game (`FrameSessionFile` holds the frames), with what it ran with.
public struct FrameSessionRecord: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "frameSession"
    public var id: UUID
    public var programID: UUID
    public var launchID: Int64?
    public var startedAt: Date
    public var endedAt: Date
    public var frameCount: Int
    public var averageFPS: Double
    /// Nil for a run too short to have them (`FrameStatistics`).
    public var onePercentLow: Double?
    public var tenthPercentLow: Double?
    public var medianMs: Double
    /// `EngineDescriptor.folderName`.
    public var engine: String
    /// The program's graphics setting, `GraphicsBackend`'s raw value.
    public var graphics: String
    public var maxFrameRate: Int?
    /// The game's window in points, and its display's refresh rate.
    public var windowWidth: Int?
    public var windowHeight: Int?
    public var displayHz: Int?
    public var label: String
    public var isPinned: Bool

    public init(id: UUID = UUID(), programID: UUID, launchID: Int64?, startedAt: Date, endedAt: Date, statistics: FrameStatistics,
                engine: String, graphics: String, maxFrameRate: Int? = nil, windowWidth: Int? = nil, windowHeight: Int? = nil,
                displayHz: Int? = nil, label: String = "", isPinned: Bool = false) {
        self.id = id
        self.programID = programID
        self.launchID = launchID
        self.startedAt = startedAt
        self.endedAt = endedAt
        frameCount = statistics.frameCount
        averageFPS = statistics.averageFPS
        onePercentLow = statistics.onePercentLow
        tenthPercentLow = statistics.tenthPercentLow
        medianMs = statistics.medianMs
        self.engine = engine
        self.graphics = graphics
        self.maxFrameRate = maxFrameRate
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.displayHz = displayHz
        self.label = label
        self.isPinned = isPinned
    }
}

/// A folder of a game's saves, for its backups.
public struct SaveLocationRecord: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "saveLocation"
    public var id: UUID
    public var programID: UUID
    /// As Windows names it in the game's environment.
    public var path: String
    public var root: SaveRoot
    /// Whether backups hold it.
    public var isOn: Bool
    /// By the user, not found after a run.
    public var isAdded: Bool

    public init(id: UUID = UUID(), programID: UUID, path: String, root: SaveRoot, isOn: Bool, isAdded: Bool) {
        self.id = id
        self.programID = programID
        self.path = path
        self.root = root
        self.isOn = isOn
        self.isAdded = isAdded
    }
}

/// The library: environments, programs, launches and benchmark results.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        writer = try DatabaseQueue(path: path)
        try Self.migrator.migrate(writer)
    }

    /// In memory, for tests.
    public init() throws {
        writer = try DatabaseQueue()
        try Self.migrator.migrate(writer)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "environment") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("engine", .text).notNull()
                t.column("isDefault", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "program") { t in
                t.primaryKey("id", .text)
                t.column("environmentID", .text).notNull().indexed().references("environment", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("executablePath", .text).notNull()
                t.column("arguments", .jsonText).notNull()
                t.column("company", .text)
                t.column("version", .text)
                t.column("architecture", .text)
                t.column("graphics", .text).notNull().defaults(to: "")
                t.column("iconPNG", .blob)
                t.column("shortcutPath", .text)
                t.column("overrides", .jsonText).notNull()
                t.column("addedAt", .datetime).notNull()
                t.column("lastLaunchedAt", .datetime)
            }
            try db.create(table: "launch") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("programID", .text).notNull().indexed().references("program", onDelete: .cascade)
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
                t.column("exitCode", .integer)
                t.column("firstWindowMs", .integer)
                t.column("logPath", .text)
            }
            try db.create(table: "benchResult") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("bench", .text).notNull()
                t.column("runtime", .text).notNull()
                t.column("value", .double).notNull()
                t.column("unit", .text).notNull()
                t.column("date", .datetime).notNull()
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "program") { t in t.add(column: "steamAppID", .integer) }
        }
        migrator.registerMigration("v3") { db in
            try db.create(table: "frameSession") { t in
                t.primaryKey("id", .text)
                t.column("programID", .text).notNull().indexed().references("program", onDelete: .cascade)
                t.column("launchID", .integer).references("launch", onDelete: .setNull)
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime).notNull()
                t.column("frameCount", .integer).notNull()
                t.column("averageFPS", .double).notNull()
                t.column("onePercentLow", .double)
                t.column("tenthPercentLow", .double)
                t.column("medianMs", .double).notNull()
                t.column("engine", .text).notNull()
                t.column("graphics", .text).notNull()
                t.column("maxFrameRate", .integer)
                t.column("windowWidth", .integer)
                t.column("windowHeight", .integer)
                t.column("displayHz", .integer)
                t.column("label", .text).notNull().defaults(to: "")
                t.column("isPinned", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v4") { db in
            try db.create(table: "saveLocation") { t in
                t.primaryKey("id", .text)
                t.column("programID", .text).notNull().indexed().references("program", onDelete: .cascade)
                t.column("path", .text).notNull().collate(.nocase)
                t.column("root", .text).notNull()
                t.column("isOn", .boolean).notNull()
                t.column("isAdded", .boolean).notNull()
                t.uniqueKey(["programID", "path"])
            }
        }
        return migrator
    }

    // MARK: - Environments

    public func environments() throws -> [EnvironmentRecord] {
        try writer.read { try EnvironmentRecord.order(Column("createdAt")).fetchAll($0) }
    }

    public func save(_ environment: EnvironmentRecord) throws {
        try writer.write { db in
            if environment.isDefault {
                try db.execute(sql: "UPDATE environment SET isDefault = 0 WHERE id != ?", arguments: [environment.id])
            }
            try environment.save(db)
        }
    }

    public func deleteEnvironment(_ id: UUID) throws {
        try writer.write { _ = try EnvironmentRecord.deleteOne($0, key: id) }
    }

    // MARK: - Programs

    public func programs() throws -> [ProgramRecord] {
        try writer.read { try ProgramRecord.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll($0) }
    }

    public func program(_ id: UUID) throws -> ProgramRecord? {
        try writer.read { try ProgramRecord.fetchOne($0, key: id) }
    }

    public func save(_ program: ProgramRecord) throws {
        try writer.write { try program.save($0) }
    }

    public func deleteProgram(_ id: UUID) throws {
        try writer.write { _ = try ProgramRecord.deleteOne($0, key: id) }
    }

    // MARK: - Launches

    @discardableResult
    public func insert(_ launch: LaunchRecord) throws -> LaunchRecord {
        try writer.write { db in
            var copy = launch
            try copy.insert(db)
            try db.execute(sql: "UPDATE program SET lastLaunchedAt = ? WHERE id = ?", arguments: [launch.startedAt, launch.programID])
            return copy
        }
    }

    public func update(_ launch: LaunchRecord) throws {
        try writer.write { try launch.update($0) }
    }

    /// One column each: the first window and the end of a launch are found by
    /// two tasks at different times, and a whole-record write from either put
    /// back what the other had already stored (a launch with no end).
    public func setFirstWindow(ofLaunch id: Int64, ms: Int) throws {
        try writer.write { try $0.execute(sql: "UPDATE launch SET firstWindowMs = ? WHERE id = ?", arguments: [ms, id]) }
    }

    public func setEnded(launch id: Int64, at date: Date) throws {
        try writer.write { try $0.execute(sql: "UPDATE launch SET endedAt = ? WHERE id = ?", arguments: [date, id]) }
    }

    public func launch(_ id: Int64) throws -> LaunchRecord? {
        try writer.read { try LaunchRecord.fetchOne($0, key: id) }
    }

    public func launches(of programID: UUID, limit: Int = 20) throws -> [LaunchRecord] {
        try writer.read {
            try LaunchRecord.filter(Column("programID") == programID).order(Column("startedAt").desc).limit(limit).fetchAll($0)
        }
    }

    public func launchCount(of programID: UUID) throws -> Int {
        try writer.read { try LaunchRecord.filter(Column("programID") == programID).fetchCount($0) }
    }

    /// The latest starts that showed a window, oldest first: how long the program takes to open.
    public func timedLaunches(of programID: UUID, limit: Int = 8) throws -> [LaunchRecord] {
        try writer.read {
            try LaunchRecord.filter(Column("programID") == programID && Column("firstWindowMs") != nil)
                .order(Column("startedAt").desc).limit(limit).fetchAll($0).reversed()
        }
    }

    // MARK: - Frame sessions

    public func save(_ session: FrameSessionRecord) throws {
        try writer.write { try session.save($0) }
    }

    /// Newest first.
    public func frameSessions(of programID: UUID) throws -> [FrameSessionRecord] {
        try writer.read {
            try FrameSessionRecord.filter(Column("programID") == programID).order(Column("startedAt").desc).fetchAll($0)
        }
    }

    public func deleteFrameSession(_ id: UUID) throws {
        try writer.write { _ = try FrameSessionRecord.deleteOne($0, key: id) }
    }

    /// Leaves the latest `count` sessions of a program besides the pinned ones; returns those that went.
    public func trimFrameSessions(of programID: UUID, keeping count: Int) throws -> [UUID] {
        try writer.write { db in
            let old = try FrameSessionRecord.filter(Column("programID") == programID && Column("isPinned") == false)
                .order(Column("startedAt").desc).fetchAll(db).dropFirst(count).map(\.id)
            for id in old { try FrameSessionRecord.deleteOne(db, key: id) }
            return old
        }
    }

    // MARK: - Saves

    public func save(_ location: SaveLocationRecord) throws {
        try writer.write { try location.save($0) }
    }

    /// Adds those whose folder is not known yet; what the user chose for a known one stays. Returns the added.
    public func insertNew(_ locations: [SaveLocationRecord]) throws -> [SaveLocationRecord] {
        try writer.write { db in
            try locations.filter { location in
                let isKnown = try !SaveLocationRecord.filter(Column("programID") == location.programID && Column("path") == location.path).isEmpty(db)
                if !isKnown { try location.insert(db) }
                return !isKnown
            }
        }
    }

    public func saveLocations(of programID: UUID) throws -> [SaveLocationRecord] {
        try writer.read { try SaveLocationRecord.filter(Column("programID") == programID).order(Column("path")).fetchAll($0) }
    }

    public func deleteSaveLocation(_ id: UUID) throws {
        try writer.write { _ = try SaveLocationRecord.deleteOne($0, key: id) }
    }

    // MARK: - Benchmarks

    public func insert(_ result: BenchResultRecord) throws {
        try writer.write { db in
            var copy = result
            try copy.insert(db)
        }
    }

    public func benchResults() throws -> [BenchResultRecord] {
        try writer.read { try BenchResultRecord.order(Column("date").desc).fetchAll($0) }
    }
}
