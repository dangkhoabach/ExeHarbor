import Foundation

/// What the user reads before a bottle of Whisky is brought into a new environment: what comes over,
/// what stays behind, and what needs their attention. Nothing is copied or changed for it.
public struct ImportReport: Sendable {
    /// A program that gets a place in the library.
    public struct Program: Sendable, Equatable {
        public enum Place: Sendable, Equatable {
            /// It comes over; its path within the environment.
            case environment(String)
            /// It is outside of the bottle and is used where it is.
            case elsewhere
            /// It is in a part of the bottle that stays behind.
            case staysBehind
        }

        /// The name the user gave it, the one of its shortcut, or its own.
        public var name: String
        public var file: URL
        public var place: Place
        public var arguments: [String]
        /// What ExeHarbor knows of it, with what is known to stop it.
        public var facts: ProgramFacts
        /// Set for a game of the Steam client in the bottle. `file` is the game's largest program.
        public var steamAppID: Int?
    }

    /// Something the user set for the bottle that has no meaning in an environment.
    public enum Setting: Sendable, Equatable {
        case windowsVersion(String), sync(String), avx, metalHUD, metalTrace, rayTracing, dxvk
    }

    /// Something the user set for the programs with one file name that has no place in the library.
    public struct ProgramSetting: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// Names only: a value may be a password or a key.
            case environmentVariables([String])
            case locale(String)
            /// Of a program that is not in the list.
            case arguments([String])
        }
        public var program: String
        public var kind: Kind
    }

    /// Something winetricks added to the bottle.
    public struct Component: Sendable, Equatable {
        /// As winetricks calls it, such as `vcrun2019`.
        public var name: String
        /// An environment has it, or gets it before a program that needs it runs.
        public var isCovered: Bool
    }

    public var files: PrefixSurvey
    /// Pinned programs, the ones in the Start menu, Steam with its games, and the main program of
    /// each folder that comes over and has none of those.
    public var programs: [Program]
    /// Pins whose file is gone.
    public var gonePrograms: [String]
    /// Keys of the registry that come over.
    public var registryKeys: Int
    /// Types of files and parts for other programs that installers registered with Windows, and
    /// Windows services. They stay behind; an installer that runs again adds them.
    public var registrations: [String]
    public var services: [String]
    /// Binary values in them that name a folder of the bottle, which no longer is there.
    public var unmovedValues: Int
    /// The bottle draws at the screen's full resolution, which an environment can as well.
    public var retina: Bool
    public var settings: [Setting]
    public var programSettings: [ProgramSetting]
    /// Files with the settings of a program that could not be read.
    public var unreadableSettings: [String]
    public var components: [Component]

    /// - Parameters:
    ///   - template: an environment as it is when it is new.
    ///   - engineModules: every module the engine has (`EngineLayout.moduleNames`).
    public init(of bottle: WhiskyBottle, into template: URL, engineModules: Set<String> = []) async throws {
        async let survey = PrefixSurvey(of: bottle.folder, into: template)
        async let registry = Self.registry(of: bottle.folder, into: template)
        async let registered = WineRegistryFile.registrations(of: bottle.folder, leavingOut: template)

        files = try await survey
        (registryKeys, unmovedValues, retina) = try await registry
        (registrations, services) = try await registered
        programs = []
        let folder = bottle.folder.resolvingSymlinksInPath().path + "/"
        for var program in await Self.programs(in: bottle, files: files, engineModules: engineModules) {
            if program.file.path.lowercased().hasPrefix(folder.lowercased()) {
                program.place = files.destination(of: String(program.file.path.dropFirst(folder.count))).map { .environment($0) } ?? .staysBehind
            }
            programs.append(program)
        }
        gonePrograms = bottle.pins.filter { !FileManager.default.fileExists(atPath: $0.file.path) }.map(\.name)
        settings = Self.settings(of: bottle)
        let names = Set(programs.map { $0.file.lastPathComponent.lowercased() })
        programSettings = bottle.programSettings.sorted { $0.key < $1.key }.flatMap { program, set in
            var kinds: [ProgramSetting.Kind] = []
            if !set.environmentVariables.isEmpty { kinds.append(.environmentVariables(set.environmentVariables)) }
            if !set.locale.isEmpty { kinds.append(.locale(set.locale)) }
            if !set.arguments.isEmpty, !names.contains(program.lowercased()) { kinds.append(.arguments(set.arguments)) }
            return kinds.map { ProgramSetting(program: program, kind: $0) }
        }
        unreadableSettings = bottle.unreadableSettings
        components = Self.components(of: bottle.folder)
        // Whisky put these four there itself, or winetricks did.
        if bottle.settings.dxvk || components.contains(where: { $0.name.hasPrefix("dxvk") }) {
            let dxvk = ["dxgi.dll", "d3d9.dll", "d3d10core.dll", "d3d11.dll"]
            files.foreignFiles.removeAll { file in dxvk.contains { file.hasSuffix("/" + $0) } }
        }
    }

    // MARK: - Programs

    /// The folders that come over and hold one program each.
    private static func programFolders(in files: PrefixSurvey, of bottle: WhiskyBottle) -> [String] {
        let fm = FileManager.default, local = "drive_c/users/\(files.profile.old)/AppData/Local/Programs".lowercased()
        return files.items.flatMap { item -> [String] in
            let path = item.path.lowercased(), parent = (path as NSString).deletingLastPathComponent
            if ["drive_c/program files", "drive_c/program files (x86)", local].contains(parent) { return [item.path] }
            guard parent == "drive_c" || path == local, let names = try? fm.contentsOfDirectory(atPath: bottle.folder.appendingPathComponent(item.path).path).sorted() else { return [] }
            // A folder such as `C:\Games` has one in it for each.
            return names.contains { $0.lowercased().hasSuffix(".exe") } ? [item.path] : names.map { item.path + "/" + $0 }
        }
    }

    private static func programs(in bottle: WhiskyBottle, files: PrefixSurvey, engineModules: Set<String>) async -> [Program] {
        var found: [(name: String, file: URL, arguments: [String]?, steamAppID: Int?)] = []
        func add(_ name: String, _ file: URL, _ arguments: [String]? = nil) {
            let file = file.resolvingSymlinksInPath()
            guard !bottle.hidden.contains(where: { isSame($0.resolvingSymlinksInPath(), file) }), !found.contains(where: { isSame($0.file, file) }) else { return }
            found.append((name, file, arguments, nil))
        }
        for pin in bottle.programs { add(pin.name, pin.file) }
        // Whisky deletes the shortcuts of a bottle it opens. What an installer added since is still there.
        for program in InstalledProgramScanner.scan(prefix: bottle.folder) {
            add(program.name, program.executable, program.arguments?.split(separator: " ").map(String.init))
        }
        for folder in ["Program Files (x86)", "Program Files"] {
            let steam = bottle.folder.appendingPathComponent("drive_c/\(folder)/Steam/steam.exe")
            if FileManager.default.fileExists(atPath: steam.path) { add("Steam", steam) }
        }
        for steam in found.map(\.file) where steam.lastPathComponent.lowercased() == "steam.exe" {
            for game in SteamLibrary.games(steam: steam, prefix: bottle.folder) {
                // Without one there is nothing to start, as for Steam's own redistributables.
                guard let file = SteamLibrary.mainExecutable(in: game.folder) else { continue }
                found.append((game.name, file.resolvingSymlinksInPath(), nil, game.appID))
            }
        }

        for folder in programFolders(in: files, of: bottle).map({ $0 + "/" }) {
            let inside = files.executables.filter { $0.path.hasPrefix(folder) }.map { (path: String($0.path.dropFirst(folder.count)), bytes: $0.bytes) }
            guard let main = SteamLibrary.mainExecutable(among: inside) else { continue }
            let whole = bottle.folder.appendingPathComponent(folder).resolvingSymlinksInPath(), file = whole.appendingPathComponent(main)
            guard !found.contains(where: { $0.file.path.lowercased().hasPrefix(whole.path.lowercased() + "/") }) else { continue }
            let facts = ProgramInspector.inspect(file, engineModules: engineModules)
            if facts.isGUI, facts.installer == nil { add(facts.name, file) }
        }

        let settings = Dictionary(bottle.programSettings.map { ($0.key.lowercased(), $0.value.arguments) }) { first, _ in first }
        return await withTaskGroup(of: (Int, Program).self) { group in
            for (index, item) in found.enumerated() {
                group.addTask {
                    let set = settings[item.file.lastPathComponent.lowercased()] ?? []
                    return (index, Program(name: item.name, file: item.file, place: .elsewhere, arguments: set.isEmpty ? item.arguments ?? [] : set,
                                           facts: facts(of: item.file, engineModules: engineModules), steamAppID: item.steamAppID))
                }
            }
            var programs: [(Int, Program)] = []
            for await program in group { programs.append(program) }
            return programs.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func isSame(_ a: URL, _ b: URL) -> Bool { a.path.lowercased() == b.path.lowercased() }

    /// A program in Downloads, Documents or on the Desktop is not opened: macOS would ask the user
    /// about the folder in the middle of a list of bottles.
    private static func facts(of file: URL, engineModules: Set<String>) -> ProgramFacts {
        guard !ProgramInspector.isSharedUserFolder(file.deletingLastPathComponent()) else {
            return ProgramFacts(name: file.deletingPathExtension().lastPathComponent, isGUI: true, graphics: [], risks: [])
        }
        return ProgramInspector.inspect(file, engineModules: engineModules)
    }

    // MARK: - Settings

    private static func registry(of folder: URL, into template: URL) throws -> (keys: Int, unmoved: Int, retina: Bool) {
        let paths = MovedPaths(from: folder, to: template, profile: PrefixSurvey.profile(of: folder, into: template))
        let count = try WineRegistryFile.export(folder, leavingOut: template, moving: paths) { _ in }
        let retina = try? WineRegistryFile(.user, of: folder).string("RetinaMode", in: "Software\\Wine\\Mac Driver")
        return (count.keys, count.unmoved, retina?.lowercased().hasPrefix("y") == true)
    }

    private static func settings(of bottle: WhiskyBottle) -> [Setting] {
        let set = bottle.settings, usual = WhiskyBottle.Settings()
        var settings: [Setting] = []
        if set.windowsVersion != usual.windowsVersion { settings.append(.windowsVersion(set.windowsVersion)) }
        if set.sync != usual.sync { settings.append(.sync(set.sync)) }
        if set.avx { settings.append(.avx) }
        if set.metalHUD { settings.append(.metalHUD) }
        if set.metalTrace { settings.append(.metalTrace) }
        if set.rayTracing { settings.append(.rayTracing) }
        if set.dxvk { settings.append(.dxvk) }
        return settings
    }

    /// winetricks writes one line for each it added.
    private static func components(of folder: URL) -> [Component] {
        let log = (try? String(contentsOf: folder.appendingPathComponent("winetricks.log"), encoding: .utf8)) ?? ""
        var names: [String] = []
        for line in log.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) })
        where !line.isEmpty && line.allSatisfy({ $0.isLetter || $0.isNumber || "_.=-".contains($0) }) && line.first != "-" && !names.contains(line) {
            names.append(line)
        }
        // Visual C++ since 2015 is one package, .NET is Wine Mono or Microsoft's runtime, fonts are
        // files that come over, and the engine draws Direct3D itself.
        let covered = ["vcrun2015", "vcrun2017", "vcrun2019", "vcrun2022", "dotnet", "mono", "corefonts", "allfonts", "cjkfonts", "dxvk", "vkd3d"]
        return names.map { name in Component(name: name, isCovered: covered.contains(where: name.hasPrefix)) }
    }
}
