import Foundation
import GRDB
import Testing
@testable import ExeHarborCore

@Suite("Steam games")
struct SteamTests {
    static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func file(_ url: URL, _ text: String = "", size: Int = 0) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (Data(text.utf8) + Data(count: size)).write(to: url)
    }

    static func manifest(_ appID: Int, name: String, folder: String, flags: Int) -> String {
        """
        "AppState"
        {
        \t"appid"\t\t"\(appID)"
        \t"name"\t\t"\(name)"
        \t"StateFlags"\t\t"\(flags)"
        \t"installdir"\t\t"\(folder)"
        \t"InstalledDepots"
        \t{
        \t\t"1" { "manifest" "2" }
        \t}
        }
        """
    }

    @Test func readsKeyValuesText() {
        let parsed = SteamLibrary.parse("""
        // a comment
        "LibraryFolders"
        {
            "0" { "path" "C:\\\\Program Files (x86)\\\\Steam" "label" "" }
            "Quote" "say \\"hi\\""
        }
        """)
        let folders = parsed["libraryfolders"] as? [String: Any]
        #expect((folders?["0"] as? [String: Any])?["path"] as? String == "C:\\Program Files (x86)\\Steam")
        #expect((folders?["0"] as? [String: Any])?["label"] as? String == "")
        #expect(folders?["quote"] as? String == "say \"hi\"")
        // A file cut short keeps what it has.
        #expect((SteamLibrary.parse("\"AppState\" { \"appid\" \"10\" \"name\"")["appstate"] as? [String: Any])?["appid"] as? String == "10")
    }

    @Test func installedGamesOfEveryLibraryOnce() throws {
        let root = try Self.temporaryFolder()
        let prefix = root.appendingPathComponent("prefix")
        let steam = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        let apps = steam.appendingPathComponent("steamapps")
        // A second library on drive D:, a folder elsewhere on the Mac.
        let other = root.appendingPathComponent("Volume/SteamLibrary")
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/d:").path,
                                                   withDestinationPath: root.appendingPathComponent("Volume").path)
        try Self.file(apps.appendingPathComponent("libraryfolders.vdf"), """
        "libraryfolders"
        {
            "0" { "path" "C:\\\\Program Files (x86)\\\\Steam" }
            "1" { "path" "D:\\\\SteamLibrary" }
            "2" { "path" "E:\\\\Gone" }
        }
        """)
        try Self.file(steam.appendingPathComponent("steam.exe"))
        try Self.file(apps.appendingPathComponent("appmanifest_10.acf"), Self.manifest(10, name: "Installed", folder: "Installed", flags: 4))
        try Self.file(apps.appendingPathComponent("common/Installed/game.exe"))
        // Updating: still installed (bit 4 with others).
        try Self.file(apps.appendingPathComponent("appmanifest_20.acf"), Self.manifest(20, name: "Updating", folder: "Updating", flags: 1030))
        try Self.file(apps.appendingPathComponent("common/Updating/game.exe"))
        // Downloading for the first time: not yet.
        try Self.file(apps.appendingPathComponent("appmanifest_30.acf"), Self.manifest(30, name: "Downloading", folder: "Downloading", flags: 1026))
        try Self.file(apps.appendingPathComponent("common/Downloading/game.exe"))
        // A manifest whose folder is gone.
        try Self.file(apps.appendingPathComponent("appmanifest_40.acf"), Self.manifest(40, name: "Missing", folder: "Missing", flags: 4))
        // On drive D:, and the same id once more there.
        let otherApps = other.appendingPathComponent("steamapps")
        try Self.file(otherApps.appendingPathComponent("appmanifest_50.acf"), Self.manifest(50, name: "On D", folder: "OnD", flags: 4))
        try Self.file(otherApps.appendingPathComponent("common/OnD/game.exe"))
        try Self.file(otherApps.appendingPathComponent("appmanifest_10.acf"), Self.manifest(10, name: "Installed", folder: "Copy", flags: 4))
        try Self.file(otherApps.appendingPathComponent("common/Copy/game.exe"))

        let folders = SteamLibrary.libraryFolders(steam: steam.appendingPathComponent("steam.exe"), prefix: prefix)
        // C: once though listed twice, then D:; E: has no drive in the environment.
        #expect(folders.map { $0.standardizedFileURL.path } == [steam.standardizedFileURL.path, other.standardizedFileURL.path])
        let games = SteamLibrary.games(steam: steam.appendingPathComponent("steam.exe"), prefix: prefix)
        #expect(games.map(\.appID) == [10, 20, 50])
        #expect(games.map(\.name) == ["Installed", "Updating", "On D"])
        #expect(games.last?.folder.standardizedFileURL.path.hasSuffix("Volume/SteamLibrary/steamapps/common/OnD") == true)
        // A game is uninstalled only when its manifest is gone, not while it downloads or is unreadable.
        try Self.file(apps.appendingPathComponent("appmanifest_60.acf"), "")
        #expect(SteamLibrary.appIDsWithManifest(steam: steam.appendingPathComponent("steam.exe"), prefix: prefix) == [10, 20, 30, 40, 50, 60])
    }

    @Test func theGamesProgramIsItsLargestExecutable() throws {
        let game = try Self.temporaryFolder().appendingPathComponent("steamapps/common/Lyra")
        // Unreal: a small starter at the top, the game in Binaries/Win64.
        try Self.file(game.appendingPathComponent("Lyra.exe"), size: 300)
        try Self.file(game.appendingPathComponent("Lyra/Binaries/Win64/Lyra-Win64-Shipping.exe"), size: 5000)
        try Self.file(game.appendingPathComponent("Engine/Binaries/Win64/CrashReportClient.exe"), size: 9000)
        try Self.file(game.appendingPathComponent("Redistributables/Launcher-Setup.exe"), size: 90000)
        try Self.file(game.appendingPathComponent("_CommonRedist/vcredist/vc_redist.x64.exe"), size: 90000)
        try Self.file(game.appendingPathComponent("BattlEye/BEService_x64.exe"), size: 90000)
        try Self.file(game.appendingPathComponent("a/b/c/d/Deep.exe"), size: 90000)
        try Self.file(game.appendingPathComponent("unins000.exe"), size: 90000)
        #expect(SteamLibrary.mainExecutable(in: game)?.lastPathComponent == "Lyra-Win64-Shipping.exe")
        #expect(SteamLibrary.gameFolder(of: game.appendingPathComponent("Lyra/Binaries/Win64/Lyra-Win64-Shipping.exe"))?.path == game.path)
        #expect(SteamLibrary.gameFolder(of: game.deletingLastPathComponent()) == nil)

        // Steam's redistributables have no program of their own.
        let shared = game.deletingLastPathComponent().appendingPathComponent("Steamworks Shared")
        try Self.file(shared.appendingPathComponent("_CommonRedist/DirectX/Jun2010/DXSETUP.exe"), size: 500)
        #expect(SteamLibrary.mainExecutable(in: shared) == nil)
    }

    @Test func aGamesOwnSettingsByItsAppID() {
        #expect(Mach9Adapter.steamGameRule(appID: 3240220, product: nil, maxFrameRate: nil, frameLog: false) == nil)
        #expect(Mach9Adapter.steamGameRule(appID: 3240220, product: "Grand Theft Auto V", maxFrameRate: 90, frameLog: false)
                == "exe=steam:3240220;product=Grand Theft Auto V;env=DXMT_CONFIG=d3d11.preferredMaxFrameRate=90%3B")
        let overlay = Mach9Adapter.steamGameRule(appID: 7, product: "A;B 100%", maxFrameRate: nil, frameLog: true)
        #expect(overlay == "exe=steam:7;product=A%3BB 100%25;env=MTL_HUD_DISABLE_MENU_BAR=1;env=MTL_HUD_ENABLED=1;"
                + "env=MTL_HUD_LOG_ENABLED=1;env=MTL_HUD_OPACITY=0;env=MTL_LOG_TO_STDERR=1")
        #expect(Mach9Adapter.steamGameRule(appID: 7, product: "Game", direct3D12Driver: .vkd3d, maxFrameRate: nil, frameLog: false)
                == "exe=steam:7;product=Game;dxgi=dxmt-vkd3d")
        #expect(SteamLibrary.runAddress(271590) == "steam://rungameid/271590")
    }

    @Test func aGamesShortcutOpensSteams() {
        let text = LaunchConfig.forwarding(to: URL(fileURLWithPath: "/Users/x/Applications/ExeHarbor/Steam.app"),
                                           arguments: ["steam://rungameid/10"])
        #expect(text == "open /Users/x/Applications/ExeHarbor/Steam.app\narg steam://rungameid/10\n")
    }

    @Test func aLibraryFromBeforeSteamGamesKeepsItsPrograms() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v1")
        let environment = UUID(), program = UUID()
        try queue.write { db in
            try db.execute(sql: "INSERT INTO environment (id, name, engine, isDefault, createdAt) VALUES (?, 'Default', 'mach9-0.8.0', 1, ?)",
                           arguments: [environment, Date()])
            try db.execute(sql: """
                INSERT INTO program (id, environmentID, name, executablePath, arguments, graphics, overrides, addedAt)
                VALUES (?, ?, 'Tool', '/x/tool.exe', '[]', '', '{}', ?)
                """, arguments: [program, environment, Date()])
        }
        try AppDatabase.migrator.migrate(queue)
        let programs = try queue.read { try ProgramRecord.fetchAll($0) }
        #expect(programs.map(\.name) == ["Tool"])
        #expect(programs.first?.steamAppID == nil)

        var game = ProgramRecord(environmentID: environment, name: "Game", executablePath: "/x/game.exe", steamAppID: 271590)
        try queue.write { try game.save($0) }
        game = try #require(try queue.read { try ProgramRecord.fetchOne($0, key: game.id) })
        #expect(game.steamAppID == 271590)
    }

    @Test func aShortcutGetsThisVersionsLauncher() throws {
        let folder = try Self.temporaryFolder()
        let old = folder.appendingPathComponent("old-launcher"), new = folder.appendingPathComponent("new-launcher")
        try Data("#!/bin/sh\n# old\n".utf8).write(to: old)
        try Data("#!/bin/sh\n# new\n".utf8).write(to: new)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.path)
        let app = try ShortcutAppBuilder.build(.init(programID: UUID(), name: "Steam", iconICO: nil, isGame: false, launchConfig: "arg a\n"),
                                               launcher: old, loader: URL(fileURLWithPath: "/E/loader"), folder: folder)
        try ShortcutAppBuilder.updateConfig("arg b\n", launcher: new, loader: URL(fileURLWithPath: "/E/loader"), in: app)
        let launcher = app.appendingPathComponent("Contents/MacOS/launcher")
        #expect(FileManager.default.contentsEqual(atPath: launcher.path, andPath: new.path))
        #expect(FileManager.default.isExecutableFile(atPath: launcher.path))
        #expect(try String(contentsOf: app.appendingPathComponent("Contents/Resources/launch.conf"), encoding: .utf8) == "arg b\n")
        #expect(!FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/.launcher.new").path))
    }
}
