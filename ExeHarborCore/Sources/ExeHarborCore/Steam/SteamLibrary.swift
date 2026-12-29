import Foundation

/// The games a Steam client in an environment has installed, as its own files
/// list them: `steamapps/libraryfolders.vdf` names every library folder, and
/// each `steamapps/appmanifest_<appid>.acf` in one of them is one app, with
/// its name, its folder under `steamapps/common` and its state.
public enum SteamLibrary {
    public struct Game: Sendable, Equatable {
        public var appID: Int
        public var name: String
        /// `steamapps/common/<installdir>`.
        public var folder: URL
    }

    /// What opens Steam's own window, also when it runs without one.
    public static let windowAddress = "steam://open/main"
    /// What Steam opens to start a game, also when it already runs.
    public static func runAddress(_ appID: Int) -> String { "steam://rungameid/\(appID)" }

    /// The installed games of the Steam client whose `steam.exe` is `steam`, in
    /// every library folder it has, each once.
    public static func games(steam: URL, prefix: URL) -> [Game] {
        var games: [Game] = []
        for library in libraryFolders(steam: steam, prefix: prefix) {
            let apps = library.appendingPathComponent("steamapps")
            let names = (try? FileManager.default.contentsOfDirectory(atPath: apps.path)) ?? []
            for name in names.sorted() where name.hasPrefix("appmanifest_") && name.hasSuffix(".acf") {
                guard let text = try? String(contentsOf: apps.appendingPathComponent(name), encoding: .utf8),
                      let state = parse(text)["appstate"] as? [String: Any],
                      let appID = (state["appid"] as? String).flatMap(Int.init), appID > 0,
                      let title = state["name"] as? String, !title.isEmpty,
                      let folderName = state["installdir"] as? String, !folderName.isEmpty,
                      // Bit 4 is "fully installed"; it stays set while an update runs.
                      let flags = (state["stateflags"] as? String).flatMap(Int.init), flags & 4 != 0,
                      !games.contains(where: { $0.appID == appID }) else { continue }
                let folder = apps.appendingPathComponent("common").appendingPathComponent(folderName, isDirectory: true)
                guard FileManager.default.fileExists(atPath: folder.path) else { continue }
                games.append(Game(appID: appID, name: title, folder: folder))
            }
        }
        return games
    }

    /// The app ids that have a manifest in a library folder, installed or not. Steam deletes an
    /// app's manifest when it uninstalls it, and rewrites it at other times (an update, the time
    /// last played), so a manifest read in the middle of a write is no uninstall.
    public static func appIDsWithManifest(steam: URL, prefix: URL) -> Set<Int> {
        var ids = Set<Int>()
        for library in libraryFolders(steam: steam, prefix: prefix) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent("steamapps").path)) ?? []
            for name in names where name.hasPrefix("appmanifest_") && name.hasSuffix(".acf") {
                if let id = Int(name.dropFirst("appmanifest_".count).dropLast(".acf".count)) { ids.insert(id) }
            }
        }
        return ids
    }

    /// Steam's own folder, then the others `libraryfolders.vdf` names, by their Mac paths.
    public static func libraryFolders(steam: URL, prefix: URL) -> [URL] {
        let own = steam.deletingLastPathComponent()
        var folders = [own]
        let file = own.appendingPathComponent("steamapps/libraryfolders.vdf")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let entries = parse(text)["libraryfolders"] as? [String: Any] else { return folders }
        for key in entries.keys.sorted() {
            // `"1" { "path" "D:\\Games" … }`, or `"1" "D:\\Games"` in files of older clients.
            let entry = entries[key]
            guard let path = (entry as? [String: Any])?["path"] as? String ?? entry as? String,
                  let folder = Mach9Adapter.macPath(path, prefix: prefix),
                  !folders.contains(where: { $0.standardizedFileURL.path.lowercased() == folder.standardizedFileURL.path.lowercased() })
            else { continue }
            folders.append(folder)
        }
        return folders
    }

    /// The game folder (`…/steamapps/common/<installdir>`) a file is in, or nil.
    public static func gameFolder(of file: URL) -> URL? {
        let parts = file.standardizedFileURL.pathComponents
        guard let index = parts.indices.dropLast(2).last(where: {
            parts[$0].lowercased() == "steamapps" && parts[$0 + 1].lowercased() == "common"
        }) else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...(index + 2)])), isDirectory: true)
    }

    /// The program the game most likely runs as, for its icon and name in the
    /// library: its largest `.exe`, down to Unreal's `<Game>/Binaries/Win64`,
    /// leaving out what installs or reports something (redistributables,
    /// anti-cheat services, crash handlers, uninstallers). Nil for an app that
    /// has none, such as Steam's own redistributables.
    public static func mainExecutable(in folder: URL) -> URL? {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var best: (url: URL, size: Int)?
        for case let url as URL in walker {
            let name = url.lastPathComponent.lowercased()
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if walker.level >= 4 || skippedFolders.contains(name) { walker.skipDescendants() }
                continue
            }
            guard name.hasSuffix(".exe"), !skippedNames.contains(where: name.contains), let size = values?.fileSize,
                  size > best?.size ?? 0 else { continue }
            best = (url, size)
        }
        return best?.url
    }

    /// The same out of a list of the `.exe` files in the folder, by their path in it.
    static func mainExecutable(among files: [(path: String, bytes: Int)]) -> String? {
        files.filter { file in
            let parts = file.path.lowercased().split(separator: "/").map(String.init)
            return parts.count <= 4 && file.bytes > 0 && !parts.contains { $0.hasPrefix(".") } && skippedFolders.isDisjoint(with: parts.dropLast())
                && !skippedNames.contains(where: parts[parts.count - 1].contains)
        }.max { $0.bytes < $1.bytes }?.path
    }

    private static let skippedFolders: Set<String> = ["_commonredist", "commonredist", "redist", "redistributable", "redistributables",
                                                      "directx", "vcredist", "dotnet", "battleye", "easyanticheat", "installer", "installers",
                                                      "prerequisites", "prereqs", "support"]
    private static let skippedNames = ["unins", "crash", "setup", "redist", "dxsetup", "beservice", "easyanticheat", "cleanup", "report"]

    // MARK: - KeyValues text

    /// Valve's KeyValues text (`.vdf`, `.acf`): quoted keys, each with a quoted
    /// value or a `{ … }` block. Keys are lowercased, as Steam writes some in
    /// either case; values are kept as they are.
    static func parse(_ text: String) -> [String: Any] {
        var tokens = tokenize(text)[...]
        return block(&tokens)
    }

    private enum Token: Equatable {
        case text(String), open, close
    }

    private static func block(_ tokens: inout ArraySlice<Token>) -> [String: Any] {
        var result: [String: Any] = [:]
        while let token = tokens.popFirst() {
            guard case .text(let key) = token else { return result }
            switch tokens.popFirst() {
            case .text(let value)?: result[key.lowercased()] = value
            case .open?: result[key.lowercased()] = block(&tokens)
            default: return result
            }
        }
        return result
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "{" { tokens.append(.open); index = text.index(after: index); continue }
            if character == "}" { tokens.append(.close); index = text.index(after: index); continue }
            if character.isWhitespace { index = text.index(after: index); continue }
            if text[index...].hasPrefix("//") {
                index = text[index...].firstIndex(of: "\n") ?? text.endIndex
                continue
            }
            var value = ""
            if character == "\"" {
                index = text.index(after: index)
                while index < text.endIndex, text[index] != "\"" {
                    if text[index] == "\\", text.index(after: index) < text.endIndex {
                        index = text.index(after: index)
                        switch text[index] {
                        case "n": value.append("\n")
                        case "t": value.append("\t")
                        default: value.append(text[index])
                        }
                    } else {
                        value.append(text[index])
                    }
                    index = text.index(after: index)
                }
                if index < text.endIndex { index = text.index(after: index) }
            } else {
                while index < text.endIndex, !text[index].isWhitespace, !"{}\"".contains(text[index]) {
                    value.append(text[index])
                    index = text.index(after: index)
                }
            }
            tokens.append(.text(value))
        }
        return tokens
    }
}

extension ProgramRecord {
    /// Valve's Steam client, which starts the games of its library.
    public var isSteamClient: Bool {
        executable.lastPathComponent.lowercased() == "steam.exe" && company?.hasPrefix("Valve") == true
    }
}
