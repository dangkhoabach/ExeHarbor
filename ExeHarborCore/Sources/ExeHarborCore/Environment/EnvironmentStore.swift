import Darwin
import Foundation

/// Where ExeHarbor keeps everything, under `~/Library/Application Support/ExeHarbor`.
public struct StorageLayout: Sendable, Equatable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static var standard: StorageLayout {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return StorageLayout(root: support.appendingPathComponent("ExeHarbor", isDirectory: true))
    }

    public var engines: URL { root.appendingPathComponent("Engines", isDirectory: true) }
    public var templates: URL { root.appendingPathComponent("Templates", isDirectory: true) }
    public var environments: URL { root.appendingPathComponent("Environments", isDirectory: true) }
    public var logs: URL { root.appendingPathComponent("Logs", isDirectory: true) }
    public var downloads: URL { root.appendingPathComponent("Downloads", isDirectory: true) }
    public var frameSessions: URL { root.appendingPathComponent("Sessions", isDirectory: true) }
    public var mods: URL { root.appendingPathComponent("Mods", isDirectory: true) }
    public var database: URL { root.appendingPathComponent("Library.sqlite") }

    public func frameSessions(of program: UUID) -> URL { frameSessions.appendingPathComponent(program.uuidString, isDirectory: true) }
    public func mods(of program: UUID) -> URL { mods.appendingPathComponent(program.uuidString, isDirectory: true) }
    public func environment(_ id: UUID) -> URL { environments.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func template(for engine: EngineDescriptor) -> URL { templates.appendingPathComponent(engine.folderName, isDirectory: true) }

    /// The engines and templates of other builds than `engine`, which nothing uses once it is the one installed.
    public func otherEngines(than engine: EngineDescriptor) -> [URL] {
        [engines, templates].flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { !$0.hasPrefix(".") && $0 != engine.folderName }
                .map { folder.appendingPathComponent($0, isDirectory: true) }
        }
    }
}

/// Settings that live in an environment's registry or folders, so they hold
/// for every program in it. Changed only while nothing in it runs.
public struct EnvironmentOptions: Sendable, Equatable, Codable {
    /// ⌘ acts as Ctrl (⌘C, ⌘V, ⌘S). Wine's default makes ⌘ an Alt key,
    /// which fires a program's own Alt shortcuts (⌘C opens Notepad++'s Alt+C dialog).
    public var commandIsControl = true
    /// Draw at the screen's full resolution, with Windows told the screen is
    /// 192 DPI so programs draw twice as large and keep their size: sharper
    /// text, four times the pixels. Off by default: without the DPI change,
    /// Retina alone halves every window, and programs that ignore DPI still
    /// come out small with it.
    public var retina = false
    /// Documents, Downloads, Music, Pictures and Videos of the Windows profile
    /// are the Mac's own folders (Wine links them, and the Desktop too, by
    /// default). The Desktop always stays inside the environment: installers
    /// drop their shortcuts there, and the Mac's Desktop is a folder macOS asks
    /// permission for.
    public var sharesUserFolders = true
    /// PlayStation controllers reach programs as themselves (raw HID: Steam
    /// Input, games with PlayStation support) instead of as Xbox controllers,
    /// which every XInput game sees (`PlayStationControllers`).
    public var playStationControllersRaw = false

    public init(commandIsControl: Bool = true, retina: Bool = false, sharesUserFolders: Bool = true,
                playStationControllersRaw: Bool = false) {
        self.commandIsControl = commandIsControl
        self.retina = retina
        self.sharesUserFolders = sharesUserFolders
        self.playStationControllersRaw = playStationControllersRaw
    }

    /// Options saved before a setting existed keep the others and take its default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = EnvironmentOptions()
        commandIsControl = try container.decodeIfPresent(Bool.self, forKey: .commandIsControl) ?? defaults.commandIsControl
        retina = try container.decodeIfPresent(Bool.self, forKey: .retina) ?? defaults.retina
        sharesUserFolders = try container.decodeIfPresent(Bool.self, forKey: .sharesUserFolders) ?? defaults.sharesUserFolders
        playStationControllersRaw = try container.decodeIfPresent(Bool.self, forKey: .playStationControllersRaw)
            ?? defaults.playStationControllersRaw
    }
}

/// Makes Windows environments (Wine prefixes): one template per engine,
/// built once with `wineboot`, then every environment an APFS clone of it,
/// which takes a third of a second and almost no disk, where `wineboot` takes 30 s and 765 MB.
public struct EnvironmentStore: Sendable {
    public let storage: StorageLayout
    public let engine: EngineLayout
    public let descriptor: EngineDescriptor

    public init(storage: StorageLayout, engine: EngineLayout, descriptor: EngineDescriptor) {
        self.storage = storage
        self.engine = engine
        self.descriptor = descriptor
    }

    static let readyMarker = ".exeharbor-template-ready"

    public var templateURL: URL { storage.template(for: descriptor) }

    public var isTemplateReady: Bool {
        FileManager.default.fileExists(atPath: templateURL.appendingPathComponent(Self.readyMarker).path)
    }

    /// Builds the template once (about 30 s): `wineboot --init` without
    /// asking to download Mono or Gecko, then kept out of Spotlight.
    public func prepareTemplate() async throws {
        guard !isTemplateReady else { return }
        let fm = FileManager.default
        let building = storage.templates.appendingPathComponent(".building-\(descriptor.folderName)")
        try? fm.removeItem(at: building)
        try fm.createDirectory(at: storage.templates, withIntermediateDirectories: true)
        let env = Self.baseEnvironment(prefix: building, extraOverrides: ["mscoree", "mshtml"])
        let log = storage.logs.appendingPathComponent("template.log")
        let boot = try await ProcessRunner.run(engine.wine, ["wineboot", "--init"], environment: env, log: log)
        _ = try await ProcessRunner.run(engine.wineserver, ["-w"], environment: env)
        guard boot.status == 0, fm.fileExists(atPath: building.appendingPathComponent("system.reg").path) else {
            throw EngineInstaller.Failure.unpack("wineboot failed with status \(boot.status); see \(log.path)")
        }
        fm.createFile(atPath: building.appendingPathComponent(".metadata_never_index").path, contents: nil)
        fm.createFile(atPath: building.appendingPathComponent(Self.readyMarker).path, contents: nil)
        try? fm.removeItem(at: templateURL)
        try fm.moveItem(at: building, to: templateURL)
    }

    /// What Windows has out of the box and the engine does not, which every
    /// environment gets so programs that take it for granted do not stop:
    /// Microsoft's Visual C++ runtime (x64 and x86), .NET Framework (as Wine
    /// Mono, with its assemblies in the runtime directory as on Windows), type
    /// libraries that COM clients such as comtypes can read, Mac fonts for
    /// Chinese, Japanese and Korean text, a font file in the fonts folder, and
    /// PlayStation controllers that XInput games see.
    public enum Baseline: String, CaseIterable, Sendable {
        case visualCpp, dotNetFramework, frameworkDirectory, typeLibraries, asianFonts, fontFiles, playStationControllers

        public var displayName: String {
            switch self {
            case .visualCpp: Component.vcRedist.displayName
            case .dotNetFramework: Component.wineMono.displayName
            case .frameworkDirectory: ".NET Framework assemblies"
            case .typeLibraries: "COM type libraries"
            case .asianFonts: "fonts for Asian languages"
            case .fontFiles: "font files"
            case .playStationControllers: "PlayStation controller support"
            }
        }

        func isPresent(in prefix: URL) -> Bool {
            switch self {
            case .visualCpp: Component.vcRedist.isInstalled(in: prefix)
            case .dotNetFramework: Component.wineMono.isInstalled(in: prefix)
            case .frameworkDirectory: FrameworkDirectory.isFilled(in: prefix)
            case .typeLibraries: TypeLibRepair.isApplied(in: prefix)
            case .asianFonts: FontReplacements.isApplied(in: prefix)
            case .fontFiles: FontFiles.isFilled(in: prefix)
            case .playStationControllers: PlayStationControllers.isApplied(in: prefix)
            }
        }
    }

    /// What an environment still lacks of the baseline, in the order to add it.
    public static func missingBaseline(in prefix: URL) -> [Baseline] {
        Baseline.allCases.filter { !$0.isPresent(in: prefix) }
    }

    /// Adds what is missing; the environment's wineserver must not be running.
    /// `step` names each part before it starts; `progress` is the whole, 0 to 1.
    public func addBaseline(to prefix: URL, step: @escaping @Sendable (Baseline) -> Void,
                            progress: @escaping @Sendable (Double) -> Void) async throws {
        let missing = Self.missingBaseline(in: prefix)
        for (index, part) in missing.enumerated() {
            step(part)
            let scale = { @Sendable (f: Double) in progress((Double(index) + f) / Double(missing.count)) }
            let log = storage.logs.appendingPathComponent("baseline-\(part.rawValue).log")
            switch part {
            case .visualCpp: try await ComponentInstaller.install(.vcRedist, into: prefix, engine: engine, log: log, progress: scale)
            case .dotNetFramework: try await ComponentInstaller.install(.wineMono, into: prefix, engine: engine, log: log, progress: scale)
            case .frameworkDirectory: try FrameworkDirectory.fill(prefix)
            case .typeLibraries: try await TypeLibRepair.apply(to: prefix, engine: engine)
            case .asianFonts: try await FontReplacements.apply(to: prefix, engine: engine)
            case .fontFiles: try FontFiles.fill(prefix, engine: engine)
            case .playStationControllers: try await PlayStationControllers.apply(to: prefix, engine: engine)
            }
            progress(Double(index + 1) / Double(missing.count))
        }
    }

    public var isTemplateUpToDate: Bool { Self.missingBaseline(in: templateURL).isEmpty }

    /// Brings the template up to the baseline once, so every environment made
    /// after it starts with it. Done on a clone that replaces the template only
    /// once it worked; environments already made are their own clones and are
    /// brought up to it before their next run.
    public func upgradeTemplate(step: @escaping @Sendable (Baseline) -> Void,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        guard isTemplateReady, !isTemplateUpToDate else { return }
        let fm = FileManager.default
        let building = storage.templates.appendingPathComponent(".upgrading-\(descriptor.folderName)")
        let old = storage.templates.appendingPathComponent(".old-\(descriptor.folderName)")
        try? fm.removeItem(at: building)
        try? fm.removeItem(at: old)
        try Self.clone(templateURL, to: building)
        do {
            try await addBaseline(to: building, step: step, progress: progress)
        } catch {
            try? fm.removeItem(at: building)
            throw error
        }
        try fm.moveItem(at: templateURL, to: old)
        try fm.moveItem(at: building, to: templateURL)
        try? fm.removeItem(at: old)
    }

    /// Which engine's files an environment holds: Wine writes the time stamp
    /// of the `wine.inf` it set the environment up from into `.update-timestamp`
    /// and brings the environment up to date when its own differs.
    static func engineStamp(of prefix: URL) -> String {
        ((try? String(contentsOf: prefix.appendingPathComponent(".update-timestamp"), encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// False for an environment last used with another engine.
    public func isSetUpByThisEngine(_ prefix: URL) -> Bool {
        let inf = engine.root.appendingPathComponent("share/wine/wine.inf")
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: inf.path))?[.modificationDate] as? Date else { return true }
        return Self.engineStamp(of: prefix) == String(Int(modified.timeIntervalSince1970))
    }

    /// Whether the environment needs the engine update or a part of the
    /// baseline before a program runs in it.
    public func needsPreparing(_ prefix: URL) -> Bool {
        !isSetUpByThisEngine(prefix) || !Self.missingBaseline(in: prefix).isEmpty
    }

    /// Brings an environment made by another engine up to this one, as Wine
    /// does by itself at the next start: here it is done first, so the
    /// baseline is checked against this engine's files before a program runs.
    /// `wineboot --init` is what Wine runs then; `--update` would also start
    /// the programs Windows starts at sign-in (Steam adds itself there), and
    /// the wait for the session's end would not return.
    /// The environment's wineserver must not be running.
    public func updateForEngine(_ prefix: URL) async throws {
        let env = Self.baseEnvironment(prefix: prefix)
        let log = storage.logs.appendingPathComponent("engine-update.log")
        let boot = try await ProcessRunner.run(engine.wine, ["wineboot", "--init"], environment: env, log: log)
        _ = try await ProcessRunner.run(engine.wineserver, ["-w"], environment: env)
        guard boot.status == 0, isSetUpByThisEngine(prefix) else {
            throw EngineInstaller.Failure.unpack("wineboot failed with status \(boot.status); see \(log.path)")
        }
    }

    /// A new environment: an APFS clone of the template, then its options.
    public func create(id: UUID = UUID(), options: EnvironmentOptions) async throws -> URL {
        let destination = storage.environment(id)
        try await create(at: destination, options: options)
        return destination
    }

    func create(at destination: URL, options: EnvironmentOptions) async throws {
        try await prepareTemplate()
        try FileManager.default.createDirectory(at: storage.environments, withIntermediateDirectories: true)
        try Self.clone(templateURL, to: destination)
        try await apply(options, to: destination)
    }

    /// Clones a folder on APFS (copy-on-write); copies it on any other volume.
    public static func clone(_ source: URL, to destination: URL) throws {
        if clonefile(source.path, destination.path, 0) != 0 {
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    /// Writes the options into the environment. Its wineserver must not be
    /// running: the registry is imported through a short Wine session.
    public func apply(_ options: EnvironmentOptions, to prefix: URL) async throws {
        let yesNo = { (on: Bool) in on ? "\"y\"" : "\"n\"" }
        let reg = """
        Windows Registry Editor Version 5.00

        [HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver]
        "LeftCommandIsCtrl"=\(yesNo(options.commandIsControl))
        "RightCommandIsCtrl"=\(yesNo(options.commandIsControl))
        "RetinaMode"=\(yesNo(options.retina))

        [HKEY_CURRENT_USER\\Control Panel\\Desktop]
        "LogPixels"=dword:\(options.retina ? "000000c0" : "00000060")

        [HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Hardware Profiles\\Current\\Software\\Fonts]
        "LogPixels"=dword:\(options.retina ? "000000c0" : "00000060")

        """ + PlayStationControllers.registry(raw: options.playStationControllersRaw)
        try await Self.importRegistry(reg, into: prefix, engine: engine)
        PlayStationControllers.markApplied(in: prefix)
        try UserFolders.set(shared: options.sharesUserFolders, in: prefix)
        try JSONEncoder().encode(options).write(to: prefix.appendingPathComponent(".exeharbor-options.json"))
    }

    /// Imports a .reg text into the environment through a short Wine session;
    /// its wineserver must not be running.
    static func importRegistry(_ reg: String, into prefix: URL, engine: EngineLayout) async throws {
        try await importRegistry(into: prefix, engine: engine) { try reg.write(to: $0, atomically: true, encoding: .utf8) }
    }

    /// - Parameter write: makes the .reg file at the address it is given.
    static func importRegistry(into prefix: URL, engine: EngineLayout, write: (URL) throws -> Void) async throws {
        let file = prefix.appendingPathComponent("drive_c/exeharbor-import.reg")
        try write(file)
        defer { try? FileManager.default.removeItem(at: file) }
        let env = baseEnvironment(prefix: prefix)
        let result = try await ProcessRunner.run(engine.wine, ["regedit", "/S", "C:\\exeharbor-import.reg"], environment: env)
        _ = try await ProcessRunner.run(engine.wineserver, ["-w"], environment: env)
        guard result.status == 0 else { throw EngineInstaller.Failure.unpack("regedit failed: \(result.output.suffix(300))") }
    }

    public static func options(of prefix: URL) -> EnvironmentOptions {
        (try? Data(contentsOf: prefix.appendingPathComponent(".exeharbor-options.json")))
            .flatMap { try? JSONDecoder().decode(EnvironmentOptions.self, from: $0) } ?? EnvironmentOptions()
    }

    /// The variables every Wine process of ExeHarbor gets.
    public static func baseEnvironment(prefix: URL, extraOverrides: [String] = []) -> [String: String] {
        // winemenubuilder off: ExeHarbor makes the Mac shortcuts itself (ShortcutAppBuilder).
        // powershell off: the engine's is a stub that runs nothing and exits with 0, which
        // installers read as an answer (electron-builder's take it as "the app is still running"
        // and give up); without it they take their path for a Windows that has no PowerShell.
        let overrides = (["winemenubuilder.exe", "powershell.exe"] + extraOverrides).map { "\($0)=d" }.joined(separator: ";")
        return ["WINEPREFIX": prefix.path, "WINEDEBUG": "-all", "WINEDLLOVERRIDES": overrides,
                // .NET 5 and later reads text through Windows' NLS instead of ICU: the engine's
                // icu.dll crashes in a 64-bit process once Microsoft's Visual C++ runtime is
                // installed (the baseline), and NLS is what Wine implements in full.
                "DOTNET_SYSTEM_GLOBALIZATION_USENLS": "1",
                // Wine reads controllers through SDL in winedevice.exe, which is never the app in
                // front; without this SDL drops every button press and stick move it gets.
                "SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS": "1"]
    }
}

/// The Windows profile's user folders, which Wine links to the Mac's own.
enum UserFolders {
    static let links = ["Documents": "Documents", "Downloads": "Downloads",
                        "Music": "Music", "Pictures": "Pictures", "Videos": "Movies"]
    static let neverLinked = ["Desktop"]

    static func set(shared: Bool, in prefix: URL) throws {
        let fm = FileManager.default
        let users = prefix.appendingPathComponent("drive_c/users")
        let home = fm.homeDirectoryForCurrentUser
        for user in (try? fm.contentsOfDirectory(atPath: users.path)) ?? []
        where user != "Public" && (try? fm.destinationOfSymbolicLink(atPath: users.appendingPathComponent(user).path)) == nil {
            for name in neverLinked {
                let item = users.appendingPathComponent(user).appendingPathComponent(name)
                if (try? fm.destinationOfSymbolicLink(atPath: item.path)) != nil {
                    try fm.removeItem(at: item)
                    try fm.createDirectory(at: item, withIntermediateDirectories: true)
                }
            }
            for (windowsName, macName) in links {
                let item = users.appendingPathComponent(user).appendingPathComponent(windowsName)
                let isLink = (try? fm.destinationOfSymbolicLink(atPath: item.path)) != nil
                if shared, !isLink {
                    // Only an empty folder is replaced: a program may have saved files there.
                    if (try? fm.contentsOfDirectory(atPath: item.path))?.isEmpty ?? true {
                        try? fm.removeItem(at: item)
                        try fm.createSymbolicLink(at: item, withDestinationURL: home.appendingPathComponent(macName))
                    }
                } else if !shared, isLink {
                    try fm.removeItem(at: item)
                    try fm.createDirectory(at: item, withIntermediateDirectories: true)
                }
            }
        }
    }
}
