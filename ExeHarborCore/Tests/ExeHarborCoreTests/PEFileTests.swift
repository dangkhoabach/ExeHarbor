import Foundation
import ImageIO
import Testing
@testable import ExeHarborCore

@Suite("PE files")
struct PEFileTests {
    @Test func readsMachineSubsystemAndBitness() throws {
        let x64 = try PEFile(source: DataSource(PEBuilder(machine: 0x8664, is64Bit: true, subsystem: 2).build()))
        #expect(x64.machine == .x64)
        #expect(x64.is64Bit)
        #expect(x64.subsystem == .gui)

        let x86 = try PEFile(source: DataSource(PEBuilder(machine: 0x014C, is64Bit: false, subsystem: 3).build()))
        #expect(x86.machine == .x86)
        #expect(!x86.is64Bit)
        #expect(x86.subsystem == .console)

        let arm = try PEFile(source: DataSource(PEBuilder(machine: 0xAA64).build()))
        #expect(arm.machine == .arm64)
    }

    @Test func readsImportsAndDelayImportsLowercased() throws {
        let pe = try PEFile(source: DataSource(PEBuilder(imports: ["KERNEL32.dll", "d3d11.dll", "USER32.dll"],
                                                         delayImports: ["WebView2Loader.dll"]).build()))
        #expect(pe.imports == ["d3d11.dll", "kernel32.dll", "user32.dll", "webview2loader.dll"])
        #expect(pe.graphicsAPIs == [.direct3D11])
    }

    @Test func detectsDotNet() throws {
        #expect(try PEFile(source: DataSource(PEBuilder(isDotNet: true).build())).isDotNet)
        #expect(try !PEFile(source: DataSource(PEBuilder().build())).isDotNet)
    }

    @Test func readsVersionStrings() throws {
        let pe = try PEFile(source: DataSource(PEBuilder(versionStrings: [
            "CompanyName": "Northwind", "ProductName": "Example Tool", "ProductVersion": "2.5.1",
        ]).build()))
        #expect(pe.versionStrings["CompanyName"] == "Northwind")
        #expect(pe.versionStrings["ProductName"] == "Example Tool")
        #expect(pe.versionStrings["ProductVersion"] == "2.5.1")
    }

    @Test func readsVersionStringsTypedBinaryInBytes() throws {
        let pe = try PEFile(source: DataSource(PEBuilder(versionStrings: ["CompanyName": "Microsoft Corporation", "ProductName": "Runtime"],
                                                         binaryVersionStrings: true).build()))
        #expect(pe.versionStrings["CompanyName"] == "Microsoft Corporation")
        #expect(pe.versionStrings["ProductName"] == "Runtime")
    }

    @Test func buildsAnIcoFromTheIconGroup() throws {
        let pe = try PEFile(source: DataSource(PEBuilder(iconPNG: PEBuilder.redPNG()).build()))
        let ico = try #require(pe.iconData())
        let source = try #require(CGImageSourceCreateWithData(ico as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 32)
        #expect(ShortcutAppBuilder.icns(fromICO: ico) != nil)
        #expect(ShortcutAppBuilder.png(fromICO: ico) != nil)
    }

    @Test func findsWritableCode() throws {
        func pe(_ flags: UInt32) throws -> PEFile { try PEFile(source: DataSource(PEBuilder(sectionCharacteristics: flags).build())) }
        #expect(try pe(0xE000_0020).hasWritableCode)   // code, executable, writable (a patch DLL's .mvfs)
        #expect(try !pe(0x6000_0020).hasWritableCode)  // ordinary code
        #expect(try !pe(0xE000_0080).hasWritableCode)  // UPX: not marked as code
        #expect(try !pe(0xE000_0040).hasWritableCode)
        #expect(try !pe(0xC000_0040).hasWritableCode)  // writable data
    }

    @Test func findsTheOverlay() throws {
        let data = PEBuilder(overlay: Data(repeating: 7, count: 1000)).build()
        let pe = try PEFile(source: DataSource(data))
        #expect(pe.overlayOffset == data.count - 1000)
    }

    @Test func rejectsWhatIsNotPE() {
        #expect(throws: PEFile.ParseError.notPE) { try PEFile(source: DataSource(Data("hello".utf8))) }
        #expect(throws: PEFile.ParseError.notPE) { try PEFile(source: DataSource(Data(count: 4096))) }
    }

    @Test func survivesTruncatedFiles() {
        let data = PEBuilder(imports: ["a.dll"], versionStrings: ["ProductName": "X"]).build()
        for length in stride(from: 0, to: data.count, by: 37) {
            _ = try? PEFile(source: DataSource(data.prefix(length)))   // must not crash
        }
    }
}

@Suite("Program inspection")
struct ProgramInspectorTests {
    func write(_ builder: PEBuilder, name: String, in folder: URL, siblings: [String] = []) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try builder.build().write(to: url)
        for sibling in siblings {
            let path = folder.appendingPathComponent(sibling)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: path)
        }
        return url
    }

    func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)") }

    @Test func recognisesNSISByItsPayload() throws {
        var builder = PEBuilder(versionStrings: ["ProductName": "Example"])
        builder.overlay = Data(count: 8) + Data("NullsoftInst".utf8) + Data(count: 100)
        let url = try write(builder, name: "example.exe", in: temp())
        #expect(ProgramInspector.inspect(url).installer == .nsis)
    }

    @Test func recognisesInnoSetupAndMSI() throws {
        let inno = try write(PEBuilder(versionStrings: ["Comments": "This installation was built with Inno Setup."]), name: "a.exe", in: temp())
        #expect(ProgramInspector.inspect(inno).installer == .innoSetup)
        let folder = temp()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let msi = folder.appendingPathComponent("tool.msi")
        try Data(count: 10).write(to: msi)
        #expect(ProgramInspector.inspect(msi).installer == .msi)
    }

    @Test func aPlainProgramIsNoInstaller() throws {
        let url = try write(PEBuilder(versionStrings: ["ProductName": "Editor"]), name: "editor.exe", in: temp())
        let facts = ProgramInspector.inspect(url)
        #expect(facts.installer == nil)
        #expect(facts.name == "Editor")
    }

    @Test func flagsKernelAntiCheatInTheProgramsFolder() throws {
        let url = try write(PEBuilder(), name: "game.exe", in: temp(), siblings: ["EasyAntiCheat/EasyAntiCheat_EOS.sys"])
        let facts = ProgramInspector.inspect(url)
        #expect(facts.isBlocked)
        #expect(facts.risks.contains(.kernelAntiCheat("Easy Anti-Cheat")))
    }

    @Test func findsAntiCheatByWhereItAlwaysSits() throws {
        let apex = try write(PEBuilder(), name: "game.exe", in: temp(), siblings: ["avital/ApexProgress.xoe"])
        #expect(ProgramInspector.antiCheat(for: apex) == "ApexProtect")
        #expect(ProgramInspector.inspect(apex).risks.contains(.kernelAntiCheat("ApexProtect")))
        #expect(ProgramInspector.antiCheat(for: try write(PEBuilder(), name: "game.exe", in: temp())) == nil)

        // At the top of a Steam game's folder, above the program; not in the folder of another game.
        let common = temp().appendingPathComponent("steamapps/common")
        let game = try write(PEBuilder(), name: "g.exe", in: common.appendingPathComponent("Game/Binaries/Win64"))
        try FileManager.default.createDirectory(at: common.appendingPathComponent("Game/EasyAntiCheat"), withIntermediateDirectories: true)
        let other = try write(PEBuilder(), name: "o.exe", in: common.appendingPathComponent("Other"))
        #expect(ProgramInspector.antiCheat(for: game) == "Easy Anti-Cheat")
        #expect(ProgramInspector.antiCheat(for: other) == nil)

        // GTA V: a rule of its own starts it without BattlEye.
        let rule = CompatRule(id: "gta", match: .init(steamAppID: 271590), verdict: .works, set: .init(arguments: ["-nobattleye"]), note: "")
        // A rule that only picks the driver says nothing about the anti-cheat.
        let driver = CompatRule(id: "driver", match: .init(steamAppID: 10), verdict: .works, set: .init(direct3D12Driver: .mullion), note: "")
        let database = CompatDatabase(rules: [rule, driver])
        func program(_ id: Int?) -> ProgramRecord {
            ProgramRecord(environmentID: UUID(), name: "Game", executablePath: game.path, steamAppID: id)
        }
        #expect(database.antiCheat(of: program(271590)) == nil)
        #expect(database.antiCheat(of: program(10)) == "Easy Anti-Cheat")
        #expect(database.antiCheat(of: program(nil)) == "Easy Anti-Cheat")
    }

    @Test func flagsWebView2ChromiumAndDotNet() throws {
        let web = try write(PEBuilder(delayImports: ["WebView2Loader.dll"]), name: "w.exe", in: temp())
        #expect(ProgramInspector.inspect(web).risks.contains(.webView2))
        #expect(ProgramInspector.inspect(web).risks(on: .mach9v040).contains(.webView2))
        #expect(!ProgramInspector.inspect(web).risks(on: .mach9v091).contains(.webView2))
        // Chromium is not a risk any more: it gets its GPU in-process (LaunchPlan).
        let electron = try write(PEBuilder(), name: "e.exe", in: temp(), siblings: ["resources/app.asar"])
        #expect(ProgramInspector.inspect(electron).drawsWithChromium)
        let chrome = try write(PEBuilder(), name: "chrome.exe", in: temp(), siblings: ["146.0.1/chrome_elf.dll"])
        #expect(ProgramInspector.inspect(chrome).drawsWithChromium)
        let cef = try write(PEBuilder(), name: "app.exe", in: temp(), siblings: ["libcef.dll"])
        #expect(ProgramInspector.inspect(cef).drawsWithChromium)
        #expect(!ProgramInspector.inspect(web).drawsWithChromium)
        let net = try write(PEBuilder(isDotNet: true), name: "n.exe", in: temp())
        #expect(ProgramInspector.inspect(net).risks.contains(.needsWineMono))
        let core = try write(PEBuilder(), name: "c.exe", in: temp(), siblings: ["c.runtimeconfig.json"])
        #expect(ProgramInspector.inspect(core).risks.contains(.needsDotNetRuntime))
    }

    @Test func findsGraphicsDLLsTheProgramNamesInItself() throws {
        // Godot loads D3D12 and Vulkan by name and imports neither.
        let folder = temp()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("engine.exe")
        var bytes = Data("MZ....LoadLibraryW D3D12.dll ".utf8)
        bytes.append(contentsOf: "vulkan-1.dll".utf16.flatMap { [UInt8($0), 0] })
        try bytes.write(to: url)
        #expect(ProgramInspector.namedGraphics(in: url) == [.direct3D12, .vulkan])
    }

    @Test func seesD3D12ImportedByADLLNextToTheProgram() throws {
        let folder = temp()
        let qt = try write(PEBuilder(imports: ["KERNEL32.dll", "d3d12.dll", "d3d11.dll"]), name: "Qt6Gui.dll", in: folder)
        let app = try write(PEBuilder(imports: ["KERNEL32.dll"]), name: "app.exe", in: qt.deletingLastPathComponent())
        #expect(ProgramInspector.inspect(app).importsD3D12)
        let alone = try write(PEBuilder(imports: ["KERNEL32.dll"]), name: "alone.exe", in: temp())
        #expect(!ProgramInspector.inspect(alone).importsD3D12)
    }

    @Test func reportsDLLsTheEngineLacksUnlessTheProgramShipsThem() throws {
        let url = try write(PEBuilder(imports: ["KERNEL32.dll", "WinSCard.dll", "own.dll", "api-ms-win-core-x.dll"]),
                            name: "p.exe", in: temp(), siblings: ["own.dll"])
        let facts = ProgramInspector.inspect(url, engineModules: ["kernel32.dll"])
        #expect(facts.risks.contains(.missingDLLs(["winscard.dll"])))
    }

    @Test func graphicsFromTheDLLsNextToTheProgram() throws {
        let folder = temp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PEBuilder(imports: ["kernel32.dll", "d3d11.dll"]).build().write(to: folder.appendingPathComponent("Render.dll"))
        var named = PEBuilder(imports: ["kernel32.dll"]).build()
        named.append(Data("D3D12.DLL".utf8.flatMap { [$0, 0] }))
        try named.write(to: folder.appendingPathComponent("Loader.dll"))
        try PEBuilder(imports: ["opengl32.dll"]).build().write(to: folder.appendingPathComponent("QtGui.dll"))
        let siblings = ProgramInspector.listing(of: folder, depth: 1)
        #expect(ProgramInspector.neighbourGraphics(in: folder, siblings: siblings) == [.direct3D11, .direct3D12])
    }

    /// Lyra's layout: a small launcher at the root starts the game of the same
    /// name in `<Project>/Binaries/Win64`, next to Unreal's `Engine` folder.
    @Test func findsUnrealGamesWithADirect3D11Renderer() throws {
        let fm = FileManager.default
        let root = temp().appendingPathComponent("Lyra")
        defer { try? fm.removeItem(at: root.deletingLastPathComponent()) }
        let win64 = root.appendingPathComponent("LyraStarterGame/Binaries/Win64")
        try fm.createDirectory(at: win64, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Engine/Binaries/Win64"), withIntermediateDirectories: true)
        var game = PEBuilder(imports: ["kernel32.dll", "d3d11.dll", "dxgi.dll"], delayImports: ["d3d12.dll"])
        game.overlay = Data("d3d11.dll d3d12.dll".utf8)
        try game.build().write(to: win64.appendingPathComponent("LyraGame.exe"))
        try PEBuilder(imports: ["kernel32.dll"]).build().write(to: root.appendingPathComponent("LyraGame.exe"))
        try PEBuilder(imports: ["kernel32.dll"]).build().write(to: root.appendingPathComponent("Engine/Binaries/Win64/EpicWebHelper.exe"))

        #expect(ProgramInspector.inspect(root.appendingPathComponent("LyraGame.exe")).isUnrealWithD3D11)
        #expect(ProgramInspector.inspect(win64.appendingPathComponent("LyraGame.exe")).isUnrealWithD3D11)
        #expect(!ProgramInspector.inspect(root.appendingPathComponent("Engine/Binaries/Win64/EpicWebHelper.exe")).isUnrealWithD3D11)
        #expect(ProgramInspector.unrealGamesWithD3D11(in: root.deletingLastPathComponent()).map(\.lastPathComponent) == ["LyraGame.exe"])

        // Unreal's message naming all four flags is not a flag the game adds itself.
        let utf16 = { (text: String) in Data([0, 0] + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } + [0, 0]) }
        game.overlay = Data("d3d11.dll d3d12.dll".utf8)
            + utf16("-d3d12, -d3d11, -vulkan, and -opengl are mutually exclusive options") + utf16(" -dx11 ")
        try game.build().write(to: win64.appendingPathComponent("LyraGame.exe"))
        #expect(ProgramInspector.inspect(root.appendingPathComponent("LyraGame.exe")).isUnrealWithD3D11)
        // Hogwarts Legacy puts " -dx12 " on its own command line: a second flag from outside stops it.
        game.overlay = Data("d3d11.dll d3d12.dll".utf8) + utf16(" -dx12 ")
        try game.build().write(to: win64.appendingPathComponent("LyraGame.exe"))
        #expect(!ProgramInspector.inspect(root.appendingPathComponent("LyraGame.exe")).isUnrealWithD3D11)
        #expect(ProgramInspector.unrealGamesWithD3D11(in: root.deletingLastPathComponent()).isEmpty)
        game.overlay = Data("d3d11.dll d3d12.dll\0-VULKAN\0".utf8)
        try game.build().write(to: win64.appendingPathComponent("LyraGame.exe"))
        #expect(!ProgramInspector.inspect(win64.appendingPathComponent("LyraGame.exe")).isUnrealWithD3D11)

        // A game with only a Direct3D 12 renderer keeps it.
        try PEBuilder(imports: ["kernel32.dll"], delayImports: ["d3d12.dll"]).build().write(to: win64.appendingPathComponent("LyraGame.exe"))
        #expect(!ProgramInspector.inspect(root.appendingPathComponent("LyraGame.exe")).isUnrealWithD3D11)
        // Without the Engine folder it is not Unreal's layout.
        try fm.removeItem(at: root.appendingPathComponent("Engine"))
        #expect(ProgramInspector.unrealGamesWithD3D11(in: root.deletingLastPathComponent()).isEmpty)
    }

    @Test func findsProgramsWithWritableCode() throws {
        let fm = FileManager.default
        let root = temp()
        defer { try? fm.removeItem(at: root) }
        let game = root.appendingPathComponent("Game/Bin")
        // A DLL with writable code: both programs next to it load it.
        _ = try write(PEBuilder(sectionCharacteristics: 0xE000_0020), name: "patch.dll", in: game)
        _ = try write(PEBuilder(sectionCharacteristics: 0x6000_0020), name: "GameApp.exe", in: game)
        _ = try write(PEBuilder(sectionCharacteristics: 0x6000_0020), name: "Helper.exe", in: game)
        // A program with writable code of its own, and a UPX-packed one beside it.
        _ = try write(PEBuilder(sectionCharacteristics: 0xE000_0020), name: "Stub.exe", in: root)
        _ = try write(PEBuilder(sectionCharacteristics: 0xE000_0080), name: "Packed.exe", in: root)
        _ = try write(PEBuilder(sectionCharacteristics: 0xE000_0080), name: "Launcher.exe", in: root.appendingPathComponent("Game"))

        #expect(ProgramInspector.programsWithWritableCode(in: root) == ["GameApp.exe", "Helper.exe", "Stub.exe"])
        #expect(ProgramInspector.programsWithWritableCode(in: root, depth: 2) == ["Stub.exe"])
        #expect(ProgramInspector.programsWithWritableCode(in: root.appendingPathComponent("Game")) == ["GameApp.exe", "Helper.exe"])
        let downloads = try #require(fm.urls(for: .downloadsDirectory, in: .userDomainMask).first)
        #expect(ProgramInspector.programsWithWritableCode(in: downloads).isEmpty)
    }

    /// A game whose patch DLL keeps its variables in its code (lab copy, skipped elsewhere).
    @Test(.enabled(if: FileManager.default.fileExists(atPath: Lab.file("compat-lab/downloads/camtocdo/Releasephysx27").path)))
    func findsTheGameThatLoadsADLLWithWritableCode() throws {
        let folder = Lab.file("compat-lab/downloads/camtocdo")
        #expect(try PEFile(url: folder.appendingPathComponent("Releasephysx27/vfilesys.dll")).hasWritableCode)
        #expect(try !PEFile(url: folder.appendingPathComponent("Releasephysx27/Top-Kart.dll")).hasWritableCode)
        #expect(ProgramInspector.programsWithWritableCode(in: folder).contains("GameApp.exe"))
    }

    @Test func anInstallerIsKnownByItsFileNameAlone() throws {
        func facts(_ name: String) throws -> ProgramFacts {
            ProgramInspector.inspect(try write(PEBuilder(), name: name, in: temp()))
        }
        for name in ["Aurora-Tool-Setup.exe", "aurora_1.2_x64-setup.exe", "Aurora Installer.exe", "setup.exe"] {
            #expect(try facts(name).installer == .other, "\(name)")
        }
        #expect(try facts("Aurora-Tool-Setup.exe").name == "Aurora Tool")
        #expect(try facts("aurora-1.2-x64.exe").installer == nil)
    }

    @Test func readableNamesFromFileNames() {
        #expect(ProgramInspector.readableName(fromFileName: "vlc-3.0.24-win64") == "vlc")
        #expect(ProgramInspector.readableName(fromFileName: "Yaak_2026.9.1_x64-setup") == "Yaak")
        #expect(ProgramInspector.readableName(fromFileName: "npp.8.9.9.1.Installer.x64") == "npp")
        #expect(ProgramInspector.readableName(fromFileName: "SteamSetup") == "SteamSetup")
        #expect(ProgramInspector.readableName(fromFileName: "7z2606-x64") == "7z2606")
        #expect(ProgramInspector.readableName(fromFileName: "setup") == "setup")
    }

    @Test func doesNotSearchSharedFoldersForDrivers() throws {
        let downloads = try #require(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first)
        #expect(ProgramInspector.isSharedUserFolder(downloads))
        #expect(ProgramInspector.isSharedUserFolder(downloads.appendingPathComponent("SomeProgram")))
        #expect(!ProgramInspector.isSharedUserFolder(FileManager.default.temporaryDirectory.appendingPathComponent("Program")))
    }
}

/// Real installers and programs from the maintainer's test folder (skipped elsewhere).
@Suite("Lab files", .enabled(if: Lab.isPresent))
struct LabFileTests {
    @Test func sevenZipInThreeArchitectures() throws {
        let p = "prefixes/g1-selfsigned-ext/drive_c"
        #expect(try PEFile(url: Lab.file("\(p)/7z64/7z.exe")).machine == .x64)
        #expect(try PEFile(url: Lab.file("\(p)/7z32/7z.exe")).machine == .x86)
        #expect(try PEFile(url: Lab.file("\(p)/7za64/7z.exe")).machine == .arm64)
    }

    @Test func installersAreRecognised() {
        #expect(ProgramInspector.inspect(Lab.file("downloads/npp/npp.8.9.9.1.Installer.x64.exe")).installer == .nsis)
        #expect(ProgramInspector.inspect(Lab.file("downloads/vlc/vlc-3.0.24-win64.exe")).installer == .nsis)
        #expect(ProgramInspector.inspect(Lab.file("downloads/steam/SteamSetup.exe")).installer == .nsis)
        #expect(ProgramInspector.inspect(Lab.file("downloads/heaven/Unigine_Heaven-4.0.exe")).installer == .innoSetup)
        #expect(ProgramInspector.inspect(Lab.file("downloads/audacity/audacity-win-4.0.2-x86_64.msi")).installer == .msi)
        #expect(ProgramInspector.inspect(Lab.file("downloads/7zip/7z2606-x64.exe")).installer != nil)
    }

    @Test func installedProgramsAreNotInstallers() {
        let npp = ProgramInspector.inspect(Lab.file("prefixes/app-npp/drive_c/Program Files/Notepad++/notepad++.exe"))
        #expect(npp.installer == nil)
        #expect(npp.name == "Notepad++")
        #expect(npp.machine == .x64)
    }

    @Test func notepadPlusPlusHasAnIcon() throws {
        let pe = try PEFile(url: Lab.file("prefixes/app-npp/drive_c/Program Files/Notepad++/notepad++.exe"))
        let ico = try #require(pe.iconData())
        #expect(ShortcutAppBuilder.icns(fromICO: ico) != nil)
    }

    @Test func keePassNeedsWineMonoAndKeePassXCLacksWinSCard() throws {
        #expect(ProgramInspector.inspect(Lab.file("prefixes/app-keepass/drive_c/KeePass/KeePass.exe")).risks.contains(.needsWineMono))
        let engine = EngineLayout(root: Lab.file("engine/v0.4.0/wine"))
        let modules = engine.moduleNames()
        #expect(modules.contains("kernel32.dll"))
        #expect(modules.contains("d3d11.dll"))
        let xc = ProgramInspector.inspect(Lab.file("prefixes/app-keepassxc/drive_c/Program Files/KeePassXC/KeePassXC.exe"), engineModules: modules)
        let missing = xc.risks.compactMap { if case .missingDLLs(let d) = $0 { d } else { nil } }.flatMap { $0 }
        #expect(missing.contains("winscard.dll"))
    }

    @Test func microsoftRedistributableNamesItsPublisher() throws {
        let file = Lab.file("downloads/vcredist/vc_redist.x64.exe")
        try #require(FileManager.default.fileExists(atPath: file.path))
        #expect(try PEFile(url: file).versionStrings["CompanyName"] == "Microsoft Corporation")
        try ComponentInstaller.checkMicrosoftFile(file, requested: URL(string: "https://aka.ms/x")!)
    }

    @Test func heavenDrawsThroughItsEngineDLL() {
        let exe = Lab.file("prefixes/app-heaven/drive_c/Heaven/bin/Heaven.exe")
        let folder = exe.deletingLastPathComponent()
        let apis = ProgramInspector.neighbourGraphics(in: folder, siblings: ProgramInspector.listing(of: folder, depth: 1))
        #expect(apis.isSuperset(of: [.direct3D9, .direct3D11]))
    }

    @Test func graphicsAPIsOfTheBenchmarks() throws {
        let gm = try PEFile(url: Lab.file("prefixes/app-gravity/drive_c/Program Files/GravityMark/bin/GravityMark.exe"))
        #expect(gm.machine == .x64)
        let arm = try PEFile(url: Lab.file("prefixes/app-gravity-arm64/drive_c/Program Files/GravityMark/bin/GravityMark.exe"))
        #expect(arm.machine == .arm64)
    }

    @Test func notepadPlusPlusStartMenuShortcut() throws {
        let prefix = Lab.file("prefixes/app-npp")
        let link = try #require(WindowsShortcut(url: prefix.appendingPathComponent("drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs/Notepad++.lnk")))
        #expect(link.target.lowercased().hasSuffix("notepad++.exe"))
        let found = InstalledProgramScanner.scan(prefix: prefix)
        #expect(found.contains { $0.executable.lastPathComponent.lowercased() == "notepad++.exe" })
        #expect(!found.contains { $0.name.lowercased().contains("uninstall") })
    }
}
