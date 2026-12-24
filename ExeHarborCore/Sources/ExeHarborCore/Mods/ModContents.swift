import Foundation

/// What a mod is, told from its files, and where they go in the game.
public struct ModContents: Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable {
        /// A DLL under the name of one of Windows', which the game loads and which loads other mods.
        case loader(String)
        /// Files such a loader loads, with its name.
        case addOn(String)
        /// Files the game reads by itself.
        case files
    }

    /// Why it is not taken.
    public enum Unsupported: Error, Equatable {
        /// An installer with choices (FOMOD).
        case installerScript
        /// Bethesda's plug-ins, whose order is a setting of its own.
        case plugInOrder
        /// The game has to be started with this program instead.
        case ownLauncher(String)
        /// In place of the part of the engine that draws.
        case graphics(String)
        /// Made for 32-bit games and this is a 64-bit one, or the other way round.
        case architecture(String, is64Bit: Bool)
    }

    public var kind: Kind
    /// The folder in the mod whose contents go into the game.
    public var source: String
    /// The folder in the game they go to; nil when the user has to say.
    public var target: String?
    /// Relative to `source`.
    public var files: [String]

    static let loaderNames: Set<String> = [
        "version", "winmm", "winhttp", "dinput8", "dinput", "dwmapi", "dsound", "wininet", "xinput1_1", "xinput1_2", "xinput1_3", "xinput1_4",
        "xinput9_1_0", "msacm32", "msvfw32", "userenv", "winspool", "iphlpapi", "dbghelp", "wtsapi32", "powrprof", "urlmon", "hid", "wsock32"]
    static let graphicsNames: Set<String> = ["d3d8", "d3d9", "d3d10", "d3d10_1", "d3d10core", "d3d11", "d3d12", "dxgi", "ddraw", "opengl32"]

    /// Reads the mod unpacked at `folder`.
    /// - Parameter loaders: the loaders the game's other mods bring, by name.
    public static func read(_ folder: URL, for game: GameFolder, loaders: Set<String> = []) throws -> ModContents {
        let paths = files(in: folder)
        func name(_ path: String) -> String { path.split(separator: "/").last.map { $0.lowercased() } ?? "" }
        func depth(_ path: String) -> Int { path.split(separator: "/").count }
        func ends(_ path: String, _ suffixes: String...) -> Bool { suffixes.contains(where: path.lowercased().hasSuffix) }
        /// The shallowest first.
        func with(_ matches: (String) -> Bool) -> [String] { paths.filter(matches).sorted { (depth($0), $0) < (depth($1), $1) } }
        func pe(_ path: String) -> PEFile? { try? PEFile(url: folder.appendingPathComponent(path)) }
        func folders(named wanted: String) -> [String] {
            Set(paths.compactMap { path -> String? in
                let parts = path.split(separator: "/").map(String.init)
                return parts.dropLast().firstIndex { $0.lowercased() == wanted }.map { parts[...$0].joined(separator: "/") }
            }).sorted { (depth($0), $0) < (depth($1), $1) }
        }

        if paths.contains(where: { $0.lowercased().hasSuffix("fomod/moduleconfig.xml") }) { throw Unsupported.installerScript }
        if !with({ ends($0, ".esp", ".esm", ".esl") }).isEmpty { throw Unsupported.plugInOrder }
        if let launcher = with({ ends($0, "_loader.exe", "modengine2_launcher.exe", "me3.exe") }).first { throw Unsupported.ownLauncher(launcher.split(separator: "/").last.map(String.init) ?? launcher) }

        func contents(_ kind: Kind, _ source: String, _ target: String?) -> ModContents {
            let prefix = source.isEmpty ? "" : source + "/"
            let files = paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.filter { !isNote($0) }
            return ModContents(kind: kind, source: source, target: target, files: files)
        }
        /// `source` goes to the program's folder; the mod may hold the way there too, which shows where its root is.
        func beside(_ kind: Kind, _ source: String) -> ModContents {
            let way = game.programPath
            if !way.isEmpty, source.lowercased() == way.lowercased() || source.lowercased().hasSuffix("/" + way.lowercased()) {
                return contents(kind, String(source.dropLast(way.count)).trimmingCharacters(in: ["/"]), "")
            }
            return contents(kind, source, way)
        }
        func matching(_ native: [String]) throws -> [String] {
            let fitting = native.filter { pe($0)?.is64Bit == game.is64Bit }
            if fitting.isEmpty, let first = native.first { throw Unsupported.architecture(name(first), is64Bit: !game.is64Bit) }
            return fitting
        }

        // A DLL below a loader's own folders is one of its parts.
        let libraries = with { path in ends(path, ".dll") && !["bepinex", "melonloader", "mods", "plugins"].contains { path.lowercased().split(separator: "/").dropLast().map(String.init).contains($0) } }
        func stem(_ path: String) -> String { String(name(path).dropLast(4)) }
        if let wrapper = libraries.first(where: { graphicsNames.contains(stem($0)) }) { throw Unsupported.graphics(name(wrapper)) }
        let proxies = libraries.filter { loaderNames.contains(stem($0)) && pe($0).map { !$0.isDotNet } == true }
        if let loader = try matching(proxies).first {
            let lower = paths.map { "/" + $0.lowercased() }
            let known = [("/bepinex/core/", "BepInEx"), ("/melonloader/", "MelonLoader"), ("/ue4ss.dll", "UE4SS"), ("/reframework/", "REFramework"),
                         ("/scripthookv.dll", "Script Hook V")].first { mark in lower.contains { $0.contains(mark.0) } }?.1
            let product = (pe(loader)?.versionStrings["ProductName"] ?? "").replacingOccurrences(of: "-", with: " ")
            return beside(.loader(known ?? (product.contains("ASI Loader") ? "ASI loader" : name(loader))), GameFolder.parent(loader))
        }
        let scripts = with { ends($0, ".asi") }
        if let script = try matching(scripts).first {
            let own = GameFolder.parent(script)
            return beside(.addOn("ASI loader"), ["scripts", "plugins"].contains(name(own)) ? GameFolder.parent(own) : own)
        }
        if let own = folders(named: "bepinex").first { return beside(.addOn("BepInEx"), GameFolder.parent(own)) }

        // The folder whose contents bear the names of the game's own.
        let candidates = Set(paths.flatMap { path in
            let parts = path.split(separator: "/").dropLast()
            return (0...min(parts.count, 4)).map { parts.prefix($0).joined(separator: "/") }
        }).sorted { (depth($0), $0) < (depth($1), $1) }
        for source in candidates {
            let prefix = source.isEmpty ? "" : source + "/"
            let children = Set(paths.filter { $0.hasPrefix(prefix) }.compactMap { $0.dropFirst(prefix.count).split(separator: "/").first }.map { SaveFiles.key(String($0)) })
                .filter { !isNote($0) }
            for target in Set(["", game.programPath]).sorted() where !children.isDisjoint(with: game.names(in: target).map(SaveFiles.key)) {
                return contents(.files, source, target)
            }
        }
        if let library = with({ ends($0, ".dll") }).first(where: { pe($0)?.isDotNet == true }) {
            for (loader, target) in [("BepInEx", "BepInEx/plugins"), ("MelonLoader", "Mods")]
            where loaders.contains(loader) || game.contains(GameFolder.join(game.programPath, loader)) {
                return contents(.addOn(loader), GameFolder.parent(library), GameFolder.join(game.programPath, target))
            }
        }
        if let pack = with({ ends($0, ".pak") }).first, let packs = unrealPacks(of: game) {
            return contents(.files, GameFolder.parent(pack), packs + "/~mods")
        }
        // The user says where to; one folder around everything is only the archive's.
        var source = ""
        while case let tops = Set(paths.filter { $0.hasPrefix(source) }.map { $0.dropFirst(source.count).split(separator: "/", maxSplits: 1).map(String.init) }),
              tops.count == 1 || Set(tops.map(\.[0])).count == 1, let only = tops.first, only.count == 2 {
            source += only[0] + "/"
        }
        return contents(.files, String(source.dropLast(source.isEmpty ? 0 : 1)), nil)
    }

    /// Whether the loader an add-on needs is in the game's folder already, not only among its mods.
    public static func hasLoader(_ name: String, in game: GameFolder) -> Bool {
        switch name {
        case "BepInEx", "MelonLoader": game.contains(GameFolder.join(game.programPath, name))
        default: game.names(in: game.programPath).contains { $0.lowercased().hasSuffix(".dll") && loaderNames.contains(String($0.lowercased().dropLast(4))) }
        }
    }

    private static func unrealPacks(of game: GameFolder) -> String? {
        ([""] + game.names(in: "")).map { GameFolder.join($0, "Content/Paks") }.first(where: game.contains)
    }

    static func files(in folder: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var files: [String] = []
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let parts = url.pathComponents.suffix(walker.level)
            if parts.first == "__MACOSX" || [".ds_store", "thumbs.db", "desktop.ini"].contains(url.lastPathComponent.lowercased()) { continue }
            files.append(parts.joined(separator: "/"))
        }
        return files.sorted()
    }

    /// What is for the reader, at the top of an archive.
    private static func isNote(_ path: String) -> Bool {
        let path = path.lowercased()
        return !path.contains("/") && (["readme", "read me", "license", "licence", "changelog", "credits"].contains(where: path.hasPrefix) || path.hasSuffix(".url"))
    }
}
