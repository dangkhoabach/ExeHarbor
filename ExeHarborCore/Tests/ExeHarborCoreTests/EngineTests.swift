import Foundation
import Testing
@testable import ExeHarborCore

@Suite("Engine")
struct EngineTests {
    static func system(_ major: Int, _ minor: Int) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
    }

    /// Mach9 0.9.0 needs macOS 27; macOS 26 stays on 0.4.0, the last build that runs there.
    @Test func theNewestEngineThisMacOSRuns() {
        #expect(EngineDescriptor.newest(for: Self.system(27, 0)) == .mach9v090)
        #expect(EngineDescriptor.newest(for: Self.system(27, 3)) == .mach9v090)
        #expect(EngineDescriptor.newest(for: Self.system(28, 0)) == .mach9v090)
        #expect(EngineDescriptor.newest(for: Self.system(26, 4)) == .mach9v040)
        #expect(EngineDescriptor.newest(for: Self.system(26, 9)) == .mach9v040)
        // Too old for any: the oldest, whose host check then names macOS 26.4.
        #expect(EngineDescriptor.newest(for: Self.system(26, 0)) == .mach9v040)
        #expect(EngineDescriptor.current == EngineDescriptor.newest(for: ProcessInfo.processInfo.operatingSystemVersion))
        #expect(EngineDescriptor.known.map(\.folderName) == ["mach9-0.9.0", "mach9-0.4.0"])
    }

    @Test func comparesEngineVersions() {
        #expect(EngineDescriptor.mach9v090.isAtLeast("0.6.0"))
        #expect(EngineDescriptor.mach9v090.isAtLeast("0.9.0"))
        #expect(!EngineDescriptor.mach9v040.isAtLeast("0.6.0"))
        #expect(!EngineDescriptor.mach9v090.isAtLeast("0.10.0"))
        // The translator's fix for code that writes into its own pages came with 0.6.0.
        #expect(EngineDescriptor.mach9v040.needsWritableCodeRules)
        #expect(!EngineDescriptor.mach9v090.needsWritableCodeRules)
    }

    @Test func rulesForEarlierEnginesOnly() throws {
        let json = """
        {"version": 1, "rules": [
          {"id": "fixed", "match": {"fileName": "tool.exe", "engineBelow": "0.6.0"}, "verdict": "broken", "note": "Fixed in 0.6.0"},
          {"id": "always", "match": {"fileName": "tool.exe"}, "verdict": "issues", "note": "Any engine"}
        ]}
        """
        let tool = ProgramIdentity(fileName: "tool.exe")
        #expect(try CompatDatabase(json: Data(json.utf8), engine: .mach9v040).rules(for: tool).map(\.id) == ["fixed", "always"])
        #expect(try CompatDatabase(json: Data(json.utf8), engine: .mach9v090).rules(for: tool).map(\.id) == ["always"])
    }

    /// An environment says which engine set it up through the time stamp of that engine's wine.inf.
    @Test func tellsAnEnvironmentOfAnotherEngine() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let engine = EngineLayout(root: root.appendingPathComponent("Engines/mach9-0.9.0"))
        let inf = engine.root.appendingPathComponent("share/wine/wine.inf")
        try fm.createDirectory(at: inf.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: inf)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_501_116)], ofItemAtPath: inf.path)
        let store = EnvironmentStore(storage: StorageLayout(root: root), engine: engine, descriptor: .mach9v090)
        let prefix = root.appendingPathComponent("Environments/one")
        try fm.createDirectory(at: prefix, withIntermediateDirectories: true)
        try "1794897899\n".write(to: prefix.appendingPathComponent(".update-timestamp"), atomically: true, encoding: .utf8)
        #expect(!store.isSetUpByThisEngine(prefix))
        #expect(store.needsPreparing(prefix))
        try "1796501116\n".write(to: prefix.appendingPathComponent(".update-timestamp"), atomically: true, encoding: .utf8)
        #expect(store.isSetUpByThisEngine(prefix))
    }

    @Test func findsTheEnginesAndTemplatesOfOtherBuilds() throws {
        let fm = FileManager.default
        let storage = StorageLayout(root: fm.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)"))
        defer { try? fm.removeItem(at: storage.root) }
        #expect(storage.otherEngines(than: .mach9v090).isEmpty)
        for folder in ["Engines/mach9-0.6.0", "Engines/mach9-0.9.0", "Engines/.partial", "Templates/mach9-0.6.0", "Templates/mach9-0.9.0",
                       "Templates/.building-mach9-0.9.0", "Environments/one"] {
            try fm.createDirectory(at: storage.root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        #expect(storage.otherEngines(than: .mach9v090).map { $0.path.dropFirst(storage.root.path.count) }
            == ["/Engines/mach9-0.6.0", "/Templates/mach9-0.6.0"])
        #expect(storage.otherEngines(than: .mach9v040).map(\.lastPathComponent).sorted() == ["mach9-0.6.0", "mach9-0.6.0", "mach9-0.9.0", "mach9-0.9.0"])
    }

    /// A shortcut made with an earlier engine starts the current one once its settings are written again.
    @Test func aShortcutFollowsTheEngine() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let launcher = folder.appendingPathComponent("launcher")
        try Data("#!/bin/sh\n".utf8).write(to: launcher)
        let old = URL(fileURLWithPath: "/Engines/mach9-0.4.0/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")
        let new = URL(fileURLWithPath: "/Engines/mach9-0.6.0/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")
        let app = try ShortcutAppBuilder.build(.init(programID: UUID(), name: "Tool", iconICO: nil, isGame: false, launchConfig: "arg a\n"),
                                               launcher: launcher, loader: old, folder: folder)
        let link = app.appendingPathComponent("Contents/MacOS/loader").path
        #expect(try fm.destinationOfSymbolicLink(atPath: link) == old.path)
        try ShortcutAppBuilder.updateConfig("arg b\n", launcher: launcher, loader: new, in: app)
        #expect(try fm.destinationOfSymbolicLink(atPath: link) == new.path)
        #expect(try String(contentsOf: app.appendingPathComponent("Contents/Resources/launch.conf"), encoding: .utf8) == "arg b\n")
        try ShortcutAppBuilder.updateConfig("arg c\n", launcher: launcher, loader: new, in: app)
        #expect(try fm.destinationOfSymbolicLink(atPath: link) == new.path)
    }

    /// The loader app sits at the root from Mach9 0.8.0, in lib/wine/aarch64-unix before.
    @Test func findsTheLoaderAppInEitherLayout() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let layout = EngineLayout(root: root)
        try fm.createDirectory(at: root.appendingPathComponent("lib/wine/aarch64-unix/wine.app"), withIntermediateDirectories: true)
        #expect(layout.loaderApp.path == root.appendingPathComponent("lib/wine/aarch64-unix/wine.app").path)
        try fm.createDirectory(at: root.appendingPathComponent("wine.app"), withIntermediateDirectories: true)
        #expect(layout.loaderApp.path == root.appendingPathComponent("wine.app").path)
        #expect(layout.loaderExecutable.path == root.appendingPathComponent("wine.app/Contents/MacOS/wine").path)
    }

    /// The pass over a new engine's libraries takes whatever it finds there.
    @Test func theLibraryCheckTakesAnyFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("lib/folder.dylib"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("lib/empty.so"))
        try Data("no library".utf8).write(to: folder.appendingPathComponent("lib/text.dylib"))
        EngineInstaller.letSystemCheckLibraries(in: folder)
        EngineInstaller.letSystemCheckLibraries(in: folder.appendingPathComponent("missing"))
    }
}
