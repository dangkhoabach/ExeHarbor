import Foundation

/// Puts a font where Windows has its font files.
///
/// Wine draws with the fonts of its own folder and leaves `C:\windows\Fonts`
/// empty. A program that reads font files itself finds none there and draws
/// every letter as a box: GTK programs such as GIMP, which list that folder
/// through fontconfig. Tahoma, the engine's font for dialogs and menus, gets
/// an APFS clone there, regular and bold, so it costs no space. Wine still
/// loads a single copy of it.
public enum FontFiles {
    static let names = ["tahoma.ttf", "tahomabd.ttf"]

    static func folder(in prefix: URL) -> URL {
        prefix.appendingPathComponent("drive_c/windows/Fonts")
    }

    public static func isFilled(in prefix: URL) -> Bool {
        names.allSatisfy { FileManager.default.fileExists(atPath: folder(in: prefix).appendingPathComponent($0).path) }
    }

    public static func fill(_ prefix: URL, engine: EngineLayout) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder(in: prefix), withIntermediateDirectories: true)
        for name in names {
            let source = engine.root.appendingPathComponent("share/wine/fonts/\(name)")
            let target = folder(in: prefix).appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path) else { continue }
            try EnvironmentStore.clone(source, to: target)
        }
    }
}
