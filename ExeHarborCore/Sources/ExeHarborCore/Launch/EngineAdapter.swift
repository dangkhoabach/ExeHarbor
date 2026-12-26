import Foundation

/// A ready-to-run command: what to exec, with which arguments and variables.
public struct LaunchCommand: Sendable, Equatable {
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL
}

/// The one place that knows an engine's variables and conventions; the rest
/// of ExeHarbor speaks in `LaunchPlan`s. Another engine is another adapter.
public protocol EngineAdapter: Sendable {
    var layout: EngineLayout { get }
    func command(for plan: LaunchPlan, prefix: URL) -> LaunchCommand
}

/// Mach9 0.4.0 and 0.9.0. Every variable here was checked on both builds.
public struct Mach9Adapter: EngineAdapter {
    public let layout: EngineLayout

    public init(layout: EngineLayout) { self.layout = layout }

    public func command(for plan: LaunchPlan, prefix: URL) -> LaunchCommand {
        // No debugger after a crash: winedbg takes minutes over a 32-bit process under FEX (263 s
        // for one fault), and the program only ends after it. A run with diagnostics gets it back.
        var env = EnvironmentStore.baseEnvironment(prefix: prefix, extraOverrides: ["winedbg.exe"])
        // Read only where the wineserver session starts (msync, CPU count):
        // ServerKeeper starts the session with the same values.
        env.merge(Self.sessionEnvironment(msync: plan.msync, cpuCount: plan.cpuCount)) { _, new in new }
        // Its errors only: a 32-bit process whose exception handling overflows the 64-bit stack
        // says so there and nowhere else (LogExplainer.showsNoExecuteCrash). The loader's: a DLL
        // that failed to initialize, which ends the process before its entry point
        // (LogExplainer.executablesWhereD3D9FailedToStart).
        env["WINEDEBUG"] = "-all,err+virtual,err+module" + (plan.logsModules ? ",+loaddll" : "")
        // The Performance Overlay's frame rate: the HUD invisible, its frame times in the log.
        if plan.metalHUD { env.merge(FrameLog.environment) { _, new in new } }
        // Metal paces the frames; measured: 85 on a 170 Hz display gives 85 fps. DXMT expects a
        // divisor of the display's refresh rate (60 there gave an uneven 57).
        if let fps = plan.maxFrameRate { env["DXMT_CONFIG"] = "d3d11.preferredMaxFrameRate=\(fps);" }
        let exeName = plan.executable.lastPathComponent
        // compatdb.so rule format: one line, the matcher then the settings. A rule
        // by name reaches the program also when another process starts it.
        var settings: [String] = []
        if plan.graphics == .wined3d, !plan.isInstallerPackage { settings += ["d3d9=wined3d", "dxgi=wined3d"] }
        if plan.hidesD3D12, !plan.isInstallerPackage { settings.append("dll_overrides=d3d12,d3d12core=") }
        if let driver = plan.direct3D12Driver, !plan.isInstallerPackage { settings.append(driver.setting) }
        // By name, so it reaches the game itself when a launcher of the same name starts it.
        if plan.unrealD3D11, !plan.isInstallerPackage { settings.append("arguments=-dx11") }
        // The program's own: the programs it starts keep the engine's no-execute.
        if !plan.noExecute, !plan.isInstallerPackage { settings.append("force_nx=false") }
        // No Chromium sandbox either: Wine is no security boundary, and Chromium's ARM64 builds
        // stop at its checks (Bitwarden's portable build crashes with a breakpoint without it).
        if plan.drawsWithChromium, !plan.isInstallerPackage {
            if plan.chromiumGPUInProcess { settings.append("arguments=--in-process-gpu") }
            settings.append("arguments=--no-sandbox")
        }
        // Squirrel's Update.exe (Discord, Slack…) starts the program it names after --processStart.
        let target = plan.arguments.firstIndex(of: "--processStart").flatMap { plan.arguments.indices.contains($0 + 1) ? plan.arguments[$0 + 1] : nil }
        if !settings.isEmpty { env["WINE_COMPATDB"] = (["exe=\(target ?? exeName)"] + settings).joined(separator: ";") }
        if let rulesFile = plan.rulesFile { env["WINE_COMPATDB_FILE"] = rulesFile.path }
        let program = Self.windowsPath(plan.executable, prefix: prefix)
        let arguments = plan.isInstallerPackage ? ["msiexec", "/i", program] + plan.arguments : [program] + plan.arguments
        return LaunchCommand(arguments: arguments, environment: env, workingDirectory: plan.workingDirectory)
    }

    /// Lines of a compatdb rules file (`WINE_COMPATDB_FILE`) that start
    /// these Unreal games with Direct3D 11 (ProgramInspector.unrealGamesWithD3D11).
    public static func unrealD3D11Rules(_ games: [URL]) -> [String] {
        Set(games.map(\.lastPathComponent)).sorted().map { "exe=\($0);arguments=-dx11" }
    }

    /// Lines of a compatdb rules file that give these executables wined3d for Direct3D 9
    /// (UserOverrides.wined3dExecutables), by name, so they reach the processes a program starts.
    public static func wined3dRules(_ executables: [String]) -> [String] {
        Set(executables).sorted().map { "exe=\($0);d3d9=wined3d" }
    }

    /// Lines of a compatdb rules file for programs whose code writes into the pages it runs from
    /// (ProgramInspector.programsWithWritableCode). By default the translator (FEX) loses track of
    /// such code: a racing game crashed while loading and when a race started. Checking the
    /// code before every block fixes both; single blocks keep a race at 71-77 fps instead of 32-44.
    public static func writableCodeRules(_ programs: [String]) -> [String] {
        Set(programs).sorted().map { "exe=\($0);env=FEX_SMCCHECKS=full;env=FEX_MULTIBLOCK=0" }
    }

    /// The line of a compatdb rules file that has a program load these DLLs from its own folder
    /// (ModStore.loaderDLLs) before the engine's of the same name. The engine does so by itself,
    /// but not with one that names Microsoft as its maker, as some loaders do.
    public static func nativeDLLRule(_ executable: String, _ dlls: [String]) -> String? {
        dlls.isEmpty ? nil : "exe=\(executable);dll_overrides=\(Set(dlls).sorted().joined(separator: ","))=n,b"
    }

    /// The line of Steam's rules file with a Steam game's own settings, by its app id: Steam
    /// starts the game, so they reach it through the file, which the engine reads in every
    /// process it starts, also when Steam already ran. `product`, the product name of the
    /// game's program, keeps them off the other programs that hold the id, as a launcher's
    /// web helper does. After the rules ExeHarbor ships in that file, so its own settings win: of two
    /// lines that set the same thing, the engine takes the later one. Nil when the game sets
    /// nothing of its own.
    public static func steamGameRule(appID: Int, product: String?, direct3D12Driver: Direct3D12Driver? = nil,
                                     maxFrameRate: Int?, frameLog: Bool) -> String? {
        var settings: [String] = []
        if let direct3D12Driver { settings.append(direct3D12Driver.setting) }
        if let fps = maxFrameRate { settings.append("env=DXMT_CONFIG=d3d11.preferredMaxFrameRate=\(fps)%3B") }
        if frameLog { settings += FrameLog.environment.keys.sorted().map { "env=\($0)=\(FrameLog.environment[$0]!)" } }
        guard !settings.isEmpty else { return nil }
        // The format reads `%XX` in a value as a byte, and `;` ends the value.
        let matcher = product.flatMap { $0.isEmpty ? nil : "product=" + $0.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: ";", with: "%3B").replacingOccurrences(of: "\n", with: " ") }
        return (["exe=steam:\(appID)"] + (matcher.map { [$0] } ?? []) + settings).joined(separator: ";")
    }

    public static func sessionEnvironment(msync: Bool, cpuCount: Int?) -> [String: String] {
        var env = ["WINEMSYNC": msync ? "1" : "0"]
        if let cpuCount { env["WINENCPU"] = "\(cpuCount)" }
        return env
    }

    /// A Mac path as Windows sees it: through drive C: when it is inside the
    /// prefix, through Z: (the whole disk) otherwise.
    public static func windowsPath(_ url: URL, prefix: URL? = nil) -> String {
        let path = url.standardizedFileURL.path
        if let prefix {
            let driveC = prefix.appendingPathComponent("drive_c").standardizedFileURL.path
            if path.hasPrefix(driveC + "/") {
                return "C:" + String(path.dropFirst(driveC.count)).replacingOccurrences(of: "/", with: "\\")
            }
        }
        return "Z:" + path.replacingOccurrences(of: "/", with: "\\")
    }

    /// The Mac path of a Windows path in this prefix (`C:\…`, `Z:\…`), or nil.
    public static func macPath(_ windows: String, prefix: URL) -> URL? {
        let normalized = windows.replacingOccurrences(of: "\\", with: "/")
        guard normalized.count >= 2, normalized.dropFirst().first == ":" else { return nil }
        let drive = normalized.prefix(1).lowercased()
        let rest = String(normalized.dropFirst(2))
        switch drive {
        case "c": return URL(fileURLWithPath: prefix.appendingPathComponent("drive_c").path + rest)
        case "z": return URL(fileURLWithPath: rest.isEmpty ? "/" : rest)
        default:
            let link = prefix.appendingPathComponent("dosdevices/\(drive):")
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return nil }
            let base = target.hasPrefix("/") ? URL(fileURLWithPath: target) : prefix.appendingPathComponent("dosdevices").appendingPathComponent(target)
            return URL(fileURLWithPath: base.standardizedFileURL.path + rest)
        }
    }
}

/// The file a shortcut app's launcher reads (`Contents/Resources/launch.conf`):
/// one setting per line, `env NAME=value`, `arg value`, `cwd path`, `log path`.
/// The launcher sets the variables, opens the log, changes directory and
/// execs the engine's loader through `Contents/MacOS/loader`, with the
/// arguments it was opened with after those of the file. With `open path`
/// it opens a new instance of that app with the arguments instead.
public enum LaunchConfig {
    /// A Steam game's shortcut: it opens Steam's own with the game's address, so
    /// Steam runs as itself (its name in the Dock) and starts the game, or a
    /// second steam.exe hands the address to the Steam that runs and ends.
    public static func forwarding(to app: URL, arguments: [String]) -> String {
        (["open \(app.path)"] + arguments.map { "arg \($0)" }).joined(separator: "\n") + "\n"
    }

    public static func text(_ command: LaunchCommand, log: URL) -> String {
        var lines: [String] = []
        for key in command.environment.keys.sorted() {
            lines.append("env \(key)=\(command.environment[key]!)")
        }
        lines.append("cwd \(command.workingDirectory.path)")
        lines.append("log \(log.path)")
        lines += command.arguments.map { "arg \($0)" }
        // A value holding a line break would end its line early: none may.
        return lines.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n") + "\n"
    }
}
