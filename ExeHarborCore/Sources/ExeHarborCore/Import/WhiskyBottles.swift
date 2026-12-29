import Foundation

/// A bottle of Whisky, a Wine front end for Intel builds of Wine, as its own files describe it. The
/// folder of a bottle is a Wine prefix with `Metadata.plist` and `Program Settings` next to
/// `drive_c`. Only read: nothing here changes a bottle.
public struct WhiskyBottle: Sendable, Equatable {
    /// A program the user pinned, with the name they gave it.
    public struct Pin: Sendable, Equatable {
        public var name: String
        public var file: URL
    }

    /// What is set for the whole bottle. A key that is not in the file has the value Whisky gives it.
    public struct Settings: Sendable, Equatable {
        /// `win10`, `win7`, `winxp64` and so on.
        public var windowsVersion = "win10"
        public var wineVersion = "7.7.0"
        /// `none`, `esync` or `msync`.
        public var sync = "msync"
        public var avx = false
        public var metalHUD = false
        public var metalTrace = false
        public var rayTracing = false
        public var dxvk = false
        public var dxvkAsync = true
        /// `full`, `partial`, `fps` or `off`.
        public var dxvkHUD = "off"
    }

    /// What is set for the programs with one file name. Two programs of the same name share it.
    public struct ProgramSettings: Sendable, Equatable {
        public var arguments: [String] = []
        /// Names only, sorted: a value may be a password or a key.
        public var environmentVariables: [String] = []
        /// Empty when none is set.
        public var locale = ""
    }

    public enum Failure: Error, Equatable {
        /// Written in a format this does not know.
        case unknownVersion(String)
        /// The file is no property list, or not one of Whisky's.
        case unreadable(String)
    }

    public var folder: URL
    public var name: String
    public var pins: [Pin]
    /// Programs the user hid from Whisky's list.
    public var hidden: [URL]
    public var settings: Settings
    /// By file name, as in `Game.exe`.
    public var programSettings: [String: ProgramSettings]
    /// Files in `Program Settings` that could not be read.
    public var unreadableSettings: [String]

    /// The pinned programs that are still there and not hidden. One may be outside the bottle.
    public var programs: [Pin] {
        pins.filter { !hidden.contains($0.file) && FileManager.default.fileExists(atPath: $0.file.path) }
    }

    /// Reads the bottle in a folder. Throws `CocoaError.fileReadNoSuchFile` when there is none.
    public init(folder: URL) throws {
        let metadata = try WhiskyFile.read(Metadata.self, from: folder.appendingPathComponent("Metadata.plist"))
        self.folder = folder
        name = metadata.info?.name ?? "Bottle"
        pins = (metadata.info?.pins ?? []).map { Pin(name: $0.name, file: $0.url) }
        hidden = metadata.info?.blocklist ?? []

        var settings = Settings()
        if let wine = metadata.wineConfig {
            settings.windowsVersion = wine.windowsVersion ?? settings.windowsVersion
            settings.wineVersion = wine.wineVersion?.text ?? settings.wineVersion
            settings.sync = wine.enhancedSync?.keys.first ?? settings.sync
            settings.avx = wine.avxEnabled ?? settings.avx
        }
        if let metal = metadata.metalConfig {
            settings.metalHUD = metal.metalHud ?? settings.metalHUD
            settings.metalTrace = metal.metalTrace ?? settings.metalTrace
            settings.rayTracing = metal.dxrEnabled ?? settings.rayTracing
        }
        if let dxvk = metadata.dxvkConfig {
            settings.dxvk = dxvk.dxvk ?? settings.dxvk
            settings.dxvkAsync = dxvk.dxvkAsync ?? settings.dxvkAsync
            settings.dxvkHUD = dxvk.dxvkHud?.keys.first ?? settings.dxvkHUD
        }
        self.settings = settings

        programSettings = [:]
        unreadableSettings = []
        let settingsFolder = folder.appendingPathComponent("Program Settings")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: settingsFolder.path)) ?? []
        for file in files.sorted() where file.hasSuffix(".plist") {
            guard let program = try? WhiskyFile.decode(Program.self, from: settingsFolder.appendingPathComponent(file)) else {
                unreadableSettings.append(file)
                continue
            }
            programSettings[String(file.dropLast(".plist".count))] = ProgramSettings(
                arguments: (program.arguments ?? "").split(whereSeparator: \.isWhitespace).map(String.init),
                environmentVariables: (program.environment ?? [:]).keys.sorted(),
                locale: program.locale ?? "")
        }
    }

    // MARK: - The files

    /// `Metadata.plist`. Any key may be missing.
    private struct Metadata: Decodable {
        struct Info: Decodable {
            struct Pin: Decodable {
                var name: String
                var url: URL
            }
            var name: String?
            var pins: [Pin]?
            var blocklist: [URL]?
        }
        /// A choice without a value of its own is written as a dictionary with one key, as in `msync: {}`.
        typealias Choice = [String: [String: String]]
        struct Wine: Decodable {
            var wineVersion: WhiskyFile.Version?
            var windowsVersion: String?
            var enhancedSync: Choice?
            var avxEnabled: Bool?
        }
        struct Metal: Decodable {
            var metalHud, metalTrace, dxrEnabled: Bool?
        }
        struct DXVK: Decodable {
            var dxvk, dxvkAsync: Bool?
            var dxvkHud: Choice?
        }
        var info: Info?
        var wineConfig: Wine?
        var metalConfig: Metal?
        var dxvkConfig: DXVK?
    }

    /// `Program Settings/<file name>.plist`.
    private struct Program: Decodable {
        var arguments: String?
        var environment: [String: String]?
        var locale: String?
    }
}

/// The bottles Whisky knows, from its list `BottleVM.plist`: the ones in its own folder and the ones
/// the user keeps elsewhere.
public enum WhiskyBottles {
    /// One line of the list.
    public enum Entry: Sendable {
        case bottle(WhiskyBottle)
        /// Its folder is not there, as on a disk that is not connected.
        case missing(URL)
        case unreadable(URL, any Error)
    }

    public static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Containers/com.isaacmarovitz.Whisky", isDirectory: true)

    /// Empty without Whisky. Throws when its list cannot be read, also when macOS does not allow it.
    public static func list(in folder: URL = folder) throws -> [Entry] {
        let list: List
        do { list = try WhiskyFile.read(List.self, from: folder.appendingPathComponent("BottleVM.plist")) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        return (list.paths ?? []).map { path in
            let bottle = URL(fileURLWithPath: path.path, isDirectory: true)
            do { return .bottle(try WhiskyBottle(folder: bottle)) }
            catch CocoaError.fileReadNoSuchFile { return .missing(bottle) }
            catch { return .unreadable(bottle, error) }
        }
    }

    private struct List: Decodable {
        var paths: [URL]?
    }
}

/// Reads the property lists of Whisky.
private enum WhiskyFile {
    struct Version: Decodable {
        var major, minor, patch: Int
        var text: String { "\(major).\(minor).\(patch)" }
    }

    private struct Versioned: Decodable {
        var fileVersion: Version?
    }

    /// A file with a `fileVersion`. Another version is reported, not guessed at.
    static func read<T: Decodable>(_ type: T.Type, from file: URL) throws -> T {
        if let version = try decode(Versioned.self, from: file).fileVersion?.text, version != "1.0.0" {
            throw WhiskyBottle.Failure.unknownVersion(version)
        }
        return try decode(type, from: file)
    }

    static func decode<T: Decodable>(_ type: T.Type, from file: URL) throws -> T {
        let data = try Data(contentsOf: file)
        do { return try PropertyListDecoder().decode(type, from: data) }
        catch { throw WhiskyBottle.Failure.unreadable(file.lastPathComponent) }
    }
}
