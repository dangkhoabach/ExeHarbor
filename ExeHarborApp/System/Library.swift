import AppKit
import ExeHarborCore
import Observation
import os

private let logger = Logger(subsystem: "com.dangkhoabach.exeharbor", category: "library")

/// The app's state and every action on it: the engine, the library of
/// programs, the environments they live in and what is running.
@MainActor
@Observable
final class Library {
    static let shared = Library()

    enum EngineState: Equatable {
        case checking
        case missing
        case installing(EngineInstaller.Step)
        case preparing
        case ready
        case failed(String)
    }

    /// A file waiting for the user's go-ahead (the card shown before a first run).
    struct Inspection: Identifiable {
        let id = UUID()
        let url: URL
        let facts: ProgramFacts
        let rules: [CompatRule]
    }

    struct Running: Identifiable, Equatable {
        let id: pid_t
        let programID: UUID?
        let name: String
        let environmentID: UUID
        let startedAt: Date
    }

    private(set) var engineState: EngineState = .checking
    private(set) var programs: [ProgramRecord] = []
    private(set) var environments: [EnvironmentRecord] = []
    private(set) var running: [Running] = []
    var inspection: Inspection?
    /// Files opened before the engine was ready, run once it is.
    private var queuedFiles: [URL] = []
    /// Long work in progress, shown as a banner ("Installing Notepad++…").
    private(set) var activity: String?
    var errorMessage: String?

    let descriptor = EngineDescriptor.current
    let storage = StorageLayout.standard
    let database: AppDatabase?
    let compat: CompatDatabase
    private(set) var engine: EngineLayout?
    private(set) var engineModules: Set<String> = []

    private init() {
        database = try? AppDatabase(path: StorageLayout.standard.database.path)
        let rulesURL = Bundle.main.url(forResource: "compat-rules", withExtension: "json")
        compat = rulesURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? CompatDatabase(json: $0) } ?? CompatDatabase(rules: [])
        reload()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                          object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated { if let pid { Library.shared.processEnded(pid) } }
        }
    }

    var store: EnvironmentStore? {
        engine.map { EnvironmentStore(storage: storage, engine: $0, descriptor: descriptor) }
    }

    var adapter: Mach9Adapter? { engine.map(Mach9Adapter.init) }

    func reload() {
        programs = (try? database?.programs()) ?? []
        environments = (try? database?.environments()) ?? []
    }

    // MARK: - Engine

    func start() {
        if let layout = EngineInstaller.installed(descriptor, in: storage.engines) {
            useEngine(layout)
        } else {
            engineState = .missing
        }
    }

    func installEngine() {
        guard engineState != .preparing else { return }
        Task {
            do {
                engineState = .installing(.downloading(0))
                let layout = try await EngineInstaller.install(descriptor, into: storage.engines) { step in
                    Task { @MainActor in Library.shared.engineState = .installing(step) }
                }
                useEngine(layout)
            } catch {
                engineState = .failed(ErrorText.describe(error))
            }
        }
    }

    private func useEngine(_ layout: EngineLayout) {
        engine = layout
        engineModules = layout.moduleNames()
        guard let store, !store.isTemplateReady else {
            engineState = .ready
            runQueuedFiles()
            return
        }
        engineState = .preparing
        Task {
            do {
                try await store.prepareTemplate()
                engineState = .ready
                runQueuedFiles()
            } catch {
                engineState = .failed(ErrorText.describe(error))
            }
        }
    }

    private func runQueuedFiles() {
        let files = queuedFiles
        queuedFiles = []
        files.forEach(open)
    }

    // MARK: - Opening files

    /// A file from Finder, the Dock icon, a drop or Open…: a program already
    /// in the library runs at once, anything else gets the card first.
    func open(_ url: URL) {
        let target = resolveShortcut(url) ?? url
        if let known = programs.first(where: { $0.executablePath == target.path }) {
            launch(known)
            return
        }
        guard engineState == .ready else {
            queuedFiles.append(target)
            WindowPresenter.showMainWindow()
            return
        }
        let facts = ProgramInspector.inspect(target, engineModules: engineModules)
        let identity = ProgramIdentity(fileName: target.lastPathComponent, productName: facts.name,
                                       companyName: facts.company, version: facts.version, folder: target.deletingLastPathComponent())
        inspection = Inspection(url: target, facts: facts, rules: compat.rules(for: identity))
        WindowPresenter.showMainWindow()
    }

    /// A `.lnk` opened from Finder points at a program on this Mac.
    private func resolveShortcut(_ url: URL) -> URL? {
        guard url.pathExtension.lowercased() == "lnk", let link = WindowsShortcut(url: url) else { return nil }
        for env in environments {
            if let path = Mach9Adapter.macPath(link.target, prefix: storage.environment(env.id)),
               FileManager.default.fileExists(atPath: path.path) { return path }
        }
        return nil
    }

    /// The card's buttons: run an installer into its own environment, or add
    /// the program to the library (in the default environment) and run it.
    func proceed(with inspection: Inspection) {
        self.inspection = nil
        if inspection.facts.installer != nil {
            Task { await install(inspection) }
        } else {
            Task {
                guard let environment = await defaultEnvironment() else { return }
                if let program = add(inspection.url, facts: inspection.facts, environment: environment) {
                    await installRequirements(of: program, facts: inspection.facts)
                    launch(program)
                }
            }
        }
    }

    // MARK: - Environments

    func defaultEnvironment() async -> EnvironmentRecord? {
        if let existing = environments.first(where: \.isDefault) { return existing }
        return await createEnvironment(name: String(localized: "Default", bundle: AppLocale.bundle), isDefault: true,
                                       options: AppSettings.newEnvironmentOptions())
    }

    func createEnvironment(name: String, isDefault: Bool, options: EnvironmentOptions) async -> EnvironmentRecord? {
        guard let store else { return nil }
        let record = EnvironmentRecord(name: name, engine: descriptor.folderName, isDefault: isDefault)
        activity = String(localized: "Preparing \(name)…", bundle: AppLocale.bundle)
        defer { activity = nil }
        do {
            _ = try await store.create(id: record.id, options: options)
            try database?.save(record)
            reload()
            return record
        } catch {
            errorMessage = ErrorText.describe(error)
            return nil
        }
    }

    func prefix(of environmentID: UUID) -> URL { storage.environment(environmentID) }

    func isRunning(_ environmentID: UUID) -> Bool {
        engine.map { ServerKeeper(layout: $0).isRunning(prefix: prefix(of: environmentID)) } ?? false
    }

    func stop(_ environmentID: UUID) {
        guard let engine else { return }
        Task {
            await ServerKeeper(layout: engine).stop(prefix: prefix(of: environmentID))
            running.removeAll { $0.environmentID == environmentID }
        }
    }

    func setOptions(_ options: EnvironmentOptions, for environmentID: UUID) {
        guard let store else { return }
        Task {
            let folder = prefix(of: environmentID)
            await ServerKeeper(layout: store.engine).stop(prefix: folder)
            running.removeAll { $0.environmentID == environmentID }
            do { try await store.apply(options, to: folder) } catch { errorMessage = ErrorText.describe(error) }
        }
    }

    func delete(environment: EnvironmentRecord) {
        Task {
            if let engine { await ServerKeeper(layout: engine).stop(prefix: prefix(of: environment.id)) }
            for program in programs where program.environmentID == environment.id { removeShortcut(of: program) }
            try? FileManager.default.removeItem(at: prefix(of: environment.id))
            try? database?.deleteEnvironment(environment.id)
            reload()
        }
    }

    // MARK: - Installing

    private func install(_ inspection: Inspection) async {
        guard let engine, let environment = await createEnvironment(
            name: inspection.facts.name, isDefault: false, options: AppSettings.newEnvironmentOptions()) else { return }
        let folder = prefix(of: environment.id)
        let started = Date().addingTimeInterval(-2)
        activity = String(localized: "Installing \(inspection.facts.name)…", bundle: AppLocale.bundle)
        defer { activity = nil }
        let plan = LaunchPlanner.plan(for: inspection.url, facts: inspection.facts, rules: inspection.rules)
        let command = Mach9Adapter(layout: engine).command(for: plan, prefix: folder)
        let installLog = storage.logs.appendingPathComponent("install-\(environment.id.uuidString).log")
        do {
            let loader = try namedLoader(String(localized: "\(inspection.facts.name) Setup", bundle: AppLocale.bundle), engine: engine)
            logger.info("installer started: \(inspection.url.lastPathComponent, privacy: .public)")
            let result = try await ProcessRunner.run(loader, command.arguments, environment: command.environment,
                                                     currentDirectory: command.workingDirectory, log: installLog)
            logger.info("installer ended with status \(result.status)")
            // Some installers leave a helper or start what they installed; give them a moment.
            try? await Task.sleep(for: .seconds(3))
            logger.info("scanning for installed programs")
            // Off the main thread: it reads folders on disk, one of them the Mac's Desktop.
            let found = await Task.detached { InstalledProgramScanner.scan(prefix: folder, since: started) }.value
            logger.info("shortcuts found after install: \(found.count)")
            if found.isEmpty {
                errorMessage = result.status == 0
                    ? String(localized: "The installer finished but added no program to the Start menu. Open its folder in Environments to pick the program.", bundle: AppLocale.bundle)
                    : String(localized: "The installer stopped with status \(result.status). Its log is in Environments.", bundle: AppLocale.bundle)
                return
            }
            for item in found {
                let facts = ProgramInspector.inspect(item.executable, engineModules: engineModules)
                var program = add(item.executable, facts: facts, environment: environment, name: item.name)
                if let p = program { await installRequirements(of: p, facts: facts) }
                if let arguments = item.arguments, var p = program {
                    p.arguments = arguments.split(separator: " ").map(String.init)
                    try? database?.save(p)
                    program = p
                }
            }
            reload()
        } catch {
            logger.error("install failed: \(String(describing: error), privacy: .public)")
            errorMessage = ErrorText.describe(error)
        }
    }

    static let threeD: Set<GraphicsAPI> = [.direct3D8, .direct3D9, .direct3D10, .direct3D11, .direct3D12, .vulkan, .openGL]

    /// A symlink to the engine's loader named after what runs, so the Dock
    /// shows that name for a process ExeHarbor starts itself.
    private func namedLoader(_ name: String, engine: EngineLayout) throws -> URL {
        let folder = storage.root.appendingPathComponent("Launchers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = name.replacingOccurrences(of: "/", with: "-")
        let link = folder.appendingPathComponent(clean)
        try? FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: engine.loaderExecutable)
        return link
    }

    // MARK: - Library

    @discardableResult
    func add(_ executable: URL, facts: ProgramFacts, environment: EnvironmentRecord, name: String? = nil) -> ProgramRecord? {
        if let existing = programs.first(where: { $0.executablePath == executable.path }) { return existing }
        let icon = (try? PEFile(url: executable))?.iconData().flatMap { ShortcutAppBuilder.png(fromICO: $0) }
        let program = ProgramRecord(
            environmentID: environment.id, name: name ?? facts.name, executablePath: executable.path,
            company: facts.company, version: facts.version, architecture: facts.machine.map(Self.describe),
            graphics: facts.graphics.map(\.rawValue).sorted().joined(separator: ","), iconPNG: icon)
        do {
            try database?.save(program)
            try makeShortcut(for: program)
            reload()
            return programs.first { $0.id == program.id } ?? program
        } catch {
            errorMessage = ErrorText.describe(error)
            return nil
        }
    }

    func rename(_ program: ProgramRecord, to name: String) {
        var copy = program
        copy.name = name
        removeShortcut(of: program)
        copy.shortcutPath = nil
        try? database?.save(copy)
        _ = try? makeShortcut(for: copy)
        reload()
    }

    func setOverrides(_ overrides: UserOverrides, for program: ProgramRecord) {
        var copy = program
        copy.overrides = overrides
        try? database?.save(copy)
        reload()
    }

    func remove(_ program: ProgramRecord) {
        removeShortcut(of: program)
        // Only the shortcut's own Metal cache: DXMT's folder is named after the
        // file, and another program or another Wine app may share it.
        ShaderCache.standard?.clear(shaderFolders(of: program).suffix(1))
        try? database?.deleteProgram(program.id)
        reload()
    }

    /// DXMT's shaders by file name, then Metal's by the shortcut's bundle.
    func shaderFolders(of program: ProgramRecord) -> [URL] {
        ShaderCache.standard?.folders(executableName: program.executable.lastPathComponent,
                                      bundleID: ShortcutAppBuilder.bundleID(for: program.id)) ?? []
    }

    func isRunning(program: ProgramRecord) -> Bool {
        running.contains { $0.programID == program.id }
    }

    private func removeShortcut(of program: ProgramRecord) {
        if let path = program.shortcutPath { try? FileManager.default.removeItem(atPath: path) }
    }

    static func describe(_ machine: PEFile.Machine) -> String {
        switch machine {
        case .x86: "x86"
        case .x64: "x64"
        case .arm64: "ARM64"
        case .arm64ec: "ARM64EC"
        case .other(let raw): String(format: "0x%04X", raw)
        }
    }

    // MARK: - Launching

    func plan(for program: ProgramRecord) -> LaunchPlan {
        let facts = ProgramInspector.inspect(program.executable)
        let identity = ProgramIdentity(fileName: program.executable.lastPathComponent, productName: facts.name,
                                       companyName: facts.company, version: facts.version, folder: program.executable.deletingLastPathComponent())
        var plan = LaunchPlanner.plan(for: program.executable, facts: facts, rules: compat.rules(for: identity), overrides: program.overrides)
        if program.overrides.arguments == nil, !program.arguments.isEmpty { plan.arguments = program.arguments }
        return plan
    }

    /// Through the program's own shortcut app, so the Dock and ⌘Tab show its
    /// name and icon; the environment's wineserver is started first and kept
    /// for a while after, which makes the next start faster.
    /// - Parameter requirementsTried: set on the second call, after the missing
    ///   components were installed (or failed to), so a failed install runs the
    ///   program once anyway instead of trying again forever.
    func launch(_ program: ProgramRecord, diagnostic: Bool = false, requirementsTried: Bool = false) {
        guard let engine else {
            errorMessage = String(localized: "The engine is not ready yet.", bundle: AppLocale.bundle)
            return
        }
        guard FileManager.default.fileExists(atPath: program.executablePath) else {
            errorMessage = String(localized: "\(program.name) is no longer at \(program.executablePath).", bundle: AppLocale.bundle)
            return
        }
        // With the engine's modules, so a DLL only a component brings (MFC) is seen.
        let facts = ProgramInspector.inspect(program.executable, engineModules: engineModules)
        let missing = Component.required(by: facts, executable: program.executable)
            .filter { !$0.isInstalled(in: prefix(of: program.environmentID)) }
        logger.info("launch \(program.name, privacy: .public): \(facts.risks.count) risks, missing \(missing.map(\.rawValue), privacy: .public)")
        if !missing.isEmpty, !requirementsTried {
            Task {
                await installRequirements(of: program, facts: facts)
                launch(program, diagnostic: diagnostic, requirementsTried: true)
            }
            return
        }
        let plan = plan(for: program)
        let log = storage.logs.appendingPathComponent("\(program.id.uuidString).log")
        try? FileManager.default.removeItem(at: log)
        do {
            guard let shortcut = try makeShortcut(for: program, plan: plan, diagnostic: diagnostic) else { return }
            try ServerKeeper(layout: engine).ensureRunning(
                prefix: prefix(of: program.environmentID), msync: plan.msync, cpuCount: plan.cpuCount,
                seconds: AppSettings.keepServerSeconds,
                log: storage.logs.appendingPathComponent("server-\(program.environmentID.uuidString).log"))
            let started = Date()
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: shortcut, configuration: configuration) { app, error in
                Task { @MainActor in
                    if let error { Library.shared.errorMessage = ErrorText.describe(error); return }
                    guard let app else { return }
                    Library.shared.started(app.processIdentifier, program: program, at: started, log: log)
                }
            }
        } catch {
            errorMessage = ErrorText.describe(error)
        }
    }

    /// The program's Mac app in ~/Applications/ExeHarbor, made when the
    /// program joins the library (so Spotlight and Launchpad find it before
    /// its first run) and given the current settings before every run.
    @discardableResult
    func makeShortcut(for program: ProgramRecord, plan: LaunchPlan? = nil, diagnostic: Bool = false) throws -> URL? {
        guard let engine, let adapter, let launcherStub = Bundle.main.url(forResource: "ExeHarborLauncher", withExtension: nil) else { return nil }
        var command = adapter.command(for: plan ?? self.plan(for: program), prefix: prefix(of: program.environmentID))
        if diagnostic { command.environment["WINEDEBUG"] = "err+all,warn+module,fixme-all" }
        let config = LaunchConfig.text(command, log: storage.logs.appendingPathComponent("\(program.id.uuidString).log"))
        if let path = program.shortcutPath, FileManager.default.fileExists(atPath: path) {
            let existing = URL(fileURLWithPath: path)
            try ShortcutAppBuilder.updateConfig(config, in: existing)
            return existing
        }
        let icon = (try? PEFile(url: program.executable))?.iconData()
        let isGame = !program.graphicsAPIs.isDisjoint(with: Self.threeD)
        let built = try ShortcutAppBuilder.build(
            .init(programID: program.id, name: program.name, iconICO: icon, isGame: isGame, launchConfig: config),
            launcher: launcherStub, loader: engine.loaderExecutable)
        LSRegisterURL(built as CFURL, true)
        var copy = program
        copy.shortcutPath = built.path
        try database?.save(copy)
        reload()
        return built
    }

    private func started(_ pid: pid_t, program: ProgramRecord, at date: Date, log: URL) {
        running.append(Running(id: pid, programID: program.id, name: program.name, environmentID: program.environmentID, startedAt: date))
        guard var record = try? database?.insert(LaunchRecord(programID: program.id, startedAt: date, logPath: log.path)) else { return }
        reload()
        Task {
            if let ms = await WindowWatcher.firstWindow(of: pid, since: date) {
                record.firstWindowMs = ms
                try? database?.update(record)
            }
        }
    }

    private func processEnded(_ pid: pid_t) {
        guard let item = running.first(where: { $0.id == pid }) else { return }
        running.removeAll { $0.id == pid }
        guard let programID = item.programID,
              var last = (try? database?.launches(of: programID, limit: 1))?.first, last.endedAt == nil else { return }
        last.endedAt = Date()
        try? database?.update(last)
        // Gone within seconds without a window: say so, instead of nothing happening.
        if last.firstWindowMs == nil, Date().timeIntervalSince(last.startedAt) < 15 {
            errorMessage = String(localized: "\(item.name) closed right after it started, without showing a window. Open it in Programs and choose Run with Diagnostics to see why.", bundle: AppLocale.bundle)
        }
    }

    /// Wine Mono or the .NET Desktop Runtime, when the program needs one its
    /// environment lacks: installed before it runs rather than after it fails.
    func installRequirements(of program: ProgramRecord, facts: ProgramFacts) async {
        guard let engine else { return }
        let folder = prefix(of: program.environmentID)
        for component in Component.required(by: facts, executable: program.executable) where !component.isInstalled(in: folder) {
            activity = String(localized: "Installing \(component.displayName)…", bundle: AppLocale.bundle)
            await ServerKeeper(layout: engine).stop(prefix: folder)
            do {
                try await ComponentInstaller.install(component, into: folder, engine: engine,
                                                     log: storage.logs.appendingPathComponent("component-\(component.rawValue).log")) { fraction in
                    Task { @MainActor in
                        Library.shared.activity = String(localized: "Installing \(component.displayName)… \(Int(fraction * 100))%", bundle: AppLocale.bundle)
                    }
                }
            } catch {
                errorMessage = ErrorText.describe(error)
            }
            activity = nil
        }
    }

    func quit(_ item: Running) {
        NSRunningApplication(processIdentifier: item.id)?.terminate()
    }

    func log(of program: ProgramRecord) -> String {
        (try? String(contentsOf: storage.logs.appendingPathComponent("\(program.id.uuidString).log"), encoding: .utf8)) ?? ""
    }

    // MARK: - Components

    func install(_ component: Component, in environmentID: UUID) {
        guard let engine else { return }
        Task {
            activity = String(localized: "Installing \(component.displayName)…", bundle: AppLocale.bundle)
            defer { activity = nil }
            let folder = prefix(of: environmentID)
            await ServerKeeper(layout: engine).stop(prefix: folder)
            do {
                try await ComponentInstaller.install(component, into: folder, engine: engine,
                                                     log: storage.logs.appendingPathComponent("component-\(component.rawValue).log")) { _ in }
            } catch {
                errorMessage = ErrorText.describe(error)
            }
        }
    }
}
