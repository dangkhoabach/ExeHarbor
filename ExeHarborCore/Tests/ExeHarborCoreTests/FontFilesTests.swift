import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct FontFilesTests {
    @Test func theEnginesDialogFontGoesInTheFontsFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ff-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let engine = EngineLayout(root: root.appendingPathComponent("engine"))
        let prefix = root.appendingPathComponent("prefix")
        let shipped = engine.root.appendingPathComponent("share/wine/fonts")
        try fm.createDirectory(at: shipped, withIntermediateDirectories: true)
        try Data("regular".utf8).write(to: shipped.appendingPathComponent("tahoma.ttf"))
        try Data("bold".utf8).write(to: shipped.appendingPathComponent("tahomabd.ttf"))
        try Data("symbols".utf8).write(to: shipped.appendingPathComponent("marlett.ttf"))
        let fonts = FontFiles.folder(in: prefix)
        try fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        try Data("own".utf8).write(to: fonts.appendingPathComponent("tahomabd.ttf"))
        #expect(!FontFiles.isFilled(in: prefix))
        #expect(EnvironmentStore.missingBaseline(in: prefix).contains(.fontFiles))

        try FontFiles.fill(prefix, engine: engine)

        func text(_ file: String) -> String? { (try? Data(contentsOf: fonts.appendingPathComponent(file))).map { String(decoding: $0, as: UTF8.self) } }
        #expect(FontFiles.isFilled(in: prefix))
        #expect(!EnvironmentStore.missingBaseline(in: prefix).contains(.fontFiles))
        #expect(text("tahoma.ttf") == "regular")
        #expect(text("tahomabd.ttf") == "own")          // never replaced
        #expect(text("marlett.ttf") == nil)
        try FontFiles.fill(prefix, engine: engine)       // a second time is harmless
    }

    @Test func anEngineWithoutTheFontLeavesTheFolderEmpty() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ff-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix")
        try FontFiles.fill(prefix, engine: EngineLayout(root: root.appendingPathComponent("engine")))
        #expect(!FontFiles.isFilled(in: prefix))
    }
}
