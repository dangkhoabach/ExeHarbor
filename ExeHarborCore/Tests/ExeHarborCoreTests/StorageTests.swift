import Foundation
import Synchronization
import Testing
@testable import ExeHarborCore

@Suite("Shortcuts")
struct ShortcutTests {
    /// A minimal Unicode .lnk with a LinkInfo local path and arguments.
    static func link(target: String, arguments: String) -> Data {
        func u32(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(v).littleEndian, Array.init) }
        func u16(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt16(v).littleEndian, Array.init) }
        var data = [UInt8](repeating: 0, count: 76)
        data.replaceSubrange(0..<4, with: u32(0x4C))
        data.replaceSubrange(0x14..<0x18, with: u32(0x2 | 0x20 | 0x80))   // LinkInfo, arguments, Unicode
        let base = Array(target.utf8) + [0]
        var info = [UInt8]()
        info += u32(0)                 // size, set below
        info += u32(0x1C)              // header size: ANSI paths only
        info += u32(0x1)               // VolumeIDAndLocalBasePath
        info += u32(0x1C)              // VolumeIDOffset
        info += u32(0x1C + 16)         // LocalBasePathOffset
        info += u32(0)                 // CommonNetworkRelativeLinkOffset
        info += u32(0x1C + 16 + base.count)  // CommonPathSuffixOffset
        info += [UInt8](repeating: 0, count: 16)   // VolumeID
        info += base
        info += [0]                    // empty suffix
        info.replaceSubrange(0..<4, with: u32(info.count))
        data += info
        let args = Array(arguments.utf16)
        data += u16(args.count) + args.flatMap { withUnsafeBytes(of: $0.littleEndian, Array.init) }
        return Data(data)
    }

    @Test func readsTargetAndArguments() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString).lnk")
        try Self.link(target: "C:\\Program Files\\Tool\\tool.exe", arguments: "--fast").write(to: url)
        let link = try #require(WindowsShortcut(url: url))
        #expect(link.target == "C:\\Program Files\\Tool\\tool.exe")
        #expect(link.arguments == "--fast")
        #expect(WindowsShortcut(url: URL(fileURLWithPath: "/nonexistent.lnk")) == nil)
    }

    @Test func scannerKeepsProgramsAndSkipsUninstallers() throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        let menu = prefix.appendingPathComponent("drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs/Tool")
        let program = prefix.appendingPathComponent("drive_c/Tool")
        try FileManager.default.createDirectory(at: menu, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: program, withIntermediateDirectories: true)
        try Data().write(to: program.appendingPathComponent("tool.exe"))
        try Data().write(to: program.appendingPathComponent("uninst.exe"))
        try Self.link(target: "C:\\Tool\\tool.exe", arguments: "").write(to: menu.appendingPathComponent("Tool.lnk"))
        try Self.link(target: "C:\\Tool\\uninst.exe", arguments: "").write(to: menu.appendingPathComponent("Uninstall Tool.lnk"))
        try Self.link(target: "C:\\Tool\\tool.exe", arguments: "").write(to: menu.appendingPathComponent("Tool (copy).lnk"))
        try Self.link(target: "C:\\Tool\\readme.txt", arguments: "").write(to: menu.appendingPathComponent("Readme.lnk"))
        let found = InstalledProgramScanner.scan(prefix: prefix)
        #expect(found.count == 1)
        #expect(found.first?.executable.lastPathComponent == "tool.exe")
    }

    @Test func oneShortcutPerProgramPreferringTheOneWithoutArguments() throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        let menu = prefix.appendingPathComponent("drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs/VideoLAN")
        try FileManager.default.createDirectory(at: menu, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent("drive_c/VLC"), withIntermediateDirectories: true)
        try Data().write(to: prefix.appendingPathComponent("drive_c/VLC/vlc.exe"))
        try Self.link(target: "C:\\VLC\\vlc.exe", arguments: "--reset-config vlc://quit").write(to: menu.appendingPathComponent("VLC media player - reset preferences.lnk"))
        try Self.link(target: "C:\\VLC\\vlc.exe", arguments: " ").write(to: menu.appendingPathComponent("VLC media player.lnk"))
        try Self.link(target: "C:\\VLC\\vlc.exe", arguments: "-Iskins").write(to: menu.appendingPathComponent("VLC media player skinned.lnk"))
        let found = InstalledProgramScanner.scan(prefix: prefix)
        #expect(found.map(\.name) == ["VLC media player"])
        #expect(found.first?.arguments == nil)
    }

    @Test func scannerWaitsWhileTheInstallerRuns() async throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        let menu = prefix.appendingPathComponent("drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs")
        try FileManager.default.createDirectory(at: menu, withIntermediateDirectories: true)
        let rounds = Mutex(0)
        /// The installer runs all along (its last page started a program) and adds a program in the second and the third round.
        let found = await InstalledProgramScanner.scan(prefix: prefix, since: .distantPast, every: .zero) {
            let round = rounds.withLock { $0 += 1; return $0 }
            if round == 2 || round == 3 {
                try? Data().write(to: prefix.appendingPathComponent("drive_c/tool\(round).exe"))
                try? Self.link(target: "C:\\tool\(round).exe", arguments: "").write(to: menu.appendingPathComponent("Tool \(round).lnk"))
            }
            return true
        }
        #expect(Set(found.map(\.name)) == ["Tool 2", "Tool 3"])
        #expect(rounds.withLock { $0 } == 4)
    }

    @Test func scannerStopsWhenTheInstallerIsOver() async {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        #expect(await InstalledProgramScanner.scan(prefix: prefix, since: .distantPast) { false }.isEmpty)
    }

    @Test func buildsAShortcutApp() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let launcher = folder.appendingPathComponent("launcher-stub")
        try Data("#!/bin/sh\n".utf8).write(to: launcher)
        let id = UUID()
        let pe = try PEFile(source: DataSource(PEBuilder(iconPNG: PEBuilder.redPNG()).build()))
        let app = try ShortcutAppBuilder.build(
            .init(programID: id, name: "Tool: Pro", iconICO: pe.iconData(), isGame: true, launchConfig: "arg C:\\x.exe\n"),
            launcher: launcher, loader: URL(fileURLWithPath: "/E/loader"), folder: folder)
        #expect(app.lastPathComponent == "Tool- Pro.app")
        let info = try #require(NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")))
        #expect(info["CFBundleIdentifier"] as? String == ShortcutAppBuilder.bundleID(for: id))
        #expect(info["CFBundleExecutable"] as? String == "launcher")
        #expect(info["LSSupportsGameMode"] as? Bool == true)
        #expect(info["LSAppNapIsDisabled"] as? Bool == true)
        #expect(info["CFBundleIconFile"] as? String == "AppIcon")
        #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Resources/AppIcon.icns").path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: app.appendingPathComponent("Contents/MacOS/loader").path) == "/E/loader")
        #expect(ShortcutAppBuilder.ownerID(of: app) == id)
        // Built again for the same program: same place. Another program with the same name: its own place.
        let again = try ShortcutAppBuilder.build(.init(programID: id, name: "Tool: Pro", iconICO: nil, isGame: false, launchConfig: ""),
                                                 launcher: launcher, loader: URL(fileURLWithPath: "/E/loader"), folder: folder)
        #expect(again == app)
        let other = try ShortcutAppBuilder.build(.init(programID: UUID(), name: "Tool: Pro", iconICO: nil, isGame: false, launchConfig: ""),
                                                 launcher: launcher, loader: URL(fileURLWithPath: "/E/loader"), folder: folder)
        #expect(other != app)
    }
}

@Suite("Storage")
struct StorageTests {
    @Test func launchEndAndFirstWindowKeepEachOther() throws {
        let db = try AppDatabase()
        let env = EnvironmentRecord(name: "Default", engine: "mach9-0.8.0", isDefault: true)
        try db.save(env)
        let program = ProgramRecord(environmentID: env.id, name: "Game", executablePath: "/x/game.exe", graphics: "direct3D11")
        try db.save(program)
        let first = try #require(try db.insert(LaunchRecord(programID: program.id)).id)
        let second = try #require(try db.insert(LaunchRecord(programID: program.id)).id)
        // Ended first, its window stored after: both stay.
        let end = Date()
        try db.setEnded(launch: first, at: end)
        try db.setFirstWindow(ofLaunch: first, ms: 44_660)
        let stored = try #require(try db.launch(first))
        #expect(stored.firstWindowMs == 44_660)
        #expect(abs(try #require(stored.endedAt).timeIntervalSince(end)) < 0.01)
        // The other start of the same program is untouched.
        let other = try #require(try db.launch(second))
        #expect(other.endedAt == nil && other.firstWindowMs == nil)
    }

    @Test func timedLaunchesAreTheLatestWithAWindowOldestFirst() throws {
        let db = try AppDatabase()
        let env = EnvironmentRecord(name: "Default", engine: "mach9-0.8.0", isDefault: true)
        try db.save(env)
        let program = ProgramRecord(environmentID: env.id, name: "Tool", executablePath: "/x/tool.exe")
        try db.save(program)
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        for n in 1...10 {
            let id = try #require(try db.insert(LaunchRecord(programID: program.id, startedAt: day.addingTimeInterval(Double(n) * 3600))).id)
            if n != 9 { try db.setFirstWindow(ofLaunch: id, ms: n * 100) }   // the ninth never showed a window
        }
        #expect(try db.launchCount(of: program.id) == 10)
        #expect(try db.timedLaunches(of: program.id, limit: 3).map(\.firstWindowMs) == [700, 800, 1000])
        #expect(try db.timedLaunches(of: UUID()).isEmpty)
    }

    @Test func databaseRoundTripAndCascade() throws {
        let db = try AppDatabase()
        let env = EnvironmentRecord(name: "Default", engine: "mach9-0.4.0", isDefault: true)
        try db.save(env)
        var program = ProgramRecord(environmentID: env.id, name: "Tool", executablePath: "/x/tool.exe",
                                    graphics: "direct3D11,openGL", overrides: UserOverrides(graphics: .wined3d))
        try db.save(program)
        #expect(try db.programs().first?.overrides.graphics == .wined3d)
        #expect(try db.programs().first?.graphicsAPIs == [.direct3D11, .openGL])
        var launch = try db.insert(LaunchRecord(programID: program.id))
        #expect(launch.id != nil)
        launch.firstWindowMs = 950
        try db.update(launch)
        #expect(try db.launches(of: program.id).first?.firstWindowMs == 950)
        #expect(try db.program(program.id)?.lastLaunchedAt != nil)
        program.name = "Tool 2"
        try db.save(program)
        #expect(try db.programs().map(\.name) == ["Tool 2"])
        try db.deleteEnvironment(env.id)
        #expect(try db.programs().isEmpty)
        #expect(try db.launches(of: program.id).isEmpty)
    }

    @Test func onlyOneDefaultEnvironment() throws {
        let db = try AppDatabase()
        try db.save(EnvironmentRecord(name: "A", engine: "e", isDefault: true))
        try db.save(EnvironmentRecord(name: "B", engine: "e", isDefault: true))
        #expect(try db.environments().filter(\.isDefault).map(\.name) == ["B"])
    }

    @Test func cloneCopiesAFolder() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        let source = base.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("system.reg"))
        try EnvironmentStore.clone(source, to: base.appendingPathComponent("b"))
        #expect(try String(contentsOf: base.appendingPathComponent("b/system.reg"), encoding: .utf8) == "x")
    }

    @Test func userFoldersLinkAndUnlink() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        let user = prefix.appendingPathComponent("drive_c/users/someone")
        try fm.createDirectory(at: user.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        // Wine links the Desktop too; it is taken back into the environment.
        try fm.createSymbolicLink(at: user.appendingPathComponent("Desktop"), withDestinationURL: fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop"))
        try UserFolders.set(shared: true, in: prefix)
        let target = try fm.destinationOfSymbolicLink(atPath: user.appendingPathComponent("Documents").path)
        #expect(target.hasSuffix("/Documents"))
        #expect((try? fm.destinationOfSymbolicLink(atPath: user.appendingPathComponent("Desktop").path)) == nil)
        try UserFolders.set(shared: false, in: prefix)
        #expect((try? fm.destinationOfSymbolicLink(atPath: user.appendingPathComponent("Documents").path)) == nil)
        // A folder holding files is never replaced by a link.
        try Data().write(to: user.appendingPathComponent("Documents/saved.txt"))
        try UserFolders.set(shared: true, in: prefix)
        #expect(fm.fileExists(atPath: user.appendingPathComponent("Documents/saved.txt").path))
    }

    @Test func sha256OfAKnownString() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: url)
        #expect(try Downloader.sha256Hex(of: url) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func noServerForAFolderThatNeverRan() {
        let keeper = ServerKeeper(layout: EngineLayout(root: URL(fileURLWithPath: "/E")))
        #expect(!keeper.isRunning(prefix: FileManager.default.temporaryDirectory))
    }

    @Test func mfcProgramsGetTheVisualCppRedistributable() {
        let exe = URL(fileURLWithPath: "/Apps/Tool/tool.exe")
        func facts(_ risks: [ProgramFacts.Risk]) -> ProgramFacts {
            ProgramFacts(name: "Tool", isGUI: true, graphics: [], installer: nil, risks: risks)
        }
        #expect(Component.required(by: facts([.missingDLLs(["mfc140u.dll"])]), executable: exe) == [.vcRedist])
        #expect(Component.required(by: facts([.missingDLLs(["winscard.dll"])]), executable: exe).isEmpty)
        #expect(Component.required(by: facts([.needsWineMono, .missingDLLs(["winscard.dll", "vcamp140.dll"])]), executable: exe) == [.wineMono, .vcRedist])
        #expect(LogFinding.missingDLL("mfc140u.dll").fix == .vcRedist)
        #expect(!Component.isVCRedistDLL("msvcrt.dll"))
    }

    @Test func visualCppCountsAsInstalledOnlyWithMFC() throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: prefix) }
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32")
        try FileManager.default.createDirectory(at: system32, withIntermediateDirectories: true)
        // What a fresh Wine prefix already has: its own runtime and the registry keys.
        try Data().write(to: system32.appendingPathComponent("vcruntime140.dll"))
        try "[Software\\\\Microsoft\\\\VisualStudio\\\\14.0\\\\VC\\\\Runtimes\\\\x64]".write(to: prefix.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)
        #expect(!Component.vcRedist.isInstalled(in: prefix))
        // What a program's own x64 installer leaves on ARM64: the ARM64 half only.
        try Data().write(to: system32.appendingPathComponent("mfc140u.dll"))
        #expect(!Component.vcRedist.isInstalled(in: prefix))
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64")
        try FileManager.default.createDirectory(at: syswow64, withIntermediateDirectories: true)
        try Data().write(to: syswow64.appendingPathComponent("mfc140u.dll"))
        #expect(Component.vcRedist.isInstalled(in: prefix))
    }

    @Test func visualCppComesFromTheLatestRelease() {
        // aka.ms/vs/17 serves 14.44, older than the engine's own msvcp140.
        #expect(Component.vcRedist.downloads.map(\.url.absoluteString) == [
            "https://aka.ms/vc14/vc_redist.x64.exe", "https://aka.ms/vc14/vc_redist.x86.exe",
        ])
        #expect(Component.vcRuntimeOverrides.contains("vcruntime140"))
        #expect(!Component.vcRuntimeOverrides.contains("mfc140u"))  // the engine has none
    }

    @Test func dotNetRuntimeFromRuntimeConfig() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let exe = folder.appendingPathComponent("app.exe")
        try Data().write(to: exe)
        try Data(#"{"runtimeOptions":{"framework":{"name":"Microsoft.WindowsDesktop.App","version":"8.0.0"}}}"#.utf8)
            .write(to: folder.appendingPathComponent("app.runtimeconfig.json"))
        #expect(Component.dotNetRuntime(for: exe) == .dotNetDesktop8)
        try PEBuilder(machine: 0xAA64).build().write(to: exe)
        #expect(Component.dotNetRuntime(for: exe) == .dotNetDesktop8ARM64)
    }

    /// A .NET on the Mac (DOTNET_ROOT from a shell) must not reach Windows
    /// programs; ExeHarbor's own .NET settings still do.
    @Test func theMacsDotNetVariablesStayOutOfWine() async throws {
        setenv("DOTNET_ROOT", "/Users/someone/.dotnet", 0)
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/env"), [],
                                                 environment: ["DOTNET_SYSTEM_GLOBALIZATION_USENLS": "1"])
        #expect(!result.output.contains("DOTNET_ROOT="))
        #expect(result.output.contains("DOTNET_SYSTEM_GLOBALIZATION_USENLS=1"))
    }

    /// ARM64 in dotnet, x64 in dotnet\x64 (or in dotnet, from before): each
    /// counts only for programs built for its machine, and both can be there.
    @Test func dotNetRuntimeIsInstalledForItsMachineOnly() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        let dotnet = prefix.appendingPathComponent("drive_c/Program Files/dotnet")
        defer { try? fm.removeItem(at: prefix) }
        func runtime(in folder: URL, machine: UInt16) throws {
            try fm.createDirectory(at: folder.appendingPathComponent("shared/Microsoft.WindowsDesktop.App/10.0.15"), withIntermediateDirectories: true)
            try fm.createDirectory(at: folder.appendingPathComponent("host/fxr/10.0.15"), withIntermediateDirectories: true)
            try PEBuilder(machine: machine).build().write(to: folder.appendingPathComponent("host/fxr/10.0.15/hostfxr.dll"))
        }
        // As ExeHarbor installed x64 before: in dotnet.
        try runtime(in: dotnet, machine: 0x8664)
        #expect(Component.dotNetDesktop10.isInstalled(in: prefix))
        #expect(!Component.dotNetDesktop10ARM64.isInstalled(in: prefix))
        #expect(!Component.dotNetDesktop8.isInstalled(in: prefix))
        // ARM64 replaces it in dotnet; x64 in dotnet\x64 stays beside it.
        try runtime(in: dotnet, machine: 0xAA64)
        #expect(Component.dotNetDesktop10ARM64.isInstalled(in: prefix))
        #expect(!Component.dotNetDesktop10.isInstalled(in: prefix))
        try runtime(in: dotnet.appendingPathComponent("x64"), machine: 0x8664)
        #expect(Component.dotNetDesktop10.isInstalled(in: prefix))
        #expect(Component.dotNetDesktop10ARM64.isInstalled(in: prefix))
        #expect(Component.dotNetDesktop10.downloads[0].arguments.last == #"DOTNETHOME_X64=C:\Program Files\dotnet\x64"#)
        #expect(!Component.dotNetDesktop10ARM64.downloads[0].arguments.contains { $0.hasPrefix("DOTNETHOME") })
    }

    /// A real download reports its progress as it goes (the async URLSession
    /// API never did), then checks the pinned SHA-256.
    @Test(.enabled(if: Lab.isPresent)) func downloadReportsProgress() async throws {
        final class Box: @unchecked Sendable { var values: [Double] = []; let lock = NSLock() }
        let box = Box()
        let file = try await Downloader.fetch(BenchRunner.windowsX64.url, sha256: BenchRunner.windowsX64.sha256) { value in
            box.lock.withLock { box.values.append(value) }
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let values = box.lock.withLock { box.values }
        #expect(values.count > 2)
        #expect(values.last == 1)
        #expect(values == values.sorted())
        await #expect(throws: Downloader.Failure.self) {
            _ = try await Downloader.fetch(BenchRunner.windowsX64.url, sha256: String(repeating: "0", count: 64)) { _ in }
        }
    }

    /// The pinned engine still matches the copy kept in the maintainer's test folder.
    @Test(.enabled(if: Lab.isPresent)) func pinnedEngineMatchesTheLabDownload() throws {
        let file = Lab.file("downloads/engine/wine-v0.4.0-macos-arm64.tar.xz")
        #expect(try Downloader.sha256Hex(of: file) == EngineDescriptor.mach9v040.sha256)
        try EngineInstaller.verifySignature(of: EngineLayout(root: Lab.file("engine/v0.4.0/wine")).loaderApp, teamID: "WLKUUJD25W")
        #expect(throws: (any Error).self) {
            try EngineInstaller.verifySignature(of: EngineLayout(root: Lab.file("engine/v0.4.0/wine")).loaderApp, teamID: "AAAAAAAAAA")
        }
    }
}

@Suite("Engine space")
struct EngineSpaceTests {
    @Test func refusesADiskTooFullForTheFirstRun() throws {
        let folder = FileManager.default.temporaryDirectory
        #expect(throws: EngineInstaller.Failure.self) {
            try EngineInstaller.checkSpace(for: .current, at: folder, available: 1_000_000_000)
        }
        try EngineInstaller.checkSpace(for: .current, at: folder, available: 10_000_000_000)
        // The real volume of this Mac answers too.
        try EngineInstaller.checkSpace(for: .current, at: folder)
    }
}

/// Downloads the real engine archive from GitHub (130 MB): run with
/// `EXEHARBOR_NETWORK_TESTS=1 swift test --filter Resume`.
@Suite("Resume", .enabled(if: ProcessInfo.processInfo.environment["EXEHARBOR_NETWORK_TESTS"] == "1"))
struct ResumeTests {
    final class Fractions: @unchecked Sendable {
        let lock = NSLock()
        var values: [Double] = []
        func add(_ value: Double) { lock.withLock { values.append(value) } }
        var last: Double { lock.withLock { values.last ?? 0 } }
        var first: Double { lock.withLock { values.first ?? 0 } }
    }

    @Test func anInterruptedDownloadContinues() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let descriptor = EngineDescriptor.current
        let first = Fractions()
        let task = Task { try await Downloader.fetch(descriptor.url, sha256: nil, resumeFolder: folder) { first.add($0) } }
        while first.last < 0.2 { try await Task.sleep(for: .milliseconds(50)) }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        let saved = folder.appendingPathComponent(Downloader.resumeName(for: descriptor.url))
        #expect(FileManager.default.fileExists(atPath: saved.path))

        let second = Fractions()
        let file = try await Downloader.fetch(descriptor.url, sha256: descriptor.sha256, resumeFolder: folder) { second.add($0) }
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(second.first >= 0.15, "the second run started at \(second.first), not where the first stopped")
        #expect(!FileManager.default.fileExists(atPath: saved.path))
    }
}
