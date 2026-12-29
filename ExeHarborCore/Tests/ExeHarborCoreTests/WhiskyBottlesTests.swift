import Foundation
import Testing
@testable import ExeHarborCore

@Suite("Whisky bottles")
struct WhiskyBottlesTests {
    private func bottles(_ entries: [WhiskyBottles.Entry]) -> [WhiskyBottle] {
        entries.compactMap { if case .bottle(let bottle) = $0 { bottle } else { nil } }
    }

    @Test func nothingWithoutWhisky() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        #expect(try WhiskyBottles.list(in: whisky.home.appendingPathComponent("none")).isEmpty)
        // Its folder is there, but it was never used.
        #expect(try WhiskyBottles.list(in: whisky.folder).isEmpty)
        // The list is there from its first start, before the first bottle.
        try whisky.writeList([])
        #expect(try WhiskyBottles.list(in: whisky.folder).isEmpty)
    }

    @Test func listsBottlesAnywhere() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        let games = try whisky.bottle(metadata: ["info": ["name": "Games"]])
        let office = try whisky.bottle(in: whisky.home.appendingPathComponent("Ổ đĩa của tôi/Bottles"), metadata: ["info": ["name": "Office"]])
        let gone = whisky.home.appendingPathComponent("Unplugged/\(UUID().uuidString)")
        let noMetadata = try whisky.bottle(metadata: nil)
        let newer = try whisky.bottle(metadata: ["fileVersion": WhiskyFixture.version(2)])
        let broken = try whisky.bottle(metadata: nil)
        try Data("<plist><dict><key>info".utf8).write(to: broken.appendingPathComponent("Metadata.plist"))
        try whisky.writeList([games, office, gone, noMetadata, newer, broken])

        let before = try whisky.signature()
        let entries = try WhiskyBottles.list(in: whisky.folder)
        #expect(try whisky.signature() == before)

        #expect(entries.count == 6)
        #expect(bottles(entries).map(\.name) == ["Games", "Office"])
        #expect(bottles(entries).map(\.folder.path) == [games.path, office.path])
        let missing = entries.compactMap { if case .missing(let folder) = $0 { folder.path } else { nil } }
        #expect(missing == [gone.path, noMetadata.path])
        let failures = entries.compactMap { if case .unreadable(let folder, let error) = $0 { (folder.path, error as? WhiskyBottle.Failure) } else { nil } }
        #expect(failures.map(\.0) == [newer.path, broken.path])
        #expect(failures.map(\.1) == [.unknownVersion("2.0.0"), .unreadable("Metadata.plist")])
    }

    @Test func reportsAListItCannotRead() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        let list = whisky.folder.appendingPathComponent("BottleVM.plist")
        try whisky.writeList([], version: WhiskyFixture.version(1, 1))
        #expect(throws: WhiskyBottle.Failure.unknownVersion("1.1.0")) { try WhiskyBottles.list(in: whisky.folder) }
        try Data("not a property list {".utf8).write(to: list)
        #expect(throws: WhiskyBottle.Failure.unreadable("BottleVM.plist")) { try WhiskyBottles.list(in: whisky.folder) }
        // As when the user does not let the app read the folder: no empty list, which would say there is no Whisky.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: list.path)
        #expect { try WhiskyBottles.list(in: whisky.folder) } throws: { ($0 as? CocoaError)?.code == .fileReadNoPermission }
    }

    @Test func missingKeysHaveWhiskysValues() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        let bottle = try WhiskyBottle(folder: whisky.bottle(metadata: [:]))
        #expect(bottle.name == "Bottle")
        #expect(bottle.pins.isEmpty && bottle.hidden.isEmpty && bottle.programSettings.isEmpty && bottle.unreadableSettings.isEmpty)
        #expect(bottle.settings == WhiskyBottle.Settings())
        // The same as in a file with every key, as Whisky 2.3.5 writes it for a new bottle.
        let full = try whisky.bottle(metadata: nil)
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>dxvkConfig</key>
            <dict><key>dxvk</key><false/><key>dxvkAsync</key><true/><key>dxvkHud</key><dict><key>off</key><dict/></dict></dict>
            <key>fileVersion</key>
            <dict><key>build</key><string></string><key>major</key><integer>1</integer><key>minor</key><integer>0</integer>
            <key>patch</key><integer>0</integer><key>preRelease</key><string></string></dict>
            <key>info</key>
            <dict><key>blocklist</key><array/><key>name</key><string>Office</string><key>pins</key><array/></dict>
            <key>metalConfig</key>
            <dict><key>dxrEnabled</key><false/><key>metalHud</key><false/><key>metalTrace</key><false/></dict>
            <key>wineConfig</key>
            <dict><key>avxEnabled</key><false/><key>enhancedSync</key><dict><key>msync</key><dict/></dict>
            <key>windowsVersion</key><string>win10</string>
            <key>wineVersion</key><dict><key>build</key><string></string><key>major</key><integer>7</integer>
            <key>minor</key><integer>7</integer><key>patch</key><integer>0</integer><key>preRelease</key><string></string></dict></dict>
        </dict>
        </plist>
        """.utf8).write(to: full.appendingPathComponent("Metadata.plist"))
        let new = try WhiskyBottle(folder: full)
        #expect(new.name == "Office")
        #expect(new.settings == WhiskyBottle.Settings())
    }

    @Test func readsEverySetting() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        let bottle = try WhiskyBottle(folder: whisky.bottle(metadata: [
            "fileVersion": WhiskyFixture.version(1),
            "info": ["name": "Trò chơi", "pins": [Any](), "blocklist": [Any]()],
            "wineConfig": ["wineVersion": WhiskyFixture.version(7, 8, 1), "windowsVersion": "winxp64",
                           "enhancedSync": ["esync": [String: Any]()], "avxEnabled": true],
            "metalConfig": ["metalHud": true, "metalTrace": true, "dxrEnabled": true],
            "dxvkConfig": ["dxvk": true, "dxvkAsync": false, "dxvkHud": ["fps": [String: Any]()]],
        ]))
        #expect(bottle.name == "Trò chơi")
        #expect(bottle.settings == WhiskyBottle.Settings(windowsVersion: "winxp64", wineVersion: "7.8.1", sync: "esync", avx: true, metalHUD: true,
                                                         metalTrace: true, rayTracing: true, dxvk: true, dxvkAsync: false, dxvkHUD: "fps"))
    }

    @Test func pinsThatAreThereAndNotHidden() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        let folder = try whisky.bottle(metadata: nil)
        let inside = try WhiskyFixture.program("drive_c/Program Files/Example App/Ứng dụng 100%.exe", in: folder)
        let hidden = try WhiskyFixture.program("drive_c/Program Files/Example App/uninstall.exe", in: folder)
        let outside = try WhiskyFixture.program("Volume/Northwind Launcher/launcher.exe", in: whisky.home)
        let gone = folder.appendingPathComponent("drive_c/Program Files/Gone/gone.exe")
        func pin(_ name: String, _ file: URL, removable: Bool = false) -> [String: Any] {
            ["name": name, "url": WhiskyFixture.address(file), "removable": removable]
        }
        try WhiskyFixture.write(["info": [
            "pins": [pin("Ví dụ", inside), pin("Uninstall", hidden), pin("Northwind", outside, removable: true), pin("Gone", gone)],
            "blocklist": [WhiskyFixture.address(hidden)],
        ]], to: folder.appendingPathComponent("Metadata.plist"))

        let bottle = try WhiskyBottle(folder: folder)
        #expect(bottle.pins.map(\.name) == ["Ví dụ", "Uninstall", "Northwind", "Gone"])
        #expect(bottle.hidden.map(\.path) == [hidden.path])
        #expect(bottle.programs.map(\.name) == ["Ví dụ", "Northwind"])
        #expect(bottle.programs.map(\.file.path) == [inside.path, outside.path])
    }

    @Test func readsProgramSettings() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        let folder = try whisky.bottle(metadata: [:])
        let settings = folder.appendingPathComponent("Program Settings")
        try WhiskyFixture.write(["arguments": " -windowed  -name  Example ", "environment": ["TOKEN": "secret-value", "LANGUAGE": "vi"], "locale": "ja_JP.UTF-8"],
                                to: settings.appendingPathComponent("Example.exe.plist"))
        try WhiskyFixture.write(["arguments": "", "environment": [String: String](), "locale": ""], to: settings.appendingPathComponent("Plain.exe.plist"))
        try Data("broken".utf8).write(to: settings.appendingPathComponent("Broken.exe.plist"))
        try Data().write(to: settings.appendingPathComponent(".DS_Store"))

        let bottle = try WhiskyBottle(folder: folder)
        #expect(bottle.programSettings == [
            "Example.exe": .init(arguments: ["-windowed", "-name", "Example"], environmentVariables: ["LANGUAGE", "TOKEN"], locale: "ja_JP.UTF-8"),
            "Plain.exe": .init(),
        ])
        #expect(bottle.unreadableSettings == ["Broken.exe.plist"])
        #expect(!"\(bottle)".contains("secret-value"))
    }

    /// The list shows at once: 20 bottles, each with ten pins and the settings of ten programs.
    @Test func readsTwentyBottlesFast() throws {
        let whisky = try WhiskyFixture()
        defer { whisky.remove() }
        let folders = try (1...20).map { number in
            let folder = try whisky.bottle(metadata: nil)
            let programs = try (1...10).map { try WhiskyFixture.program("drive_c/Games/Game \($0)/game\($0).exe", in: folder) }
            try WhiskyFixture.write(["info": ["name": "Bottle \(number)", "pins": programs.map { ["name": "Game", "url": WhiskyFixture.address($0)] }]],
                                    to: folder.appendingPathComponent("Metadata.plist"))
            for program in programs {
                try WhiskyFixture.write(["arguments": "-windowed"], to: folder.appendingPathComponent("Program Settings/\(program.lastPathComponent).plist"))
            }
            return folder
        }
        try whisky.writeList(folders)
        var programs = 0
        let time = try ContinuousClock().measure { programs = try bottles(WhiskyBottles.list(in: whisky.folder)).flatMap(\.programs).count }
        #expect(programs == 200)
        #expect(time < .milliseconds(300))
    }
}
