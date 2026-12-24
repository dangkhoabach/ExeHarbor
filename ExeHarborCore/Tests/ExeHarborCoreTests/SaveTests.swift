import CryptoKit
import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct SaveTests {
    /// An environment and a folder of backups, gone with the test.
    final class Place {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("saves-\(UUID().uuidString)").resolvingSymlinksInPath()
        var prefix: URL { base.appendingPathComponent("prefix") }
        var user: URL { prefix.appendingPathComponent("drive_c/users/me") }
        var local: URL { user.appendingPathComponent("AppData/Local") }
        var store: SaveBackupStore { SaveBackupStore(root: base.appendingPathComponent("backups"), app: "1.0") }
        let program = UUID()

        init() throws { try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: base) }

        func write(_ path: String, _ text: String = "x", at date: Date? = nil) throws {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : user.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        }

        func back(_ kind: SaveBackup.Kind = .manual, _ paths: [String] = ["AppData/Local/Game"], at date: Date = Date()) throws -> SaveBackup? {
            try store.backUp(game: "Game", program: program, paths: paths.map { Mach9Adapter.windowsPath(user.appendingPathComponent($0), prefix: prefix) },
                             prefix: prefix, kind: kind, at: date)
        }

        /// Every file and folder below `folder` with what is in it.
        func tree(_ folder: URL) -> [String: String] {
            var tree: [String: String] = [:]
            for case let path as String in FileManager.default.enumerator(atPath: folder.path)! {
                let url = folder.appendingPathComponent(path)
                if let link = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) { tree[path] = "-> \(link)"; continue }
                var isFolder: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
                tree[path] = isFolder.boolValue ? "/" : SHA256.hash(data: FileManager.default.contents(atPath: url.path)!).description
            }
            return tree
        }
    }

    static let start = Date(timeIntervalSince1970: 1_790_000_000)
    private var during: Date { Self.start.addingTimeInterval(60) }
    private var before: Date { Self.start.addingTimeInterval(-3600) }

    private func found(_ place: Place, steam: [SaveFolder] = [], game: URL? = nil) -> [String] {
        SessionChanges.folders(in: place.prefix, steam: steam, game: game, from: Self.start, to: Self.start.addingTimeInterval(600))
            .map { "\($0.folder.root.rawValue): " + $0.folder.url.path.replacingOccurrences(of: place.prefix.path + "/drive_c/", with: "") }.sorted()
    }

    @Test func filesChangedDuringTheRunNameTheirFolder() throws {
        let place = try Place()
        try place.write("AppData/Local/Game/Saved/SaveGames/1.sav", at: during)
        try place.write("AppData/LocalLow/Acme/Game/profile", at: during)
        try place.write("AppData/LocalLow/Acme/Another/profile", at: before)
        try place.write("AppData/Roaming/Game/progress.json", at: Self.start.addingTimeInterval(601))   // written as it closed
        try place.write("Saved Games/Game/auto.sav", at: during)
        try place.write("AppData/Local/Older/1.sav", at: before)
        try place.write("AppData/Local/Later/1.sav", at: Self.start.addingTimeInterval(900))
        #expect(found(place) == ["local: users/me/AppData/Local/Game", "localLow: users/me/AppData/LocalLow/Acme/Game",
                                 "roaming: users/me/AppData/Roaming/Game", "savedGames: users/me/Saved Games/Game"])
    }

    @Test func logsCachesAndDumpsAreLeftOut() throws {
        let place = try Place()
        for path in ["Saved/Logs/game.log", "ShaderCache/a.bin", "Saved/Crashes/1/x.ini", "Temp/y", "last.dmp", "output.LOG"] {
            try place.write("AppData/Local/Game/\(path)", at: during)
        }
        #expect(found(place).isEmpty)
        try place.write("AppData/Local/Game/1.sav", "12345", at: before)
        try place.write("AppData/Local/Game/2.sav", "123", at: during)
        let result = SessionChanges.folders(in: place.prefix, from: Self.start, to: Self.start.addingTimeInterval(600))
        #expect(result.map(\.bytes) == [8])   // all of its saves, none of the rest
        let backup = try #require(try place.back())
        #expect(Set(place.tree(backup.folder.appendingPathComponent("Game")).keys) == ["1.sav", "2.sav", "Saved"])
    }

    @Test func foldersOfOtherProgramsAreNotSuggested() throws {
        let place = try Place()
        for path in ["Local/Steam/htmlcache/x", "Local/Steam/widevine/x", "Local/Microsoft/Windows/x", "Local/Temp/x", "Local/NVIDIA Corporation/x",
                     "Local/CrashReportClient/Saved/x", "Roaming/Microsoft/x", "Local/loose.txt"] {
            try place.write("AppData/\(path)", at: during)
        }
        // Another user's of Windows is not the player's.
        try place.write(place.prefix.path + "/drive_c/users/Public/AppData/Local/Game/x", at: during)
        #expect(found(place).isEmpty)
    }

    @Test func aSteamGameHasItsUserdataFolder() throws {
        let place = try Place()
        let steam = place.prefix.appendingPathComponent("drive_c/Steam/steam.exe"), userdata = steam.deletingLastPathComponent().appendingPathComponent("userdata")
        try place.write(userdata.path + "/111/42/remote/save", at: during)
        try place.write(userdata.path + "/222/42/remote/save", at: before)
        try place.write(userdata.path + "/222/7/remote/save", at: during)
        let folders = SaveRoots.steamFolders(appID: 42, steam: steam)
        #expect(folders.map(\.url.path) == [userdata.path + "/111/42", userdata.path + "/222/42"])
        #expect(found(place, steam: folders) == ["steam: Steam/userdata/111/42"])   // the account that played
    }

    @Test func foldersOfTheGameItselfAreFoundApart() throws {
        let place = try Place(), game = place.prefix.appendingPathComponent("drive_c/Games/Game")
        try place.write(game.path + "/saves/1.sav", at: during)
        try place.write(game.path + "/data/big.pak", at: before)
        #expect(found(place, game: game) == ["game: Games/Game/saves"])
    }

    @Test func documentsIsOnlyAskedWhetherAFolderExists() throws {
        let place = try Place()
        var asked: [String] = []
        let folders = SaveRoots.documentsFolders(names: ["Game", "Game", "", "a/b"], company: "Acme", in: place.prefix) { url in
            asked.append(url.path)
            return url.path.hasSuffix("My Games/Game")
        }
        #expect(folders == [SaveFolder(root: .documents, url: place.user.appendingPathComponent("Documents/My Games/Game", isDirectory: true))])
        #expect(asked.map { $0.replacingOccurrences(of: place.user.path + "/Documents/", with: "") } == ["My Games/Game", "Game", "Acme/Game"])
        // Files written there during a run are not looked for: that would read the Mac's Documents.
        try place.write("Documents/My Games/Game/1.sav", at: during)
        #expect(found(place).isEmpty)
    }

    @Test func aBackupHoldsEveryFileOfItsLocations() throws {
        let place = try Place()
        try place.write("AppData/Local/Game/a/1.sav", "one", at: before)
        try place.write("AppData/Local/Game/b.ini", "two")
        try place.write("Saved Games/Game/3.sav", "three")   // the same name in another place
        try FileManager.default.createDirectory(at: place.local.appendingPathComponent("Game/empty"), withIntermediateDirectories: true)
        let backup = try #require(try place.back(.manual, ["AppData/Local/Game", "Saved Games/Game", "Saved Games/None"], at: Self.start))
        #expect(backup.info.locations.map(\.name) == ["Game", "Game 2"])
        #expect(backup.info.locations.map(\.files) == [2, 1] && backup.bytes == 11)
        #expect(backup.info.locations[0].path == #"C:\users\me\AppData\Local\Game"#)
        #expect(place.tree(backup.folder.appendingPathComponent("Game")) == place.tree(place.local.appendingPathComponent("Game")))
        #expect(backup.folder.lastPathComponent.hasSuffix(" Manual"))
        #expect(try place.back(.manual, ["AppData/Local/Nothing"]) == nil)
        #expect(throws: SaveBackup.Failure.unknownPlace(#"Q:\x"#)) {
            try place.store.backUp(game: "Game", program: place.program, paths: [#"Q:\x"#], prefix: place.prefix, kind: .manual)
        }
    }

    @Test func aFolderThatCannotBeReadIsNoEmptyBackup() throws {
        let place = try Place()
        try place.write("AppData/Local/Game/1.sav")
        try place.write("AppData/Local/Game/closed/2.sav")
        let closed = place.local.appendingPathComponent("Game/closed").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        #expect(throws: (any Error).self) { try place.back() }
        #expect(place.store.backups(of: place.program, game: "Game").isEmpty)
    }

    @Test func aBackupOfUnchangedFilesIsNotMade() throws {
        let place = try Place()
        try place.write("AppData/Local/Game/1.sav", "one")
        #expect(try place.back(.automatic, at: Self.start) != nil)
        try place.write("AppData/Local/Game/x.log", "more")
        #expect(try place.back(.automatic) == nil)
        #expect(try place.back(.manual, at: Self.start.addingTimeInterval(1)) != nil)   // asked for, it is made
        try place.write("AppData/Local/Game/1.sav", "two!")
        #expect(try place.back(.automatic) != nil)
        try FileManager.default.removeItem(at: place.local.appendingPathComponent("Game/1.sav"))
        try place.write("AppData/Local/Game/2.sav", "two!")
        #expect(try place.back(.automatic, at: Date().addingTimeInterval(5)) != nil)
    }

    @Test func onlyAutomaticBackupsCountTowardTheLimit() throws {
        let place = try Place()
        try place.write("AppData/Local/Game/1.sav", "0")
        let manual = try #require(try place.back(.manual, at: Self.start))
        for n in 1...(SaveBackupStore.keptAutomatic + 2) {
            try place.write("AppData/Local/Game/1.sav", String(repeating: "x", count: n + 1))
            #expect(try place.back(.automatic, at: Self.start.addingTimeInterval(Double(n) * 60)) != nil)
        }
        let kept = place.store.backups(of: place.program, game: "Game")
        #expect(kept.count == SaveBackupStore.keptAutomatic + 1 && kept.last?.id == manual.id)
        #expect(kept.dropLast().last?.info.date == Self.start.addingTimeInterval(180))
    }

    @Test func restoreKeepsWhatWasThereFirst() throws {
        let place = try Place(), game = place.local.appendingPathComponent("Game")
        try place.write("AppData/Local/Game/a/1.sav", "one", at: before)
        try place.write("AppData/Local/Game/Gone.sav", "gone")
        let backup = try #require(try place.back()), then = place.tree(game)
        try place.write("AppData/Local/Game/a/1.sav", "changed")
        try place.write("AppData/Local/Game/new.sav", "new")
        try FileManager.default.removeItem(at: game.appendingPathComponent("Gone.sav"))
        let changed = place.tree(game)
        let kept = try #require(try place.store.restore(backup, program: place.program, game: "Game", prefix: place.prefix))
        #expect(place.tree(game) == then)
        #expect(kept.info.kind == .beforeRestore && place.tree(kept.folder.appendingPathComponent("Game")) == changed)
        // And back again; the folder may be gone altogether, as in a new environment.
        try FileManager.default.removeItem(at: game)
        #expect(try place.store.restore(kept, program: place.program, game: "Game", prefix: place.prefix) == nil)
        #expect(place.tree(game) == changed)
    }

    @Test func restoreTakesAFileWhoseNameChangedItsCaseForTheSame() throws {
        let place = try Place(), game = place.local.appendingPathComponent("Game")
        try place.write("AppData/Local/Game/Save.dat", "one")
        let backup = try #require(try place.back())
        try FileManager.default.removeItem(at: game.appendingPathComponent("Save.dat"))
        try place.write("AppData/Local/Game/save.dat", "two")
        try place.store.restore(backup, program: place.program, game: "Game", prefix: place.prefix)
        #expect(try String(contentsOf: game.appendingPathComponent("save.dat"), encoding: .utf8) == "one")
        #expect(place.tree(game).count == 1)
    }

    @Test func restoreStopsWhenTheCopyBeforeItIsIncomplete() throws {
        let place = try Place(), game = place.local.appendingPathComponent("Game")
        try place.write("AppData/Local/Game/1.sav", "one")
        let backup = try #require(try place.back())
        try place.write("AppData/Local/Game/1.sav", "now")
        try place.write("AppData/Local/Game/closed/2.sav", "now")
        let closed = game.appendingPathComponent("closed").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        #expect(throws: (any Error).self) { try place.store.restore(backup, program: place.program, game: "Game", prefix: place.prefix) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed)
        #expect(try String(contentsOf: game.appendingPathComponent("1.sav"), encoding: .utf8) == "now")
        // Nor from a backup that lost a file.
        try FileManager.default.removeItem(at: backup.folder.appendingPathComponent("Game/1.sav"))
        #expect(throws: (any Error).self) { try place.store.restore(backup, program: place.program, game: "Game", prefix: place.prefix) }
        #expect(try String(contentsOf: game.appendingPathComponent("1.sav"), encoding: .utf8) == "now")
    }

    @Test func restoreTouchesNothingOutsideItsLocations() throws {
        let place = try Place()
        try place.write("AppData/Local/Game/1.sav", "one")
        try place.write("AppData/Local/Game/Logs/a.log", "log")
        try place.write("AppData/Local/Other/1.sav", "other")
        let backup = try #require(try place.back())
        try place.write("AppData/Local/Game/1.sav", "two")
        try place.write("AppData/Local/Game/Logs/b.log", "later log")
        var expected = place.tree(place.prefix)
        try place.store.restore(backup, program: place.program, game: "Game", prefix: place.prefix)
        let file = "drive_c/users/me/AppData/Local/Game/1.sav"
        #expect(try String(contentsOf: place.prefix.appendingPathComponent(file), encoding: .utf8) == "one")
        expected[file] = place.tree(place.prefix)[file]
        #expect(place.tree(place.prefix) == expected)
    }

    @Test func aBackupOfAnotherMacGoesToThisOnesUser() throws {
        let place = try Place(), other = place.prefix.deletingLastPathComponent().appendingPathComponent("new")
        try place.write("AppData/Local/Game/1.sav", "one")
        let backup = try #require(try place.back())
        try FileManager.default.createDirectory(at: other.appendingPathComponent("drive_c/users/you/AppData"), withIntermediateDirectories: true)
        try place.store.restore(backup, program: place.program, game: "Game", prefix: other)
        #expect(place.tree(other.appendingPathComponent("drive_c/users")).keys.sorted().last == "you/AppData/Local/Game/1.sav")
    }

    @Test func aBackupReadsBackWithoutTheDatabase() throws {
        let place = try Place()
        try place.write("AppData/Local/Game/1.sav", "one")
        let backup = try #require(try place.back(at: Self.start))
        #expect(place.store.backups(of: place.program, game: "Game") == [backup])
        #expect(place.store.backups(of: place.program, game: "Renamed") == [backup])
        #expect(place.store.backups(of: UUID(), game: "Game") == [backup])   // added to the library again
        #expect(place.store.backups(of: UUID(), game: "Gam").isEmpty)
        // A renamed game goes on in its folder.
        #expect(place.store.gameFolder(program: place.program, game: "Renamed") == backup.folder.deletingLastPathComponent())
        try place.store.delete(backup)
        #expect(place.store.backups(of: place.program, game: "Game").isEmpty)
        #expect(SaveBackupStore.fileName("A/B: C?") == "A-B- C-" && SaveBackupStore.fileName("..") == "Game")
    }

    @Test func linksInsideALocationAreCopiedAsLinks() throws {
        let place = try Place(), game = place.local.appendingPathComponent("Game")
        try place.write("AppData/Local/Game/1.sav", "one")
        try FileManager.default.createSymbolicLink(atPath: game.appendingPathComponent("latest").path, withDestinationPath: "1.sav")
        try FileManager.default.createSymbolicLink(atPath: game.appendingPathComponent("elsewhere").path, withDestinationPath: "/usr")
        let backup = try #require(try place.back())
        #expect(place.tree(backup.folder.appendingPathComponent("Game")) == place.tree(game))
        #expect(backup.bytes == 3)
    }

    @Test func whatTheUserChoseForALocationStays() throws {
        let database = try AppDatabase()
        let environment = EnvironmentRecord(name: "Default", engine: "e", isDefault: true)
        try database.save(environment)
        let program = ProgramRecord(environmentID: environment.id, name: "Game", executablePath: "/x/Game.exe")
        try database.save(program)
        func location(_ path: String) -> SaveLocationRecord { .init(programID: program.id, path: path, root: .local, isOn: true, isAdded: false) }
        var first = try #require(try database.insertNew([location(#"C:\a\Game"#)]).first)
        first.isOn = false
        try database.save(first)
        let added = try database.insertNew([location(#"c:\A\game"#), location(#"C:\b"#)])
        #expect(added.map(\.path) == [#"C:\b"#])
        #expect(try database.saveLocations(of: program.id).map(\.isOn) == [false, true])
        try database.deleteProgram(program.id)
        #expect(try database.saveLocations(of: program.id).isEmpty)
    }
}
