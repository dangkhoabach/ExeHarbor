import Foundation

/// The CPU benchmark of the Performance page: 7-Zip's own `b` benchmark, the
/// same release as a Windows x64 program (translated by FEX), as a Windows
/// ARM64 program (no translation) and as the Mac build, so a user sees on
/// their own Mac what translation costs.
public enum BenchRunner {
    public struct Result: Sendable, Equatable {
        public var runtime: String
        public var multiThread: Double
        public var singleThread: Double
    }

    struct Pinned {
        var url: URL
        var sha256: String
    }

    static let base = "https://github.com/ip7z/7zip/releases/download/26.06/"
    static let windowsX64 = Pinned(url: URL(string: base + "7z2606-x64.exe")!,
                                   sha256: "9b697f65ecc2d9b0152f5ee96d72dde522a7827690349d9307935dacf40f42ec")
    static let windowsARM64 = Pinned(url: URL(string: base + "7z2606-arm64.exe")!,
                                     sha256: "036a00d478ef81f4b4b85fb37b0f934d558341f3f51aa7d36d2a26454740e625")
    static let mac = Pinned(url: URL(string: base + "7z2606-mac.tar.xz")!,
                            sha256: "b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd")

    public enum Failure: Error, LocalizedError, Equatable {
        case noResult(String)

        public var errorDescription: String? {
            switch self {
            case .noResult(let runtime): "The \(runtime) run gave no result."
            }
        }
    }

    public enum Step: Sendable, Equatable {
        case preparing(Double), running(String)
    }

    /// Prepares once (downloads, a bench environment with both 7-Zip builds),
    /// then runs each build's multi- and single-thread benchmark.
    public static func run(storage: StorageLayout, store: EnvironmentStore,
                           step: @escaping @Sendable (Step) -> Void) async throws -> [Result] {
        let fm = FileManager.default
        let folder = storage.root.appendingPathComponent("Benchmark", isDirectory: true)
        let prefix = folder.appendingPathComponent("prefix", isDirectory: true)
        let native = folder.appendingPathComponent("mac/7zz")
        let engine = store.engine
        let env = EnvironmentStore.baseEnvironment(prefix: prefix)

        if !fm.fileExists(atPath: prefix.appendingPathComponent("drive_c/7za64/7z.exe").path) || !fm.fileExists(atPath: native.path) {
            try? fm.removeItem(at: folder)
            try fm.createDirectory(at: folder.appendingPathComponent("mac"), withIntermediateDirectories: true)
            try await store.prepareTemplate()
            try EnvironmentStore.clone(store.templateURL, to: prefix)
            for (index, (pin, target)) in [(windowsX64, "C:\\7z64"), (windowsARM64, "C:\\7za64")].enumerated() {
                let file = try await Downloader.fetch(pin.url, sha256: pin.sha256) { step(.preparing((Double(index) + $0) / 3)) }
                defer { try? fm.removeItem(at: file) }
                let result = try await ProcessRunner.run(engine.wine, [Mach9Adapter.windowsPath(file), "/S", "/D=\(target)"], environment: env)
                guard result.status == 0 else { throw ComponentInstaller.Failure.installerFailed("7-Zip", result.status) }
            }
            let archive = try await Downloader.fetch(mac.url, sha256: mac.sha256) { step(.preparing((2 + $0) / 3)) }
            defer { try? fm.removeItem(at: archive) }
            try EngineInstaller.run("/usr/bin/tar", ["-xJf", archive.path, "-C", native.deletingLastPathComponent().path])
        }

        let keeper = ServerKeeper(layout: engine)
        try keeper.ensureRunning(prefix: prefix, msync: true, cpuCount: nil, seconds: 30, log: storage.logs.appendingPathComponent("bench-server.log"))
        let runtimes: [(String, URL, [String])] = [
            ("Mac", native, []),
            ("Windows ARM64", engine.wine, ["C:\\7za64\\7z.exe"]),
            ("Windows x64", engine.wine, ["C:\\7z64\\7z.exe"]),
        ]
        var results: [Result] = []
        for (name, executable, prefixArgs) in runtimes {
            step(.running(name))
            let environment = executable == native ? [:] : env
            let multi = try await ProcessRunner.run(executable, prefixArgs + ["b"], environment: environment)
            let single = try await ProcessRunner.run(executable, prefixArgs + ["b", "-mmt1"], environment: environment)
            guard let m = rating(multi.output), let s = rating(single.output) else { throw Failure.noResult(name) }
            results.append(Result(runtime: name, multiThread: m, singleThread: s))
        }
        return results
    }

    /// The total rating (MIPS) on 7-Zip's last `Tot:` line. The Windows build
    /// ends its lines with CR LF.
    static func rating(_ output: String) -> Double? {
        output.split(whereSeparator: \.isNewline).last { $0.hasPrefix("Tot:") }?
            .split(whereSeparator: \.isWhitespace).last.flatMap { Double($0) }
    }
}
