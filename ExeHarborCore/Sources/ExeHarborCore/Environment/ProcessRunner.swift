import Foundation

/// Starts tools and Wine processes. Output always goes to a file: Wine's
/// services inherit the descriptors they are given, so a pipe is never
/// closed while the wineserver lives, and reading one to its end hangs.
public enum ProcessRunner {
    public struct Result: Sendable {
        public let status: Int32
        public let output: String
    }

    /// Runs to the end. `log`, when given, keeps the output; otherwise it is
    /// returned and the temporary file removed.
    @discardableResult
    public static func run(_ executable: URL, _ arguments: [String], environment: [String: String] = [:],
                           currentDirectory: URL? = nil, log: URL? = nil) async throws -> Result {
        let file = log ?? FileManager.default.temporaryDirectory.appendingPathComponent("exeharbor-\(UUID().uuidString).log")
        // The handler is set before the process starts, so an exit can never be missed.
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            do {
                _ = try start(executable, arguments, environment: environment, currentDirectory: currentDirectory, log: file) {
                    continuation.resume(returning: $0.terminationStatus)
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if log == nil { try? FileManager.default.removeItem(at: file) }
        return Result(status: status, output: text)
    }

    /// Starts and returns at once; the caller watches the process.
    public static func start(_ executable: URL, _ arguments: [String], environment: [String: String] = [:],
                             currentDirectory: URL? = nil, log: URL,
                             onExit: (@Sendable (Process) -> Void)? = nil) throws -> Process {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: log)
        handle.seekToEndOfFile()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // Wine hands the Mac's variables to Windows programs: a .NET installed on the Mac
        // (DOTNET_ROOT, from a shell) would send their .NET host to a folder of Mac files.
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DOTNET_") }
            .merging(environment) { _, new in new }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        if let onExit { process.terminationHandler = onExit }
        try process.run()
        try? handle.close()
        return process
    }
}
