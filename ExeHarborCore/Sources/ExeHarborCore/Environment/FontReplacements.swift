import Foundation

/// Mac fonts in place of the Windows ones Chinese, Japanese and Korean text is
/// drawn with.
///
/// Wine falls back from Tahoma, the font of dialogs and menus, to MS UI Gothic,
/// SimSun, Gulim and PMingLiU for the characters it lacks. A Mac has none of
/// them, so such text comes out as boxes (the language list of Steam's
/// installer, "＋ ▼ ✕" in Notepad++'s menu bar). Each name is replaced with a
/// font every Mac has. Gulim gets Arial Unicode MS rather than a Korean font:
/// it is last in Tahoma's fallbacks, so it also catches the symbols the others
/// lack (✕), and it has Hangul.
public enum FontReplacements {
    static let marker = ".exeharbor-fontreplacements"

    static let replacements: KeyValuePairs<String, String> = [
        "MS UI Gothic": "Hiragino Sans", "MS Gothic": "Hiragino Sans", "MS PGothic": "Hiragino Sans",
        "Meiryo": "Hiragino Sans", "Meiryo UI": "Hiragino Sans", "Yu Gothic": "Hiragino Sans", "Yu Gothic UI": "Hiragino Sans",
        "SimSun": "Heiti SC", "NSimSun": "Heiti SC", "SimHei": "Heiti SC",
        "Microsoft YaHei": "Heiti SC", "Microsoft YaHei UI": "Heiti SC",
        "PMingLiU": "Heiti TC", "MingLiU": "Heiti TC", "Microsoft JhengHei": "Heiti TC", "Microsoft JhengHei UI": "Heiti TC",
        "Gulim": "Arial Unicode MS", "GulimChe": "Arial Unicode MS", "Dotum": "Arial Unicode MS", "Batang": "Arial Unicode MS",
        "Malgun Gothic": "Apple SD Gothic Neo",
    ]

    public static func isApplied(in prefix: URL) -> Bool {
        FileManager.default.fileExists(atPath: prefix.appendingPathComponent(marker).path)
    }

    public static func apply(to prefix: URL, engine: EngineLayout) async throws {
        guard !isApplied(in: prefix) else { return }
        try await EnvironmentStore.importRegistry(registry, into: prefix, engine: engine)
        FileManager.default.createFile(atPath: prefix.appendingPathComponent(marker).path, contents: nil)
    }

    static var registry: String {
        (["Windows Registry Editor Version 5.00", "", "[HKEY_CURRENT_USER\\Software\\Wine\\Fonts\\Replacements]"]
            + replacements.map { "\"\($0.key)\"=\"\($0.value)\"" } + [""]).joined(separator: "\n")
    }
}
