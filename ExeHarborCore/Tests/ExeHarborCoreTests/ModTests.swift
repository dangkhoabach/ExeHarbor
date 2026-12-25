import CryptoKit
import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct ModTests {
    /// A game's folder, its mods and a place for archives, gone with the test.
    final class Place {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("mods-\(UUID().uuidString)").resolvingSymlinksInPath()
        var folder: URL { base.appendingPathComponent("Game") }
        var game: GameFolder { GameFolder(executable: folder.appendingPathComponent("Game.exe")) }
        var store: ModStore { ModStore(folder: base.appendingPathComponent("store"), game: game) }

        init(is64Bit: Bool = true) throws {
            try write("Game/Game.exe", Place.dll(is64Bit: is64Bit))
            try write("Game/Data/one.txt", "one")
            try write("Game/Data/two.txt", "two")
        }
        deinit { try? FileManager.default.removeItem(at: base) }

        static func dll(is64Bit: Bool = true, dotNet: Bool = false) -> Data {
            var pe = PEBuilder()
            pe.is64Bit = is64Bit
            pe.machine = is64Bit ? 0x8664 : 0x14c
            pe.isDotNet = dotNet
            return pe.build()
        }

        func write(_ path: String, _ text: String) throws { try write(path, Data(text.utf8)) }
        func write(_ path: String, _ data: Data) throws {
            let url = base.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func text(_ path: String) -> String? { try? String(contentsOf: base.appendingPathComponent(path), encoding: .utf8) }

        /// A folder of these files, as one dragged in.
        func mod(_ name: String, _ files: [String: Data]) throws -> URL {
            for (path, data) in files { try write("in/\(name)/\(path)", data) }
            return base.appendingPathComponent("in/\(name)")
        }
        func mod(_ name: String, _ files: [String: String]) throws -> URL { try mod(name, files.mapValues { Data($0.utf8) }) }

        @discardableResult
        func add(_ archive: URL, target: String? = nil) async throws -> ModStore.Report {
            let candidate = try await store.unpack(archive)
            return try store.add(candidate, target: try #require(target ?? candidate.contents.target))
        }

        /// Every file and folder of the game with what is in it.
        func tree() -> [String: String] {
            var tree: [String: String] = [:]
            for case let path as String in FileManager.default.enumerator(atPath: folder.path)! {
                let data = FileManager.default.contents(atPath: folder.appendingPathComponent(path).path)
                tree[path] = data.map { SHA256.hash(data: $0).description } ?? "/"
            }
            return tree
        }
    }

    // MARK: - Archives

    @Test func anArchiveEntryCannotLeaveItsFolder() async throws {
        for bad in ["../x", "a/../../x", "/x", "a\\..\\x", "C:\\x", "C:/x"] { #expect(ModArchive.leavesItsFolder(bad), "\(bad)") }
        for good in ["a/b", "a..b/c", "./a", "a/"] { #expect(!ModArchive.leavesItsFolder(good), "\(good)") }
        let place = try Place()
        try place.write("in/x.txt", "x")
        try place.write("in/sub/y.txt", "y")
        let archive = place.base.appendingPathComponent("bad.zip")
        try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/bsdtar"), ["-a", "-cPf", archive.path, "../x.txt"], currentDirectory: place.base.appendingPathComponent("in/sub"))
        await #expect(throws: ModArchive.Failure.unsafe("../x.txt")) { try await place.store.unpack(archive) }

        let linked = try place.mod("linked", ["Data/one.txt": "1"])
        try FileManager.default.createSymbolicLink(atPath: linked.path + "/Data/out", withDestinationPath: "/tmp")
        await #expect(throws: ModArchive.Failure.unsafe("out")) { try await place.store.unpack(linked) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.base.path + "/store/staging").isEmpty)
    }

    @Test func aPasswordedArchiveSaysSo() async throws {
        let place = try Place()
        // Zip checks a password with one byte: a wrong one passes for one file in 256, not for three at once.
        for name in ["one", "two", "three"] { try place.write("in/Data/\(name).txt", name) }
        let archive = place.base.appendingPathComponent("locked.zip")
        try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zip"), ["-qr", "-P", "secret", archive.path, "Data"], currentDirectory: place.base.appendingPathComponent("in"))
        await #expect(throws: ModArchive.Failure.password) { try await place.store.unpack(archive) }
        try place.write("broken.7z", "this is no archive")
        await #expect { try await place.store.unpack(place.base.appendingPathComponent("broken.7z")) } throws: { if case ModArchive.Failure.unreadable = $0 { true } else { false } }
    }

    @Test func namesThatAreNotASCIIAreUnpacked() async throws {
        let place = try Place()
        try place.write("in/Data/tiếng Việt.txt", "1")
        let archive = place.base.appendingPathComponent("tên.zip")
        try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", place.base.path + "/in", archive.path])
        try await place.add(archive)
        #expect(place.text("Game/Data/tiếng Việt.txt") == "1")
    }

    // MARK: - What it is

    @Test func theInstallRootIsWhereTheGamesFoldersMatch() async throws {
        let place = try Place()
        let nested = try await place.store.unpack(try place.mod("a", ["My Mod 1.2/data/new.txt": "n", "My Mod 1.2/readme.txt": "r"]))
        #expect(nested.contents == ModContents(kind: .files, source: "My Mod 1.2", target: "", files: ["data/new.txt"]))
        #expect(ModStore.Candidate(id: nested.id, archive: "Mod 1.2", contents: nested.contents).name == "Mod 1.2")
        #expect(ModStore.Candidate(id: nested.id, archive: "Mod 1.2.ZIP", contents: nested.contents).name == "Mod 1.2")
        let unknown = try await place.store.unpack(try place.mod("b", ["Wrap/stuff.bin": "s"]))
        #expect(unknown.contents == ModContents(kind: .files, source: "Wrap", target: nil, files: ["stuff.bin"]))
    }

    @Test func anUnrealGameHasItsFolderAboveAndTakesPacks() async throws {
        let place = try Place()
        try place.write("U/Game.exe", Place.dll())
        try place.write("U/Engine/x", "")
        try place.write("U/Proj/Content/Paks/a.pak", "")
        try place.write("U/Proj/Binaries/Win64/helper.exe", "")
        try place.write("U/Proj/Binaries/Win64/Game-Win64-Shipping.exe", Place.dll())
        let shipping = place.base.appendingPathComponent("U/Proj/Binaries/Win64/Game-Win64-Shipping.exe")
        // The same from the program that starts it and from the game itself.
        for executable in [place.base.appendingPathComponent("U/Game.exe"), shipping] {
            let game = GameFolder(executable: executable)
            #expect(game.root.path == place.base.path + "/U")
            #expect(game.programPath == "Proj/Binaries/Win64" && game.program.path == shipping.path)
            let store = ModStore(folder: place.base.appendingPathComponent("u-\(UUID())"), game: game)
            let pack = try await store.unpack(try place.mod("p", ["Better_P.pak": "p"]))
            #expect(pack.contents.target == "Proj/Content/Paks/~mods")
            let loader = try await store.unpack(try place.mod("l", ["dwmapi.dll": Place.dll(), "ue4ss/UE4SS.dll": Place.dll()]))
            #expect(loader.contents.kind == .loader("UE4SS") && loader.contents.target == "Proj/Binaries/Win64")
        }
    }

    @Test func aProxyDLLNextToTheProgramIsALoader() async throws {
        let place = try Place()
        let bepinex = try place.mod("BepInEx", ["winhttp.dll": Place.dll(), "BepInEx/core/BepInEx.dll": Place.dll(dotNet: true), "changelog.txt": Data()])
        let candidate = try await place.store.unpack(bepinex)
        #expect(candidate.contents.kind == .loader("BepInEx") && candidate.contents.target == "")
        #expect(candidate.contents.files == ["BepInEx/core/BepInEx.dll", "winhttp.dll"])
        #expect(!ModContents.hasLoader("BepInEx", in: place.game))
        _ = try place.store.add(candidate, target: "")
        #expect(ModContents.hasLoader("BepInEx", in: place.game))
        #expect(place.store.loaderDLLs() == ["winhttp"])
        let plugin = try await place.store.unpack(try place.mod("Plugin", ["Plugin.dll": Place.dll(dotNet: true)]))
        #expect(plugin.contents.kind == .addOn("BepInEx") && plugin.contents.target == "BepInEx/plugins")
        let script = try await place.store.unpack(try place.mod("Script", ["scripts/fix.asi": Place.dll()]))
        #expect(script.contents.kind == .addOn("ASI loader") && script.contents.files == ["scripts/fix.asi"])
    }

    @Test func a32BitLoaderForA64BitGameIsRefused() async throws {
        let place = try Place(), old = try Place(is64Bit: false)
        let both = ["x86/version.dll": Place.dll(is64Bit: false), "x64/version.dll": Place.dll()]
        let one = ["version.dll": Place.dll(is64Bit: false)]
        await #expect(throws: ModContents.Unsupported.architecture("version.dll", is64Bit: false)) { try await place.store.unpack(try place.mod("a", one)) }
        #expect(try await old.store.unpack(try old.mod("a", one)).contents.kind == .loader("version.dll"))
        #expect(try await place.store.unpack(try place.mod("b", both)).contents.source == "x64")
        #expect(try await old.store.unpack(try old.mod("b", both)).contents.source == "x86")
    }

    @Test func anArchiveWithAnInstallerScriptIsNamedUnsupported() async throws {
        let place = try Place()
        for (files, reason) in [(["x/fomod/ModuleConfig.xml": Data(), "x/Data/one.txt": Data()], ModContents.Unsupported.installerScript),
                                (["Data/new.esp": Data()], .plugInOrder), (["skse64_loader.exe": Data()], .ownLauncher("skse64_loader.exe"))] {
            await #expect(throws: reason) { try await place.store.unpack(try place.mod(UUID().uuidString, files)) }
        }
    }

    @Test func aGraphicsWrapperIsNamedUnsupported() async throws {
        let place = try Place()
        await #expect(throws: ModContents.Unsupported.graphics("dxgi.dll")) { try await place.store.unpack(try place.mod("a", ["dxgi.dll": Place.dll(), "Data/one.txt": Data()])) }
    }

    // MARK: - In the game's folder

    @Test func takingBackLeavesTheGameAsItWas() async throws {
        let place = try Place(), before = place.tree()
        let mod = try place.mod("a", ["Data/ONE.txt": "changed", "Data/new/deep/three.txt": "three"])
        let candidate = try await place.store.unpack(mod)
        #expect(try place.store.replaced(by: candidate, target: "") == ["Data/one.txt"])
        #expect(try place.store.add(candidate, target: "") == .init())
        #expect(place.text("Game/Data/one.txt") == "changed" && place.text("Game/Data/new/deep/three.txt") == "three")
        #expect(place.text("store/originals/Data/one.txt") == "one")
        #expect(try place.store.ledger().folders == ["Data/new", "Data/new/deep"] && place.store.isDeployed)
        #expect(try place.store.replaced(by: candidate, target: "") == ["Data/one.txt"])
        #expect(try place.store.takeAllBack() == .init())
        #expect(place.tree() == before && !place.store.isDeployed)
        #expect(try place.store.mods().map(\.isOn) == [false])
        try place.store.set([])
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.base.path + "/store/staging").isEmpty)
    }

    @Test func aFileTheGameChangedIsKeptNotDeleted() async throws {
        let place = try Place()
        try await place.add(try place.mod("a", ["Data/settings.ini": "default", "Tools/x.txt": "x"]))
        try place.write("Game/Data/settings.ini", "mine")
        try place.write("Game/Tools/made.log", "log")
        // Another mod does not bring the settings back to what the first had.
        try await place.add(try place.mod("b", ["Data/b.txt": "b"]))
        #expect(place.text("Game/Data/settings.ini") == "mine")
        let report = try place.store.takeAllBack()
        #expect(report.changed == ["Data/settings.ini"] && report.folders == ["Tools"])
        #expect(place.text("Game/Data/settings.ini") == "mine" && place.text("Game/Tools/made.log") == "log" && place.text("Game/Tools/x.txt") == nil)
    }

    @Test func aFileSteamReplacedIsNotOverwrittenByTheOldOriginal() async throws {
        let place = try Place()
        try await place.add(try place.mod("a", ["Data/one.txt": "mod"]))
        try place.write("Game/Data/one.txt", "one, updated")
        #expect(try place.store.takeAllBack().changed == ["Data/one.txt"])
        #expect(place.text("Game/Data/one.txt") == "one, updated" && place.text("store/outdated/Data/one.txt") == "one")
    }

    @Test func twoModsWithTheSameFileAreAConflictAndTheLaterWins() async throws {
        let place = try Place(), before = place.tree()
        try await place.add(try place.mod("a", ["Data/one.txt": "a", "Data/new.txt": "a"]))
        try await place.add(try place.mod("b", ["data/One.txt": "b", "data/new.txt": "b"]))
        var mods = try place.store.mods()
        #expect(ModStore.covered(mods) == [mods[0].id: 2])
        #expect(place.text("Game/Data/one.txt") == "b" && place.text("Game/Data/new.txt") == "b")
        // In the other order, then with that one off: the other has its files back.
        mods.reverse()
        try place.store.set(mods)
        #expect(place.text("Game/Data/one.txt") == "a" && place.text("Game/Data/new.txt") == "a")
        mods[1].isOn = false
        try place.store.set(mods)
        #expect(place.text("Game/Data/one.txt") == "b" && place.text("Game/Data/new.txt") == "b")
        try place.store.takeAllBack()
        #expect(place.tree() == before)
    }

    @Test func aDeployInterruptedHalfwayCanBeTakenBack() async throws {
        let place = try Place(), before = place.tree()
        try await place.add(try place.mod("a", ["Data/one.txt": "1", "Data/two.txt": "2", "Data/new.txt": "n"]))
        let whole = place.tree(), folder = place.base.path + "/Game/Data/", originals = place.base.path + "/store/originals/Data/"
        // The account is written, one original not moved yet, another moved and nothing in its place, a new file missing.
        func interrupt() throws {
            try FileManager.default.removeItem(atPath: folder + "one.txt")
            try FileManager.default.moveItem(atPath: originals + "one.txt", toPath: folder + "one.txt")
            try FileManager.default.removeItem(atPath: folder + "two.txt")
            try FileManager.default.removeItem(atPath: folder + "new.txt")
        }
        try interrupt()
        try place.store.set(try place.store.mods())
        #expect(place.tree() == whole && place.text("store/originals/Data/one.txt") == "one")
        try interrupt()
        #expect(try place.store.takeAllBack() == .init())
        #expect(place.tree() == before)
    }

    @Test func aModThatCannotGoInLeavesTheOthersAsTheyWere() async throws {
        let place = try Place()
        try await place.add(try place.mod("a", ["Data/one.txt": "a"]))
        try FileManager.default.createSymbolicLink(atPath: place.folder.path + "/Out", withDestinationPath: place.base.path)
        let before = place.tree()
        await #expect(throws: ModStore.Failure.blocked("Out")) { try await place.add(try place.mod("b", ["Out/x.txt": "x", "Data/one.txt": "b"])) }
        #expect(place.tree() == before)
        #expect(try place.store.mods().map(\.name) == ["a"])
        try FileManager.default.removeItem(at: place.folder)
        #expect(throws: ModStore.Failure.gameMissing) { try place.store.takeAllBack() }
        #expect(place.text("store/originals/Data/one.txt") == "one")
    }

    // MARK: - Loaders

    @Test func twoLoadersWantingTheSameDLLAreAConflict() async throws {
        let place = try Place()
        try await place.add(try place.mod("a", ["version.dll": Place.dll()]))
        let other = try await place.store.unpack(try place.mod("b", ["Version.dll": Place.dll()]))
        let free = try await place.store.unpack(try place.mod("c", ["winmm.dll": Place.dll()]))
        var mods = try place.store.mods()
        #expect(ModStore.rival(of: other.contents, target: "", among: mods)?.name == "a")
        #expect(ModStore.rival(of: free.contents, target: "", among: mods) == nil)
        mods[0].isOn = false
        #expect(ModStore.rival(of: other.contents, target: "", among: mods) == nil)
    }

    @Test func aLoaderAddsItsOverrideRuleAndTakingItBackRemovesIt() async throws {
        let place = try Place()
        try await place.add(try place.mod("a", ["winmm.dll": Place.dll(), "version.dll": Place.dll()]))
        #expect(Mach9Adapter.nativeDLLRule("Game.exe", place.store.loaderDLLs()) == "exe=Game.exe;dll_overrides=version,winmm=n,b")
        try place.store.takeAllBack()
        #expect(Mach9Adapter.nativeDLLRule("Game.exe", place.store.loaderDLLs()) == nil)
    }

    @Test func theLogSaysWhetherTheLoaderWasLoaded() async throws {
        let place = try Place(), start = Date()
        try await place.add(try place.mod("a", ["version.dll": Place.dll()]))
        let line = #"0024:trace:loaddll:build_module Loaded L"C:\\Game\\VERSION.dll" at 0000000180000000: "#
        #expect(place.store.wasLoaded(log: line + "native\n", since: start) == true)
        #expect(place.store.wasLoaded(log: line + "builtin\n", since: start) == false)
        #expect(place.store.wasLoaded(log: "nothing of the kind", since: start) == nil)
        try place.write("Game/BepInEx/LogOutput.log", "x")
        #expect(place.store.wasLoaded(log: nil, since: start.addingTimeInterval(-1)) == true)
        #expect(place.store.wasLoaded(log: nil, since: Date().addingTimeInterval(60)) == nil)
    }
}
