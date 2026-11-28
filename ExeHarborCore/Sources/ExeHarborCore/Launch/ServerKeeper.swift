import Foundation

/// Keeps an environment's wineserver alive for a while after its last
/// program exits: the next start then skips bringing Windows' services up,
/// about twice as fast for a window and four times for a console command
/// (measured: about 1.0 s instead of 2.2 s to Notepad++'s window).
public struct ServerKeeper: Sendable {
    public let layout: EngineLayout

    public init(layout: EngineLayout) { self.layout = layout }

    /// Starts the session's wineserver if none runs, persistent for
    /// `seconds` after its last client. The session's msync and CPU count are
    /// fixed here, because only the first process of a session sets them.
    public func ensureRunning(prefix: URL, msync: Bool, cpuCount: Int?, seconds: Int, log: URL) throws {
        guard !isRunning(prefix: prefix) else { return }
        var env = EnvironmentStore.baseEnvironment(prefix: prefix)
        env.merge(Mach9Adapter.sessionEnvironment(msync: msync, cpuCount: cpuCount)) { _, new in new }
        _ = try ProcessRunner.start(layout.wineserver, ["-p\(max(0, seconds))"], environment: env, log: log)
    }

    /// Ends every program of the environment and its wineserver.
    public func stop(prefix: URL) async {
        _ = try? await ProcessRunner.run(layout.wineserver, ["-k"], environment: EnvironmentStore.baseEnvironment(prefix: prefix))
    }

    /// A wineserver keeps `/tmp/.wine-<uid>/server-<dev>-<inode>/lock`
    /// locked while it serves the prefix (dev and inode of the prefix folder,
    /// in hex). Asking who holds the lock reads nothing from the server.
    public func isRunning(prefix: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: prefix.path),
              let device = attributes[.systemNumber] as? Int, let inode = attributes[.systemFileNumber] as? Int else { return false }
        let lock = String(format: "/tmp/.wine-%d/server-%llx-%llx/lock", getuid(), UInt64(device), UInt64(inode))
        let fd = open(lock, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var query = flock()
        query.l_type = Int16(F_WRLCK)
        query.l_whence = Int16(SEEK_SET)
        guard fcntl(fd, F_GETLK, &query) == 0 else { return false }
        return query.l_type != Int16(F_UNLCK)
    }
}
