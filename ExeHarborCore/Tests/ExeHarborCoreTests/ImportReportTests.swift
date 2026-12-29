import Foundation
import Testing
@testable import ExeHarborCore

@Suite("Import report")
struct ImportReportTests {
    /// A bottle with a bit of everything, and an environment as it is when it is new.
    struct Typical {
        let whisky: WhiskyFixture
        let bottle: URL
        let template: URL

        init(metadata: [String: Any] = [:]) throws {
            whisky = try WhiskyFixture()
            bottle = try whisky.bottle(metadata: metadata)
            template = whisky.home.appendingPathComponent("template")
            for folder in ["Program Files/Common Files/Microsoft Shared", "Program Files/Internet Explorer", "Program Files (x86)/Common Files",
                           "ProgramData/Microsoft/Windows/Start Menu/Programs/StartUp", "ProgramData/Package Cache/{0A}", "windows/Fonts", "windows/system32",
                           "windows/syswow64", "users/Public/Documents", "users/Default", "users/example/AppData/Local/Microsoft",
                           "users/example/AppData/Local/Temp", "users/example/AppData/LocalLow",
                           "users/example/AppData/Roaming/Microsoft/Windows/Start Menu/Programs", "users/example/Saved Games", "users/example/Contacts"] {
                try FileManager.default.createDirectory(at: template.appendingPathComponent("drive_c/" + folder), withIntermediateDirectories: true)
            }
            try link("template/dosdevices/c:", to: "../drive_c")
            for name in ["Documents", "Desktop", "Downloads"] { try link("template/drive_c/users/example/\(name)", to: whisky.home.appendingPathComponent(name).path) }
            for name in ["windows/Fonts/tahoma.ttf", "ProgramData/Package Cache/{0A}/a.msi"] { try file("template/drive_c/" + name) }
            try file("template/drive_c/windows/system32/msvcp140.dll", Self.dll(byWine: false))
            for hive in ["user.reg", "system.reg"] { try file("template/" + hive, Data("WINE REGISTRY Version 2\n".utf8)) }
            for name in ["Documents", "Desktop", "Downloads"] { try file("\(name)/private \(name).txt") }
        }

        func remove() { whisky.remove() }

        func file(_ path: String, _ data: Data = Data("example".utf8)) throws {
            let url = whisky.home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        func inBottle(_ path: String, _ data: Data = Data("example".utf8)) throws {
            let url = bottle.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        func link(_ path: String, to target: String) throws {
            let url = whisky.home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }

        func linkInBottle(_ path: String, to target: String) throws {
            let url = bottle.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }

        func survey() throws -> PrefixSurvey { try PrefixSurvey(of: bottle, into: template) }
        func report(engineModules: Set<String> = []) async throws -> ImportReport {
            try await ImportReport(of: WhiskyBottle(folder: bottle), into: template, engineModules: engineModules)
        }

        static func dll(byWine: Bool) -> Data {
            var data = Data("MZ".utf8) + Data(count: 0x3E)
            data += byWine ? Data("Wine builtin DLL".utf8) : Data(count: 16)
            return data + Data(count: 0x40)
        }

        static func exe(_ name: String, company: String = "Example Company", imports: [String] = ["kernel32.dll"]) -> Data {
            PEBuilder(imports: imports, versionStrings: ["ProductName": name, "CompanyName": company]).build()
        }

        /// The folders and files of a typical bottle.
        func fill() throws {
            let me = "drive_c/users/crossover"
            for path in ["drive_c/Program Files/Example App/example.exe", "drive_c/Program Files/Example App/data/a.pak", "drive_c/Program Files/loose.txt",
                         "drive_c/Program Files/Internet Explorer/iexplore.exe", "drive_c/Program Files/Common Files/Microsoft Shared/x.dll",
                         "drive_c/Program Files/Common Files/Example/y.dll", "drive_c/Program Files (x86)/Northwind/n.exe",
                         "drive_c/ProgramData/Northwind/games.json", "drive_c/ProgramData/Package Cache/{0A}/a.msi", "drive_c/ProgramData/Package Cache/{0B}/b.msi",
                         "drive_c/ProgramData/Microsoft/Crypto/key", "drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs/Example/readme.lnk",
                         "drive_c/Games/Trò chơi/game.exe", "drive_c/note.txt", "drive_c/windows/win.ini", "drive_c/windows/Fonts/Tahoma.ttf",
                         "drive_c/windows/Fonts/example.ttf", "drive_c/windows/system32/drivers/etc/hosts", "drive_c/users/Public/Documents/Example/shared.dat",
                         "drive_c/users/someone/AppData/Local/x", "\(me)/AppData/Local/Example/settings.ini", "\(me)/AppData/Local/Temp/t.tmp",
                         "\(me)/AppData/Local/Microsoft/c.dat", "\(me)/AppData/LocalLow/Example/save.dat", "\(me)/AppData/Roaming/Example/save.dat",
                         "\(me)/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/tool.lnk", "\(me)/AppData/Roaming/Microsoft/Windows/Themes/t.theme",
                         "\(me)/Saved Games/Example/slot1", "\(me)/.example/config", "\(me)/Desktop/on the desktop.txt"] { try inBottle(path) }
            try linkInBottle("\(me)/Documents", to: whisky.home.appendingPathComponent("Documents").path)
            try linkInBottle("dosdevices/c:", to: "../drive_c")
            try linkInBottle("dosdevices/z:", to: "/")
        }
    }

    @Test func everythingInABottleHasItsPlace() throws {
        let made = try Typical()
        defer { made.remove() }
        try made.fill()
        let before = try made.whisky.signature()
        let survey = try made.survey()
        #expect(try made.whisky.signature() == before)

        let me = "drive_c/users/crossover", new = "drive_c/users/example"
        #expect(Set(survey.items.map(\.path)) == [
            "drive_c/Program Files/Example App", "drive_c/Program Files/loose.txt", "drive_c/Program Files/Common Files/Example", "drive_c/Program Files (x86)/Northwind",
            "drive_c/ProgramData/Northwind", "drive_c/ProgramData/Package Cache/{0B}", "drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs/Example",
            "drive_c/Games", "drive_c/note.txt", "drive_c/windows/Fonts/example.ttf", "drive_c/users/Public/Documents/Example",
            "\(me)/AppData/Local/Example", "\(me)/AppData/LocalLow/Example", "\(me)/AppData/Roaming/Example",
            "\(me)/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/tool.lnk", "\(me)/Saved Games/Example", "\(me)/.example", "\(me)/Desktop",
        ])
        for item in survey.items { #expect(item.destination == item.path.replacingOccurrences(of: me, with: new)) }
        let app = try #require(survey.items.first { $0.path.hasSuffix("Example App") })
        #expect(app.files == 2 && app.bytes == 14)

        #expect(Dictionary(uniqueKeysWithValues: survey.left.map { ($0.path, $0.reason) }) == [
            "drive_c/Program Files/Internet Explorer": .windows, "drive_c/Program Files/Common Files/Microsoft Shared": .windows,
            "drive_c/ProgramData/Package Cache/{0A}/a.msi": .alreadyThere,
            "drive_c/ProgramData/Microsoft/Crypto": .windows, "drive_c/windows/win.ini": .windows, "drive_c/windows/Fonts/Tahoma.ttf": .alreadyThere,
            "drive_c/windows/system32": .windows, "drive_c/users/someone": .otherProfile, "\(me)/AppData/Local/Temp": .temporary,
            "\(me)/AppData/Local/Microsoft": .windows, "\(me)/AppData/Roaming/Microsoft/Windows/Themes": .windows, "\(me)/Documents": .sharedWithMac,
        ])
        #expect(survey.links.isEmpty && survey.unreadable.isEmpty && survey.drives.isEmpty)

        #expect(try survey.misplaced(in: made.bottle) == [])
        #expect(survey.destination(of: "drive_c/Program files/example app/example.exe") == "drive_c/Program Files/Example App/example.exe")
        #expect(survey.destination(of: "\(me)/AppData/Local/Example/app.exe") == "\(new)/AppData/Local/Example/app.exe")
        #expect(survey.destination(of: "drive_c/windows/Fonts/tahoma.ttf") != nil)
        #expect(survey.destination(of: "drive_c/windows/win.ini") == nil)
    }

    @Test func neverGoesPastALink() async throws {
        let made = try Typical(metadata: ["info": ["name": "Games"]])
        defer { made.remove() }
        try made.fill()
        let home = made.whisky.home
        try made.file("Elsewhere/big/secret.dat")
        try made.linkInBottle("drive_c/Elsewhere", to: home.appendingPathComponent("Elsewhere").path)
        try made.linkInBottle("drive_c/Program Files/Round", to: "..")
        try made.linkInBottle("drive_c/Program Files/Example App/whole disk", to: "/")
        try made.linkInBottle("drive_c/users/crossover/Downloads", to: home.appendingPathComponent("Downloads").path)
        try made.linkInBottle("drive_c/users/crossover/AppData/Roaming/Round", to: made.bottle.path)
        // Going past a link shows as a folder that cannot be read.
        for name in ["Elsewhere", "Documents", "Downloads"] { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: home.appendingPathComponent(name).path) }
        defer { for name in ["Elsewhere", "Documents", "Downloads"] { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appendingPathComponent(name).path) } }

        let report = try await made.report()
        #expect(report.files.links.map(\.path) == ["drive_c/Elsewhere", "drive_c/Program Files/Round", "drive_c/users/crossover/AppData/Roaming/Round"])
        #expect(report.files.unreadable.isEmpty)
        #expect(report.files.items.first { $0.path.hasSuffix("Example App") }?.files == 2)
        #expect(report.files.left.filter { $0.reason == .sharedWithMac }.map(\.path) == ["drive_c/users/crossover/Documents", "drive_c/users/crossover/Downloads"])
    }

    @Test func drivesAndFoldersThatCannotBeRead() throws {
        let made = try Typical()
        defer { made.remove() }
        try made.fill()
        try made.file("Volume/Games/x")
        try made.linkInBottle("dosdevices/d:", to: made.whisky.home.appendingPathComponent("Volume").path)
        try made.linkInBottle("dosdevices/e:", to: "/Volumes/Not connected \(UUID().uuidString)")
        try made.linkInBottle("dosdevices/d::", to: "/dev/rdisk9")
        let closed = made.bottle.appendingPathComponent("drive_c/Program Files/Example App/data")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        let survey = try made.survey()
        #expect(survey.drives.map(\.letter) == ["D", "E"])
        #expect(survey.drives.map(\.isThere) == [true, false])
        #expect(survey.unreadable == ["drive_c/Program Files/Example App/data"])
    }

    @Test func whatAnInstallerPutIntoWindows() async throws {
        let made = try Typical(metadata: ["dxvkConfig": ["dxvk": true]])
        defer { made.remove() }
        for (name, byWine) in [("system32/kernel32.dll", true), ("system32/Example.dll", false), ("system32/msvcp140.dll", false),
                               ("system32/d3d11.dll", false), ("syswow64/d3d9.dll", false), ("syswow64/example32.ocx", false)] {
            try made.inBottle("drive_c/windows/\(name)", Typical.dll(byWine: byWine))
        }
        try made.inBottle("drive_c/windows/system32/c_1252.nls")
        try made.linkInBottle("drive_c/windows/system32/linked.dll", to: "Example.dll")
        #expect(try await made.report().files.foreignFiles == ["system32/example.dll", "syswow64/example32.ocx"])
        // Without DXVK switched on, its files are ones somebody put there.
        try WhiskyFixture.write([:], to: made.bottle.appendingPathComponent("Metadata.plist"))
        #expect(try await made.report().files.foreignFiles == ["system32/d3d11.dll", "system32/example.dll", "syswow64/d3d9.dll", "syswow64/example32.ocx"])
        try made.inBottle("winetricks.log", Data("dxvk1103\n".utf8))
        #expect(try await made.report().files.foreignFiles == ["system32/example.dll", "syswow64/example32.ocx"])
    }

    @Test func programsOfEveryKind() async throws {
        let made = try Typical()
        defer { made.remove() }
        let app = "drive_c/Program Files/Example App/example.exe", local = "drive_c/users/crossover/AppData/Local/Tool/tool.exe"
        try made.inBottle(app, Typical.exe("Example App", imports: ["d3d11.dll", "example_missing.dll"]))
        try made.inBottle("drive_c/Program Files/Example App/uninstall.exe", Typical.exe("Example App"))
        try made.inBottle(local, Typical.exe("Tool"))
        try made.inBottle("drive_c/windows/odd.exe", Typical.exe("Odd"))
        try made.inBottle("drive_c/Games/Harbor/harbor.exe", Typical.exe("Harbor"))
        try made.inBottle("drive_c/Games/Harbor/EasyAntiCheat/EasyAntiCheat.dll")
        try made.file("Volume/launcher.exe", Typical.exe("Northwind Launcher"))
        let menu = "drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs"
        try made.inBottle("\(menu)/Example App.lnk", ShortcutTests.link(target: #"C:\Program Files\Example App\example.exe"#, arguments: ""))
        try made.inBottle("\(menu)/Tool.lnk", ShortcutTests.link(target: #"C:\users\crossover\AppData\Local\Tool\tool.exe"#, arguments: "-tray"))
        func pin(_ name: String, _ path: String) -> [String: Any] { ["name": name, "url": WhiskyFixture.address(made.bottle.appendingPathComponent(path))] }
        try WhiskyFixture.write(["info": ["pins": [
            pin("My app", app), pin("Uninstall", "drive_c/Program Files/Example App/uninstall.exe"), pin("Odd", "drive_c/windows/odd.exe"),
            pin("Harbor", "drive_c/Games/Harbor/harbor.exe"), pin("Gone", "drive_c/gone.exe"),
            ["name": "Northwind", "url": WhiskyFixture.address(made.whisky.home.appendingPathComponent("Volume/launcher.exe"))],
        ], "blocklist": [WhiskyFixture.address(made.bottle.appendingPathComponent("drive_c/Program Files/Example App/uninstall.exe"))]]],
        to: made.bottle.appendingPathComponent("Metadata.plist"))
        let settings = made.bottle.appendingPathComponent("Program Settings")
        try WhiskyFixture.write(["arguments": "-windowed", "environment": ["TOKEN": "secret-value"], "locale": "ja_JP.UTF-8"], to: settings.appendingPathComponent("Example.exe.plist"))
        try WhiskyFixture.write(["arguments": "-x"], to: settings.appendingPathComponent("other.exe.plist"))
        try Data("broken".utf8).write(to: settings.appendingPathComponent("Broken.exe.plist"))

        let before = try made.whisky.signature()
        let report = try await made.report(engineModules: ["kernel32.dll", "d3d11.dll"])
        #expect(try made.whisky.signature() == before)
        #expect(report.programs.map(\.name) == ["My app", "Odd", "Harbor", "Northwind", "Tool"])
        #expect(report.programs.map(\.place) == [.environment(app), .staysBehind, .environment("drive_c/Games/Harbor/harbor.exe"), .elsewhere,
                                                 .environment("drive_c/users/example/AppData/Local/Tool/tool.exe")])
        #expect(report.programs.map(\.arguments) == [["-windowed"], [], [], [], ["-tray"]])
        #expect(report.programs[0].facts.graphics == [.direct3D11] && report.programs[0].facts.risks == [.missingDLLs(["example_missing.dll"])])
        #expect(report.programs[2].facts.isBlocked)
        #expect(report.gonePrograms == ["Gone"])
        #expect(report.programSettings == [.init(program: "Example.exe", kind: .environmentVariables(["TOKEN"])), .init(program: "Example.exe", kind: .locale("ja_JP.UTF-8")),
                                           .init(program: "other.exe", kind: .arguments(["-x"]))])
        #expect(report.unreadableSettings == ["Broken.exe.plist"])
        #expect(!"\(report)".contains("secret-value"))
    }

    /// As in a bottle Whisky has opened: the shortcuts are gone, and not every program is pinned.
    @Test func programsWithoutAPinOrShortcut() async throws {
        let made = try Typical()
        defer { made.remove() }
        for (path, name) in ["Program Files/Example App/example.exe": "Example App", "Program Files/Example App/unins000.exe": "Uninstall",
                             "Program Files (x86)/Example Company/Editor/bin/edit.exe": "Editor", "Games/Harbor/harbor.exe": "Harbor", "Games/Lantern/lantern.exe": "Lantern",
                             "Portable/tool.exe": "Tool", "Portable/more/other.exe": "Other", "users/crossover/AppData/Local/Programs/Chat/chat.exe": "Chat",
                             "Program Files/Hidden/hidden.exe": "Hidden", "Program Files/Common Files/Example/helper.exe": "Helper"] {
            // The largest is the main one.
            try made.inBottle("drive_c/" + path, Typical.exe(name) + Data(count: name == "Other" ? 0 : 1000))
        }
        try made.inBottle("drive_c/Program Files/Data only/readme.txt")
        func address(_ path: String) -> [String: Any] { WhiskyFixture.address(made.bottle.appendingPathComponent("drive_c/" + path)) }
        try WhiskyFixture.write(["info": ["pins": [["name": "My game", "url": address("Games/Harbor/harbor.exe")]], "blocklist": [address("Program Files/Hidden/hidden.exe")]]],
                                to: made.bottle.appendingPathComponent("Metadata.plist"))
        #expect(try await made.report().programs.map(\.name) == ["My game", "Lantern", "Tool", "Example App", "Editor", "Chat"])
    }

    @Test func steamAndItsGames() async throws {
        let made = try Typical()
        defer { made.remove() }
        let steam = "drive_c/Program Files (x86)/Steam"
        try made.inBottle("\(steam)/steam.exe", Typical.exe("Steam", company: "Valve Corporation"))
        try made.inBottle("\(steam)/steamapps/libraryfolders.vdf", Data(#""libraryfolders" { "0" { "path" "C:\\Program Files (x86)\\Steam" } "1" { "path" "D:\\Library" } }"#.utf8))
        for (id, name, folder) in [(10, "Harbor Quest", steam), (20, "Northwind Arena", nil), (30, "Redistributables", steam)] as [(Int, String, String?)] {
            let manifest = Data(SteamTests.manifest(id, name: name, folder: name, flags: 4).utf8)
            let game = "steamapps/common/\(name)/\(id == 30 ? "readme.txt" : "game.exe")"
            if let folder {
                try made.inBottle("\(folder)/steamapps/appmanifest_\(id).acf", manifest)
                try made.inBottle("\(folder)/\(game)", Typical.exe(name))
            } else {
                try made.file("Volume/Library/steamapps/appmanifest_\(id).acf", manifest)
                try made.file("Volume/Library/\(game)", Typical.exe(name))
            }
        }
        try made.linkInBottle("dosdevices/d:", to: made.whisky.home.appendingPathComponent("Volume").path)
        let report = try await made.report()
        #expect(report.programs.map(\.name) == ["Steam", "Harbor Quest", "Northwind Arena"])
        #expect(report.programs.map(\.steamAppID) == [nil, 10, 20])
        #expect(report.programs.map(\.place) == [.environment("\(steam)/steam.exe"), .environment("\(steam)/steamapps/common/Harbor Quest/game.exe"), .elsewhere])
        #expect(report.files.drives.map(\.letter) == ["D"])
    }

    @Test func settingsAndComponents() async throws {
        let made = try Typical()
        defer { made.remove() }
        // An untouched bottle has nothing to say.
        var report = try await made.report()
        #expect(report.settings.isEmpty && report.components.isEmpty && report.programs.isEmpty && !report.retina && report.registryKeys == 0)

        try WhiskyFixture.write(["wineConfig": ["windowsVersion": "win7", "enhancedSync": ["esync": [String: Any]()], "avxEnabled": true],
                                 "metalConfig": ["metalHud": true, "metalTrace": true, "dxrEnabled": true], "dxvkConfig": ["dxvk": true]],
                                to: made.bottle.appendingPathComponent("Metadata.plist"))
        try made.inBottle("winetricks.log", Data("vcrun2019\ncorefonts\nd3dcompiler_47\ndotnet48\nvcrun2019\nwin10\n-q\n# a line\n".utf8))
        try made.inBottle("user.reg", Data(#"""
        WINE REGISTRY Version 2

        [Software\\Example Vendor\\App] 1
        "folder"="C:\\users\\crossover\\a"
        "state"=hex:43,3a,5c,75,73,65,72,73,5c,63,72,6f,73,73,6f,76,65,72,5c,61

        [Software\\Wine\\Mac Driver] 1
        "RetinaMode"="Y"

        """#.utf8))
        try made.inBottle("system.reg", Data(#"""
        WINE REGISTRY Version 2

        [Software\\Classes\\.example] 1
        @="Example.File"

        [Software\\Classes\\Example.File\\shell\\open\\command] 1
        @="\"C:\\Program Files\\Example App\\example.exe\" \"%1\""

        [Software\\Classes\\.TXT] 1
        "command"="C:\\Program Files\\Example App\\example.exe"

        [Software\\Classes\\Installer\\Products\\0A] 1
        "LastUsedSource"="n;1;C:\\Downloads\\"

        [Software\\Classes\\CLSID] 1

        [Software\\Classes\\CLSID\\{0A}\\InprocServer32] 1
        @="C:\\Program Files\\Example App\\part.dll"

        [Software\\Classes\\Wow6432Node\\CLSID\\{0a}] 1

        [Software\\Classes\\CLSID\\{0B}\\InprocServer32] 1
        @=str(2):"C:\\Windows\\system32\\part of another wine.dll"

        [Software\\Classes\\giffile\\shell\\open\\command] 1
        @="\"C:\\Program Files\\Internet Explorer\\iexplore.exe\" -nohome"

        [Software\\Classes\\.avi] 1
        "Content Type"="video/avi"

        [System\\ControlSet001\\Services\\ExampleUpdater\\Parameters] 1

        [System\\ControlSet001\\Services\\Eventlog] 1

        """#.utf8))
        try Data("WINE REGISTRY Version 2\n\n[Software\\\\Classes\\\\.txt] 1\n\n[System\\\\ControlSet001\\\\Services\\\\Eventlog] 1\n".utf8).write(to: made.template.appendingPathComponent("system.reg"))
        report = try await made.report()
        #expect(report.registrations == [".TXT", "CLSID\\{0A}", "Example.File"] && report.services == ["ExampleUpdater"])
        #expect(report.settings == [.windowsVersion("win7"), .sync("esync"), .avx, .metalHUD, .metalTrace, .rayTracing, .dxvk])
        #expect(report.components.map(\.name) == ["vcrun2019", "corefonts", "d3dcompiler_47", "dotnet48", "win10"])
        #expect(report.components.filter { !$0.isCovered }.map(\.name) == ["d3dcompiler_47", "win10"])
        #expect(report.retina && report.registryKeys == 1 && report.unmovedValues == 1)
    }

    @Test func stopsWhenItIsCancelled() async throws {
        let made = try Typical()
        defer { made.remove() }
        try made.fill()
        let task = Task { try await made.report() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

extension PrefixSurvey {
    /// The files of a prefix that are not in exactly one of the lists, or in one folder of them.
    func misplaced(in prefix: URL) throws -> [String] {
        let places = Set(items.map(\.path) + left.map(\.path) + links.map(\.path))
        let walker = try #require(FileManager.default.enumerator(atPath: prefix.appendingPathComponent("drive_c").path))
        var misplaced: [String] = []
        for case let path as String in walker where walker.fileAttributes?[.type] as? FileAttributeType != .typeDirectory {
            var folder = "drive_c/" + path, count = 0
            while !folder.isEmpty {
                if places.contains(folder) { count += 1 }
                folder = (folder as NSString).deletingLastPathComponent
            }
            if count != 1, !path.hasSuffix(".DS_Store") { misplaced.append(path) }
        }
        return misplaced
    }
}
