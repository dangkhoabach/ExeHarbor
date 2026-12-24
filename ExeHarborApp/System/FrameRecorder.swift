import AppKit
import ExeHarborCore
import Observation

/// Keeps the frame times of each run of a game that writes them (the Performance Overlay extension
/// added, and the overlay on for the game or for the Steam that started it), from its start to its
/// end, whether or not a window of ExeHarbor shows. Read from the game's log once a second.
@MainActor @Observable
final class FrameRecorder {
    static let shared = FrameRecorder(database: Library.shared.database, storage: Library.shared.storage)

    /// A game that runs, and what the session is to say about it.
    struct Source {
        /// The same for a whole run, also when a launcher gives way to the game in another process.
        let launchID: Int64
        let programID: UUID
        let pid: pid_t
        let log: URL
        var graphics = GraphicsBackend.automatic
        var maxFrameRate: Int?
    }

    struct Window: Equatable {
        let width: Int, height: Int, displayHz: Int
    }

    /// Sessions kept of each program, besides the pinned ones.
    nonisolated static let kept = 20
    /// A shorter run says nothing.
    nonisolated static let shortest: TimeInterval = 10

    /// Counts up when a session was added or taken away.
    private(set) var revision = 0
    /// By process, as of the last second.
    @ObservationIgnored private(set) var rates: [pid_t: Double] = [:]
    /// The last session on its way to the database.
    @ObservationIgnored private(set) var storing: Task<Void, Never>?
    @ObservationIgnored private var recordings: [Int64: Recording] = [:]
    @ObservationIgnored private var timer: Timer?
    private let database: AppDatabase?
    private let storage: StorageLayout

    init(database: AppDatabase?, storage: StorageLayout) {
        self.database = database
        self.storage = storage
    }

    // MARK: - Following the library

    func start() { FrameSessionFile.removeUnfinished(in: storage) }

    /// Called whenever what runs changes, and every second while something does.
    func runningChanged() {
        update(Self.sources(), at: Date(), window: Self.window)
        if Library.shared.running.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { FrameRecorder.shared.runningChanged() }
            }
        }
    }

    private static func sources() -> [Source] {
        guard AppExtension.performanceOverlay.isAdded else { return [] }
        let library = Library.shared
        return library.running.compactMap { item in
            guard let launchID = item.launchID, let program = library.programs.first(where: { $0.id == item.programID }),
                  library.writesFrameTimes(program) else { return nil }
            let steam = program.steamAppID == nil ? nil : library.steamClient(in: program.environmentID)
            return Source(launchID: launchID, programID: program.id, pid: item.id, log: library.logFile(of: program),
                          graphics: program.overrides.graphics ?? .automatic,
                          maxFrameRate: program.overrides.maxFrameRate ?? steam?.overrides.maxFrameRate)
        }
    }

    private static func window(of pid: pid_t) -> Window? {
        guard let (frame, _) = PerformanceOverlay.largestWindow(of: pid) else { return nil }
        // The window list counts from the top of the main display, AppKit from its bottom.
        let centre = CGPoint(x: frame.midX, y: (NSScreen.screens.first?.frame.height ?? 0) - frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(centre) } ?? NSScreen.main
        return Window(width: Int(frame.width), height: Int(frame.height), displayHz: screen?.maximumFramesPerSecond ?? 0)
    }

    // MARK: - Recording

    private struct Recording {
        let session = UUID()
        var source: Source
        let file: FrameSessionFile
        var reader: FrameRateReader
        /// Set with the first frames.
        var startedAt: Date?
        var window: Window?
        var reads = 0

        init(source: Source, storage: StorageLayout) {
            self.source = source
            file = FrameSessionFile(session: session, program: source.programID, storage: storage)
            reader = FrameRateReader(log: source.log, pid: source.pid)
        }

        mutating func read(at now: Date) {
            let lines = reader.read(at: now)
            guard !lines.isEmpty else { return }
            if startedAt == nil { startedAt = now }
            try? file.append(lines)
        }
    }

    /// Reads what was written since the last call, begins with the runs that are new in `sources` and ends those no longer in it.
    func update(_ sources: [Source], at now: Date, window: (pid_t) -> Window?) {
        let logs = Set(recordings.values.map(\.reader.log))
        for (id, recording) in recordings {
            var recording = recording
            recording.read(at: now)
            guard let source = sources.first(where: { $0.launchID == id }) else {
                recordings[id] = nil
                store(recording, endedAt: now)
                continue
            }
            if source.pid != recording.source.pid {
                recording.source = source
                recording.reader = FrameRateReader(log: source.log, pid: source.pid)
            }
            // Every ten seconds, and after a second: a game opens a small window first and goes full screen later.
            if recording.reads % 10 == 1, let found = window(source.pid) { recording.window = found }
            recording.reads += 1
            recordings[id] = recording
        }
        for source in sources where recordings[source.launchID] == nil {
            recordings[source.launchID] = Recording(source: source, storage: storage)
        }
        logs.forEach(FrameRateReader.cutBack)
        rates = Dictionary(recordings.values.compactMap { r in r.reader.fps.map { (r.source.pid, $0) } }) { $1 }
    }

    /// Whether a game's frame times are read here, so nobody else has to.
    func reads(_ pid: pid_t) -> Bool { recordings.values.contains { $0.source.pid == pid } }

    private func store(_ recording: Recording, endedAt: Date) {
        let database = database, storage = storage, before = storing
        storing = Task {
            await before?.value
            let changed = await Task.detached { Self.store(recording, endedAt: endedAt, in: database, storage: storage) }.value
            if changed { revision += 1 }
        }
    }

    /// Ends every session at once, when ExeHarbor quits.
    func finish() {
        for recording in recordings.values {
            var recording = recording
            recording.read(at: Date())
            _ = Self.store(recording, endedAt: Date(), in: database, storage: storage)
        }
        recordings = [:]
    }

    private nonisolated static func store(_ recording: Recording, endedAt: Date, in database: AppDatabase?, storage: StorageLayout) -> Bool {
        guard let startedAt = recording.startedAt else { return false }
        do {
            guard let database, let timeline = try recording.file.finish(), timeline.durationMs >= shortest * 1000,
                  let statistics = FrameStatistics(intervals: timeline.intervals) else {
                recording.file.remove()
                return false
            }
            try database.save(FrameSessionRecord(
                id: recording.session, programID: recording.source.programID, launchID: recording.source.launchID,
                startedAt: startedAt, endedAt: endedAt, statistics: statistics, engine: EngineDescriptor.current.folderName,
                graphics: recording.source.graphics.rawValue, maxFrameRate: recording.source.maxFrameRate,
                windowWidth: recording.window?.width, windowHeight: recording.window?.height, displayHz: recording.window?.displayHz))
            for old in try database.trimFrameSessions(of: recording.source.programID, keeping: kept) {
                FrameSessionFile(session: old, program: recording.source.programID, storage: storage).remove()
            }
            return true
        } catch {
            // Its program left the library while it ran.
            recording.file.remove()
            return false
        }
    }

    // MARK: - Sessions

    /// Newest first.
    func sessions(of program: ProgramRecord) -> [FrameSessionRecord] {
        _ = revision
        return (try? database?.frameSessions(of: program.id)) ?? []
    }

    func save(_ session: FrameSessionRecord) {
        try? database?.save(session)
        revision += 1
    }

    func delete(_ session: FrameSessionRecord) {
        try? database?.deleteFrameSession(session.id)
        FrameSessionFile(session: session.id, program: session.programID, storage: storage).remove()
        revision += 1
    }

    /// Off the main thread: a long run has a million frames.
    func timeline(of session: FrameSessionRecord) async throws -> FrameTimeline {
        let file = FrameSessionFile(session: session.id, program: session.programID, storage: storage)
        return try await Task.detached { try file.read() }.value
    }

    func removeAll(of programID: UUID) {
        try? FileManager.default.removeItem(at: storage.frameSessions(of: programID))
    }
}
