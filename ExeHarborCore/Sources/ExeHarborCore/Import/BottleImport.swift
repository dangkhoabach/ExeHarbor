import Foundation

/// Kept in an environment that was brought over from another program.
public struct ImportRecord: Codable, Sendable, Equatable {
    /// `whisky`.
    public var source: String
    public var name: String
    /// The folder of the bottle.
    public var path: String
    public var date: Date

    private static let file = ".exeharbor-import.json"

    /// Nil for an environment made here.
    public init?(of environment: URL) {
        guard let data = try? Data(contentsOf: environment.appendingPathComponent(Self.file)),
              let record = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = record
    }

    init(_ bottle: WhiskyBottle, date: Date) { (source, name, path, self.date) = ("whisky", bottle.name, bottle.folder.path, date) }

    func write(to environment: URL) throws { try JSONEncoder().encode(self).write(to: environment.appendingPathComponent(Self.file)) }
}

/// The room an import needs on the disk of the environments.
public struct ImportSpace: Sendable, Equatable {
    /// The bottle is on another volume, or on one that cannot share the files.
    public var isCopied: Bool
    public var needed: Int64
    public var available: Int64
    public var isEnough: Bool { available >= needed }

    /// - Parameter bytes: the size of what comes over.
    init(bottle: URL, bytes: Int, environments: URL) throws {
        func values(_ url: URL) throws -> URLResourceValues {
            try url.resourceValues(forKeys: [.volumeIdentifierKey, .volumeSupportsFileCloningKey, .volumeAvailableCapacityForImportantUsageKey])
        }
        let from = try values(bottle), to = try values(environments)
        isCopied = to.volumeSupportsFileCloning != true || !(from.volumeIdentifier?.isEqual(to.volumeIdentifier) ?? false)
        needed = isCopied ? Int64(bytes) + Int64(bytes) / 10 + 1_000_000_000 : 1_000_000_000
        available = to.volumeAvailableCapacityForImportantUsage ?? .max
    }
}

extension EnvironmentStore {
    public enum ImportStep: Sendable, Equatable {
        /// A new environment is made.
        case environment
        case files(name: String, bytes: Int, total: Int)
        case registry
    }

    /// An import that did not end keeps its files under this name, which no environment has.
    private static let unfinished = ".importing-"

    public func space(for bottle: WhiskyBottle, bytes: Int) throws -> ImportSpace {
        try FileManager.default.createDirectory(at: storage.environments, withIntermediateDirectories: true)
        return try ImportSpace(bottle: bottle.folder, bytes: bytes, environments: storage.environments)
    }

    /// Whether a program of the bottle runs, or did until a moment ago.
    public func isRunning(_ bottle: WhiskyBottle) -> Bool { ServerKeeper(layout: engine).isRunning(prefix: bottle.folder) }

    /// Makes a new environment with the programs, the user's files and the settings of a bottle. The
    /// bottle is only read. The environment gets its place once it is whole: until then, and after
    /// an error or when it is cancelled, there is only a folder that `removeUnfinishedImports` takes away.
    /// - Parameter drives: the letters of the bottle's drives that the environment gets as well.
    /// - Returns: files that could not be read and stayed behind.
    public func bringOver(_ bottle: WhiskyBottle, drives: Set<String> = [], id: UUID, options: EnvironmentOptions,
                          date: Date = .now, step: @escaping @Sendable (ImportStep) -> Void) async throws -> [String] {
        let fm = FileManager.default
        let place = storage.environment(id), building = storage.environments.appendingPathComponent(Self.unfinished + id.uuidString, isDirectory: true)
        do {
            return try await withTaskCancellationHandler {
                guard !isRunning(bottle) else { throw ImportFailure.running }
                step(.environment)
                try await create(at: building, options: options)
                try Task.checkCancellation()

                // Again, against the environment itself: the bottle may have changed since the report.
                let survey = try PrefixSurvey(of: bottle.folder, into: building)
                let space = try space(for: bottle, bytes: survey.bytes)
                guard space.isEnough else { throw ImportFailure.notEnoughSpace(needed: space.needed, available: space.available) }
                var carry = PrefixCarry(survey, from: bottle.folder, into: building, address: place) {
                    step(.files(name: $0.name, bytes: $0.bytes, total: $0.total))
                }
                try carry.run(drives: drives)

                step(.registry)
                let paths = MovedPaths(from: bottle.folder, to: place, profile: survey.profile)
                try await Self.importRegistry(into: building, engine: engine) { file in
                    fm.createFile(atPath: file.path, contents: nil)
                    let handle = try FileHandle(forWritingTo: file)
                    defer { try? handle.close() }
                    _ = try WineRegistryFile.export(bottle.folder, leavingOut: templateURL, moving: paths) { try handle.write(contentsOf: $0) }
                }
                try ImportRecord(bottle, date: date).write(to: building)
                try Task.checkCancellation()
                try fm.moveItem(at: building, to: place)
                return carry.skipped
            } onCancel: {
                // Ends the engine's own step, if it is at one.
                Task { await ServerKeeper(layout: engine).stop(prefix: building) }
            }
        } catch {
            // Deleting a large one takes longer than anyone wants to wait for.
            Task.detached { try? FileManager.default.removeItem(at: building) }
            throw Task.isCancelled ? CancellationError() : error
        }
    }

    /// What an import left that was under way when the app ended.
    public func removeUnfinishedImports() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: storage.environments.path)) ?? [] where name.hasPrefix(Self.unfinished) {
            try? FileManager.default.removeItem(at: storage.environments.appendingPathComponent(name))
        }
    }
}
