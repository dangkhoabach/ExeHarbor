import Foundation

/// Where Windows games keep their saves.
public enum SaveRoot: String, Codable, Sendable, CaseIterable {
    case savedGames, local, localLow, roaming
    /// `userdata/<account>/<app id>` of the Steam client, which Steam Cloud syncs.
    case steam
    /// The game's own folder: caches and updates change it too.
    case game
    /// The Mac's own Documents, outside the environment.
    case documents
    /// Chosen by the user.
    case other
}

/// A folder of saves of one game.
public struct SaveFolder: Sendable, Equatable {
    public var root: SaveRoot
    public var url: URL

    public init(root: SaveRoot, url: URL) {
        self.root = root
        self.url = url
    }

    /// What a backup of a folder would hold, or nil when it cannot be read.
    public static func bytes(in folder: URL) -> Int? { try? SaveFiles(in: folder).bytes }
}

public enum SaveRoots {
    /// The folders of the Windows profiles that belong to programs and stay in the environment.
    static func folders(in prefix: URL) -> [SaveFolder] {
        profiles(in: prefix).flatMap { user in
            [(SaveRoot.savedGames, "Saved Games"), (.local, "AppData/Local"), (.localLow, "AppData/LocalLow"), (.roaming, "AppData/Roaming")]
                .map { SaveFolder(root: $0, url: user.appendingPathComponent($1, isDirectory: true)) }
        }
    }

    /// Without links: one is a second name of another profile, as in an environment from Whisky.
    static func profiles(in prefix: URL) -> [URL] {
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? []).sorted()
            .filter { $0 != "Public" && $0 != "Default" && !$0.hasPrefix(".") }.map { users.appendingPathComponent($0, isDirectory: true) }
            .filter { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) == nil }
    }

    /// The folder of a Steam game in each account that has used this Steam.
    public static func steamFolders(appID: Int, steam: URL) -> [SaveFolder] {
        let userdata = steam.deletingLastPathComponent().appendingPathComponent("userdata", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: userdata.path)) ?? []).sorted()
            .map { userdata.appendingPathComponent("\($0)/\(appID)", isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { SaveFolder(root: .steam, url: $0) }
    }

    /// Folders in Documents that go by the game's names. Only asked whether they exist, which macOS
    /// lets any app do; reading one is for after the user chose it.
    public static func documentsFolders(names: [String], company: String?, in prefix: URL,
                                        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [SaveFolder] {
        var found: [SaveFolder] = []
        let names = names.reduce(into: [String]()) { names, name in
            if !name.isEmpty, !name.contains("/"), !names.contains(name) { names.append(name) }
        }
        for user in profiles(in: prefix) {
            let documents = user.appendingPathComponent("Documents", isDirectory: true)
            for name in names {
                let places = ["My Games/\(name)", name] + (company.map { ["\($0)/\(name)"] } ?? [])
                for place in places where !place.hasPrefix("/") {
                    let url = documents.appendingPathComponent(place, isDirectory: true)
                    if exists(url) { found.append(SaveFolder(root: .documents, url: url)) }
                }
            }
        }
        return found
    }
}
