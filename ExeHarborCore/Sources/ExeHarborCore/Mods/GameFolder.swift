import Foundation

/// The folder of a game, where mods put their files. Paths in it are relative with `/`, and found
/// without regard to upper and lower case, as Windows does.
public struct GameFolder: Sendable, Equatable {
    public let root: URL
    /// The program that loads what is beside it: an Unreal game's own, not the small one at the
    /// top of its folder that only starts it.
    public let program: URL
    /// The folder of the program within it, "" when it is the root.
    public let programPath: String
    public let is64Bit: Bool

    public init(executable: URL) {
        root = Self.root(of: executable)
        program = Self.unrealProgram(in: root, startedBy: executable) ?? executable
        let own = program.deletingLastPathComponent().standardizedFileURL.pathComponents
        programPath = own.dropFirst(root.standardizedFileURL.pathComponents.count).joined(separator: "/")
        is64Bit = (try? PEFile(url: program))?.is64Bit ?? true
    }

    /// Steam's folder for it, the folder with Unreal's `Engine` or `<Game>/Binaries/Win64`, or the program's own.
    public static func root(of executable: URL) -> URL {
        if let folder = SteamLibrary.gameFolder(of: executable) { return folder }
        let own = executable.deletingLastPathComponent(), parts = own.pathComponents.suffix(2).map { $0.lowercased() }
        guard parts.count == 2, parts[0] == "binaries", parts[1].hasPrefix("win") else { return own }
        let project = own.deletingLastPathComponent().deletingLastPathComponent(), above = project.deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: above.appendingPathComponent("Engine").path) ? above : project
    }

    private static func unrealProgram(in root: URL, startedBy executable: URL) -> URL? {
        let fm = FileManager.default
        guard executable.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
              fm.fileExists(atPath: root.appendingPathComponent("Engine").path) else { return nil }
        let programs = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0 != "Engine" }.flatMap { project in
            ["Win64", "WinGDK", "Win32"].flatMap { platform in
                let folder = root.appendingPathComponent("\(project)/Binaries/\(platform)")
                return ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.lowercased().hasSuffix(".exe") }.map { folder.appendingPathComponent($0) }
            }
        }
        // The game itself is by far the largest there.
        return programs.max { size(of: $0) < size(of: $1) }
    }

    public func url(_ path: String) -> URL { path.isEmpty ? root : root.appendingPathComponent(path) }

    func names(in path: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: url(path).path)) ?? [] }

    public func contains(_ path: String) -> Bool {
        var resolver = Resolver(self)
        return FileManager.default.fileExists(atPath: url(resolver.actual(path)).path)
    }

    private static func size(of url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    static func join(_ folder: String, _ path: String) -> String { folder.isEmpty ? path : path.isEmpty ? folder : "\(folder)/\(path)" }
    static func parent(_ path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }

    /// Gives paths the case they have on disk, or had when first asked for; reads each folder once.
    struct Resolver {
        private let game: GameFolder
        private var listed: [String: [String: String]] = [:]

        init(_ game: GameFolder) { self.game = game }

        mutating func actual(_ path: String) -> String {
            path.split(separator: "/").reduce("") { folder, part in
                var names = listed[folder] ?? Dictionary(game.names(in: folder).map { (SaveFiles.key($0), $0) }) { a, _ in a }
                let name = names[SaveFiles.key(String(part))] ?? String(part)
                names[SaveFiles.key(name)] = name
                listed[folder] = names
                return GameFolder.join(folder, name)
            }
        }
    }
}
