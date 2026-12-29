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
        /// Its row in the launch history: the end goes to this launch, not to
        /// the program's latest one, which may be another start of it.
        let launchID: Int64?
        /// Started from its shortcut (the Dock, Spotlight, Finder), not from here:
        /// its log goes on after the runs before.
        var fromShortcut = false
    }

    private(set) var engineState: EngineState = .checking
    private(set) var programs: [ProgramRecord] = []
    private(set) var environments: [EnvironmentRecord] = []
    private(set) var running: [Running] = [] {
        didSet {
            FrameRecorder.shared.runningChanged()
            for item in oldValue where !running.contains(where: { $0.launchID == item.launchID }) {
                if let programID = item.programID { SaveKeeper.shared.runEnded(programID, from: item.startedAt) }
            }
        }
    }
    /// Programs asked to run that show no window yet, so their tile says they are starting.
    private(set) var starting: Set<UUID> = []
    var inspection: Inspection? {
        didSet {
            // The next file's card once this one closes, after the sheet has gone.
            guard inspection == nil, !pendingInspections.isEmpty else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                if inspection == nil, !pendingInspections.isEmpty { inspection = pendingInspections.removeFirst() }
            }
        }
    }
    /// Files opened while a card was showing, each waiting for its own.
    private var pendingInspections: [Inspection] = []
    /// Files opened before the engine was ready, run once it is.
    private var queuedFiles: [URL] = []
    /// The baseline going into the template; new environments wait for it.
    private var runtimesTask: Task<Void, Never>?
    /// Environments given their one try at the baseline this session, and
    /// those still at it, which a launch waits for.
    private var baselineTried: Set<UUID> = []
    private var baselineRunning: [UUID: Task<Void, Never>] = [:]
    private var environmentsSwept = false
    /// 32-bit programs that crashed with no-execute on, given one more run with it off this
    /// session (retriesWithoutNoExecute), and those in that run, kept off once a window shows.
    private var noExecuteTried: Set<UUID> = []
    private var noExecuteTrials: Set<UUID> = []
    /// Program and executable (lowercased) pairs already run again with wined3d this session.
    private var wined3dTried: Set<String> = []
    private var baselinePart: String?
    /// Long work in progress, shown as a banner ("Installing Notepad++…").
    private(set) var activity: String?
    var errorMessage: String?
    var antiCheatWarning: AntiCheatWarning?

    let descriptor = EngineDescriptor.current
    /// The tests have a folder of their own: they run inside the app, and would change the library of whoever runs them.
    let storage = NSClassFromString("XCTestCase") == nil ? StorageLayout.standard
        : StorageLayout(root: FileManager.default.temporaryDirectory.appendingPathComponent("exeharbor-tests-\(ProcessInfo.processInfo.processIdentifier)"))
    let database: AppDatabase?
    let compat: CompatDatabase
    private(set) var engine: EngineLayout?
    /// An earlier engine was on this Mac at the start while the one this version runs with was not:
    /// the first-run screen then asks for an update instead of welcoming.
    private(set) var replacesEarlierEngine = false
    private(set) var engineModules: Set<String> = []

    /// The environments whose installer is followed until its programs are in the library.
    private var installing: Set<UUID> = []

    // Steam games (SteamLibrary).
    private var steamSyncing = false
    private var steamSyncAgain = false
    private var steamWatcher: FolderWatcher?
    /// Games asked to run through Steam whose process has not shown yet, with the time they were asked.
    private var steamStarts: [UUID: Date] = [:]
    /// The apps seen so far, to tell the new ones: a program opened from its shortcut, and a game,
    /// which the engine starts for Steam itself, so macOS reports no launch for it, only a new running app.
    private var knownApps: Set<pid_t> = []
    private var appsObservation: NSKeyValueObservation?

    private init() {
        database = try? AppDatabase(path: storage.database.path)
        let rulesURL = Bundle.main.url(forResource: "compat-rules", withExtension: "json")
        compat = rulesURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? CompatDatabase(json: $0) } ?? CompatDatabase(rules: [])
        reload()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                          object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier, bundleID = app?.bundleIdentifier, launchedAt = app?.launchDate
            MainActor.assumeIsolated { if let pid { Library.shared.processEnded(pid, bundleID: bundleID, launchedAt: launchedAt) } }
        }
        knownApps = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        appsObservation = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            Task { @MainActor in Library.shared.appsChanged() }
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
        // What runs since before ExeHarbor opened.
        for app in NSWorkspace.shared.runningApplications { follow(app, isNew: false) }
        if let layout = EngineInstaller.installed(descriptor, in: storage.engines) {
            useEngine(layout)
        } else {
            replacesEarlierEngine = storage.otherEngines(than: descriptor).contains { $0.deletingLastPathComponent() == storage.engines }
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
                // What an earlier engine still runs ends here: two engines cannot share an environment.
                for environment in environments { await ServerKeeper(layout: layout).stop(prefix: prefix(of: environment.id)) }
                useEngine(layout)
            } catch {
                engineState = .failed(ErrorText.describe(error))
            }
        }
    }

    private func useEngine(_ layout: EngineLayout) {
        engine = layout
        engineModules = layout.moduleNames()
        refreshShortcuts()
        syncSteamGames()
        // An earlier engine and its template, once the shortcuts start this one and nothing runs.
        if environments.allSatisfy({ !isRunning($0.id) }) {
            for folder in storage.otherEngines(than: descriptor) { try? FileManager.default.removeItem(at: folder) }
        }
        if let store { Task.detached { store.removeUnfinishedImports() } }
        guard let store, !store.isTemplateReady else {
            engineState = .ready
            addRuntimesToTemplate()
            runQueuedFiles()
            return
        }
        engineState = .preparing
        Task {
            do {
                try await store.prepareTemplate()
                engineState = .ready
                addRuntimesToTemplate()
                runQueuedFiles()
            } catch {
                engineState = .failed(ErrorText.describe(error))
            }
        }
    }

    /// A program started from its Mac app in the Dock or Launchpad runs with
    /// the settings written there, so each one gets those of this version
    /// (its rules, the engine's path) when ExeHarbor opens.
    func refreshShortcuts() {
        for program in programs where program.shortcutPath != nil {
            _ = try? makeShortcut(for: program)
        }
    }

    /// Once per template, in the background. Offline it is tried again at the
    /// next start; meanwhile each environment gets what it lacks before it runs.
    private func addRuntimesToTemplate() {
        guard let store, store.isTemplateReady else { return }
        if !store.isTemplateUpToDate, runtimesTask == nil {
            runtimesTask = Task {
                do {
                    try await store.upgradeTemplate(step: Self.announce, progress: Self.announce)
                    logger.info("template brought up to the baseline")
                } catch {
                    logger.error("template baseline failed: \(String(describing: error), privacy: .public)")
                }
                activity = nil
            }
        }
        // A program's shortcut in the Dock or Spotlight starts the engine
        // without the app, so an environment only used that way would never
        // get the baseline before a run: every idle one gets it here, in turn.
        guard !environmentsSwept else { return }
        environmentsSwept = true
        Task {
            await runtimesTask?.value
            for environment in environments { await bringUpToBaseline(environment.id) }
        }
    }

    /// The engine's files in an environment made by an earlier engine, and the
    /// baseline in one made before it or while it could not be downloaded:
    /// once per environment and session, while nothing in it runs.
    private func bringUpToBaseline(_ environmentID: UUID) async {
        if let task = baselineRunning[environmentID] { return await task.value }
        let folder = prefix(of: environmentID)
        guard let store, !baselineTried.contains(environmentID), store.needsPreparing(folder),
              !isRunning(environmentID) else { return }
        baselineTried.insert(environmentID)
        let task = Task {
            do {
                if !store.isSetUpByThisEngine(folder) {
                    let name = environments.first { $0.id == environmentID }?.name ?? ""
                    activity = String(localized: "Updating \(name) for the new engine…", bundle: AppLocale.bundle)
                    try await store.updateForEngine(folder)
                    logger.info("environment updated for the engine")
                }
                try await store.addBaseline(to: folder, step: Self.announce, progress: Self.announce)
                logger.info("environment brought up to the baseline")
            } catch {
                logger.error("environment baseline failed: \(String(describing: error), privacy: .public)")
            }
            activity = nil
            baselineRunning[environmentID] = nil
        }
        baselineRunning[environmentID] = task
        await task.value
    }

    private nonisolated static func announce(_ part: EnvironmentStore.Baseline) {
        Task { @MainActor in
            Library.shared.baselinePart = part.displayName
            Library.shared.activity = String(localized: "Installing \(part.displayName)…", bundle: AppLocale.bundle)
        }
    }

    private nonisolated static func announce(_ fraction: Double) {
        Task { @MainActor in
            guard let name = Library.shared.baselinePart, Library.shared.activity != nil else { return }
            Library.shared.activity = String(localized: "Installing \(name)… \(Int(fraction * 100))%", bundle: AppLocale.bundle)
        }
    }

    private func runQueuedFiles() {
        let files = queuedFiles
        queuedFiles = []
        files.forEach(open)
    }

    // MARK: - Opening files

    /// A file from Finder, the Dock icon, a drop or Open…: a program already
    /// in the library runs at once, or shows its window when it runs; anything
    /// else gets the card first.
    func open(_ url: URL) {
        let target = resolveShortcut(url) ?? url
        switch Self.opening(target.path, programs: programs, running: running) {
        case .show(let item): return show(item)
        case .run(let program): return launch(program)
        case .inspect: break
        }
        guard engineState == .ready else {
            queuedFiles.append(target)
            WindowPresenter.showMainWindow()
            return
        }
        let facts = ProgramInspector.inspect(target, engineModules: engineModules)
        let identity = ProgramIdentity(fileName: target.lastPathComponent, productName: facts.name,
                                       companyName: facts.company, version: facts.version, folder: target.deletingLastPathComponent())
        let card = Inspection(url: target, facts: facts, rules: compat.rules(for: identity))
        if inspection == nil {
            inspection = card
        } else if inspection?.url != target, !pendingInspections.contains(where: { $0.url == target }) {
            pendingInspections.append(card)
        }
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
                if var program = add(inspection.url, facts: inspection.facts, environment: environment) {
                    if inspection.facts.isBlocked { program = acceptAntiCheat(of: program) }   // the card said it
                    await installRequirements(of: program, facts: inspection.facts)
                    launch(program)
                }
            }
        }
    }

    // MARK: - Environments

    /// The one being made: two files opened together, before there is a
    /// default environment, both wait for it instead of making one each.
    private var defaultEnvironmentTask: Task<EnvironmentRecord?, Never>?

    func defaultEnvironment() async -> EnvironmentRecord? {
        if let existing = environments.first(where: \.isDefault) { return existing }
        if let pending = defaultEnvironmentTask { return await pending.value }
        let task = Task {
            await createEnvironment(name: String(localized: "Default", bundle: AppLocale.bundle), isDefault: true,
                                    options: AppSettings.newEnvironmentOptions())
        }
        defaultEnvironmentTask = task
        let record = await task.value
        defaultEnvironmentTask = nil
        return record
    }

    func createEnvironment(name: String, isDefault: Bool, options: EnvironmentOptions) async -> EnvironmentRecord? {
        guard let store else { return nil }
        await runtimesTask?.value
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

    /// A bottle of Whisky as a new environment, with the programs the user chose in the library.
    /// - Parameters:
    ///   - refusedSteamGames: games that stay out of the library, where Steam's own would come by themselves.
    ///   - willFill: the environment is there; its programs come next.
    func bringOver(_ bottle: WhiskyBottle, programs chosen: [ImportReport.Program], refusedSteamGames: [Int], drives: Set<String>, retina: Bool,
                   store: EnvironmentStore, step: @escaping @Sendable (EnvironmentStore.ImportStep) -> Void,
                   willFill: () -> Void) async throws -> (environment: EnvironmentRecord, skipped: [String]) {
        await runtimesTask?.value
        activity = String(localized: "Bringing over “\(bottle.name)”…", bundle: AppLocale.bundle)
        defer { activity = nil }
        var options = AppSettings.newEnvironmentOptions()
        options.retina = retina
        let taken = Set(environments.map(\.displayName))
        let name = taken.contains(bottle.name) ? (2...).lazy.map { "\(bottle.name) \($0)" }.first { !taken.contains($0) }! : bottle.name
        let record = EnvironmentRecord(name: name, engine: descriptor.folderName, isDefault: false)
        let skipped = try await store.bringOver(bottle, drives: drives, id: record.id, options: options, step: step)
        do { try database?.save(record) } catch {
            try? FileManager.default.removeItem(at: storage.environment(record.id))
            throw error
        }
        reload()
        willFill()
        AppSettings.hiddenSteamGames.formUnion(refusedSteamGames.map { AppSettings.steamGameKey($0, in: record.id) })
        // Steam's games come with Steam.
        for program in chosen where program.steamAppID == nil {
            await Task.yield()   // the window answers between two programs
            let file = if case .environment(let path) = program.place { prefix(of: record.id).appendingPathComponent(path) } else { program.file }
            guard var entry = add(file, facts: program.facts, environment: record, name: program.name) else { continue }
            if !program.arguments.isEmpty, entry.arguments.isEmpty {
                entry.arguments = program.arguments
                try? database?.save(entry)
                _ = try? makeShortcut(for: entry, facts: program.facts)
            }
        }
        reload()
        return (record, skipped)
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

    /// - Parameter savesFirst: the saves of its games go into a backup before it, and it stays when one fails.
    func delete(environment: EnvironmentRecord, savesFirst: Bool = false) {
        Task {
            if let engine { await ServerKeeper(layout: engine).stop(prefix: prefix(of: environment.id)) }
            if savesFirst {
                do {
                    for game in SaveKeeper.shared.gamesWithSaves(in: environment.id, of: programs) { try await SaveKeeper.shared.backUp(game) }
                } catch {
                    errorMessage = String(localized: "The environment was not deleted, because its saves could not be backed up. \(ErrorText.describe(error))", bundle: AppLocale.bundle)
                    return
                }
            }
            let programs = programs.filter { $0.environmentID == environment.id }, folder = prefix(of: environment.id)
            // The game of one may be on the Mac's own disk, and stays without the environment.
            do {
                for program in programs {
                    if program.executable.path.hasPrefix(folder.path + "/") { ModKeeper.shared.forget(program) } else { try ModKeeper.shared.clear(program) }
                }
            } catch {
                errorMessage = String(localized: "The environment was not deleted, because mods are still in one of its games. \(ErrorText.describe(error))", bundle: AppLocale.bundle)
                return
            }
            for program in programs { removeShortcut(of: program) }
            for program in programs { FrameRecorder.shared.removeAll(of: program.id) }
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
        await bringUpToBaseline(environment.id)
        let started = Date().addingTimeInterval(-2)
        activity = String(localized: "Installing \(inspection.facts.name)…", bundle: AppLocale.bundle)
        installing.insert(environment.id)
        defer { activity = nil; installing.remove(environment.id) }
        let plan = LaunchPlanner.plan(for: inspection.url, facts: inspection.facts, rules: inspection.rules)
        let command = Mach9Adapter(layout: engine).command(for: plan, prefix: folder)
        let installLog = storage.logs.appendingPathComponent("install-\(environment.id.uuidString).log")
        do {
            let bundle = try installerApp(for: inspection, environment: environment, command: command, log: installLog)
            // Started apart, so the environment's server is not one of the
            // installer's own processes (as for a program's shortcut).
            try ServerKeeper(layout: engine).ensureRunning(
                prefix: folder, msync: plan.msync, cpuCount: plan.cpuCount, seconds: AppSettings.keepServerSeconds,
                log: storage.logs.appendingPathComponent("server-\(environment.id.uuidString).log"))
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.activates = true
            let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
            logger.info("installer started: \(inspection.url.lastPathComponent, privacy: .public)")
            // The process itself: Launch Services counts the app as running
            // while anything it started still runs (the program an installer
            // opens on its last page), so isTerminated stays false.
            let pid = app.processIdentifier
            while kill(pid, 0) == 0 { try? await Task.sleep(for: .milliseconds(500)) }
            logger.info("installer ended")
            await addInstalled(to: environment, since: started)
        } catch {
            logger.error("install failed: \(String(describing: error), privacy: .public)")
            errorMessage = ErrorText.describe(error)
        }
    }

    /// What an installer that ran in `environment` since `started` added to the Start menu.
    private func addInstalled(to environment: EnvironmentRecord, since started: Date) async {
        let folder = prefix(of: environment.id), bundleID = ShortcutAppBuilder.bundleID(for: environment.id)
        // Some installers leave a helper or start what they installed; give them a moment.
        try? await Task.sleep(for: .seconds(3))
        logger.info("scanning for installed programs")
        // Off the main thread: it reads folders on disk, one of them the Mac's Desktop.
        let found = await Task.detached {
            await InstalledProgramScanner.scan(prefix: folder, since: started) {
                !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
            }
        }.value
        logger.info("shortcuts found after install: \(found.count)")
        // One that ran again, to update or repair, may find its programs here already.
        if found.isEmpty, !programs.contains(where: { $0.environmentID == environment.id }) {
            errorMessage = String(localized: "The installer finished but added no program to the Start menu. Open its folder in Environments to pick the program. If it said it does not support this version of Windows, it is made for x64 Windows only: look for the program's ARM64 (Windows on Arm) download, which also runs faster here.", bundle: AppLocale.bundle)
            return
        }
        for item in found where !programs.contains(where: { $0.executablePath == item.executable.path }) {
            let facts = ProgramInspector.inspect(item.executable, engineModules: engineModules)
            let program = add(item.executable, facts: facts, environment: environment, name: item.name)
            if let p = program { await installRequirements(of: p, facts: facts) }
            if let arguments = item.arguments, var p = program {
                p.arguments = arguments.split(separator: " ").map(String.init)
                try? database?.save(p)
            }
        }
        reload()
    }

    /// An installer closed and opened again from its icon in the Dock, not from here, that ended.
    private func installerEnded(bundleID: String, launchedAt: Date) {
        guard let environment = environments.first(where: { ShortcutAppBuilder.bundleID(for: $0.id) == bundleID }),
              !installing.contains(environment.id) else { return }
        installing.insert(environment.id)
        Task {
            await addInstalled(to: environment, since: launchedAt)
            installing.remove(environment.id)
        }
    }

    nonisolated static let threeD: Set<GraphicsAPI> = [.direct3D8, .direct3D9, .direct3D10, .direct3D11, .direct3D12, .vulkan, .openGL]

    /// The installer as a small Mac app like a program's shortcut, opened
    /// through Launch Services so the Dock shows "<name> Setup" with the
    /// installer's icon. The engine's loader names any process it starts
    /// itself after its own bundle ("wine"), so a window an installer opens
    /// from a second process of its own (Inno Setup's) still shows that.
    private func installerApp(for inspection: Inspection, environment: EnvironmentRecord,
                              command: LaunchCommand, log: URL) throws -> URL {
        guard let engine, let launcherStub = Bundle.main.url(forResource: "ExeHarborLauncher", withExtension: nil) else {
            throw EngineInstaller.Failure.unpack("ExeHarborLauncher is missing from the app")
        }
        let folder = storage.root.appendingPathComponent("Launchers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Installers that ended, once nothing they started runs (the Dock
        // keeps their icon until then), and the symlinks earlier versions left.
        for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let id = Bundle(url: item)?.bundleIdentifier
            if item.pathExtension != "app" || id.map({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }) ?? true {
                try? FileManager.default.removeItem(at: item)
            }
        }
        return try ShortcutAppBuilder.build(
            .init(programID: environment.id,
                  name: String(localized: "\(inspection.facts.name) Setup", bundle: AppLocale.bundle),
                  iconICO: (try? PEFile(url: inspection.url))?.iconData(), isGame: false,
                  launchConfig: LaunchConfig.text(command, log: log)),
            launcher: launcherStub, loader: engine.loaderExecutable, folder: folder)
    }

    // MARK: - Library

    @discardableResult
    func add(_ executable: URL, facts: ProgramFacts, environment: EnvironmentRecord, name: String? = nil,
             steamAppID: Int? = nil) -> ProgramRecord? {
        if let existing = programs.first(where: { $0.executablePath == executable.path }) { return existing }
        let icon = (try? PEFile(url: executable))?.iconData().flatMap { ShortcutAppBuilder.png(fromICO: $0) }
        let program = ProgramRecord(
            environmentID: environment.id, name: name ?? facts.name, executablePath: executable.path,
            company: facts.company, version: facts.version, architecture: facts.machine.map(Self.describe),
            graphics: facts.graphics.map(\.rawValue).sorted().joined(separator: ","), iconPNG: icon, steamAppID: steamAppID)
        do {
            try database?.save(program)
            try makeShortcut(for: program, facts: facts)
            reload()
            if program.isSteamClient { syncSteamGames() }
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
        // Its games' shortcuts open Steam's, which has another name now.
        if copy.isSteamClient {
            for game in programs where game.steamAppID != nil && game.environmentID == copy.environmentID { _ = try? makeShortcut(for: game) }
        }
    }

    func setOverrides(_ overrides: UserOverrides, for program: ProgramRecord) {
        var copy = program
        copy.overrides = overrides
        try? database?.save(copy)
        _ = try? makeShortcut(for: copy)   // a start from the Dock reads its settings there
        reload()
        // A Steam game's own settings reach it through Steam's rules file, read at each start.
        if copy.steamAppID != nil, let steam = steamClient(in: copy.environmentID) { _ = plan(for: steam) }
    }

    /// Its loaders' rule comes and goes with its mods.
    func modsChanged(of program: ProgramRecord) {
        if program.steamAppID == nil { _ = try? makeShortcut(for: program) } else if let steam = steamClient(in: program.environmentID) { _ = plan(for: steam) }
    }

    func remove(_ program: ProgramRecord) {
        do { try ModKeeper.shared.clear(program) } catch {
            errorMessage = String(localized: "\(program.name) stays in the library, because its mods are still in the game. \(ErrorText.describe(error))", bundle: AppLocale.bundle)
            return
        }
        // Out of the library, a Steam game stays out: the next look at Steam's library would add it again.
        if let appID = program.steamAppID {
            AppSettings.hiddenSteamGames.insert(AppSettings.steamGameKey(appID, in: program.environmentID))
        }
        discard(program)
        if program.isSteamClient { syncSteamGames() }
    }

    private func discard(_ program: ProgramRecord) {
        removeShortcut(of: program)
        try? ModKeeper.shared.clear(program)
        // Only the shortcut's own Metal cache: DXMT's folder is named after the
        // file, and another program or another Wine app may share it.
        ShaderCache.standard?.clear(shaderFolders(of: program).suffix(1))
        try? FileManager.default.removeItem(at: storage.root.appendingPathComponent("rules-\(program.id.uuidString).conf"))
        try? database?.deleteProgram(program.id)
        FrameRecorder.shared.removeAll(of: program.id)
        reload()
        // A Steam game's own settings leave Steam's rules file with it: Steam may still start it.
        if program.steamAppID != nil, program.overrides.maxFrameRate != nil || program.overrides.metalHUD != nil,
           let steam = steamClient(in: program.environmentID) {
            _ = plan(for: steam)
        }
    }

    /// DXMT's shaders by file name, then Metal's by the shortcut's bundle.
    func shaderFolders(of program: ProgramRecord) -> [URL] {
        ShaderCache.standard?.folders(executableName: program.executable.lastPathComponent,
                                      bundleID: ShortcutAppBuilder.bundleID(for: program.id)) ?? []
    }

    /// Whether its runs leave frame times: the overlay is on for it, or for the Steam that starts it.
    func writesFrameTimes(_ program: ProgramRecord) -> Bool {
        program.overrides.metalHUD == true
            || program.steamAppID != nil && steamClient(in: program.environmentID)?.overrides.metalHUD == true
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

    /// - Parameter facts: when they are known already. Reading them takes a moment for a large program.
    func plan(for program: ProgramRecord, facts: ProgramFacts? = nil) -> LaunchPlan {
        let facts = facts ?? ProgramInspector.inspect(program.executable)
        let identity = ProgramIdentity(fileName: program.executable.lastPathComponent, productName: facts.name,
                                       companyName: facts.company, version: facts.version, folder: program.executable.deletingLastPathComponent())
        var plan = LaunchPlanner.plan(for: program.executable, facts: facts, rules: compat.rules(for: identity), overrides: program.overrides)
        if noExecuteTrials.contains(program.id) { plan.noExecute = false }
        if program.overrides.arguments == nil, !program.arguments.isEmpty { plan.arguments = program.arguments }
        // The frame times (an invisible Metal HUD) belong to the Performance Overlay extension.
        if !AppExtension.performanceOverlay.isAdded { plan.metalHUD = false }
        // Rules for the programs in its folder whose code writes into the pages it runs from, in a
        // file the engine reads, so they reach the processes the program starts. Steam's file also
        // has the rules for the games it starts, by app id and for its Unreal games by name.
        let folder = program.executable.deletingLastPathComponent()
        let writableCodeRules = { [descriptor] (folder: URL) in
            descriptor.needsWritableCodeRules ? Mach9Adapter.writableCodeRules(ProgramInspector.programsWithWritableCode(in: folder)) : []
        }
        var rules = writableCodeRules(folder)
        // Executables whose Direct3D 9 failed to start with the engine's own, on this engine: by
        // name, so it also reaches the processes the program starts (retriesWithWined3d).
        rules += Mach9Adapter.wined3dRules((program.overrides.wined3dExecutables ?? [:]).filter { $0.value == descriptor.folderName }.map(\.key))
        var file = storage.root.appendingPathComponent("rules-\(program.id.uuidString).conf")
        if identity.fileName.lowercased() == "steam.exe", facts.company?.hasPrefix("Valve") == true {
            file = storage.root.appendingPathComponent("steam-rules.conf")
            let common = folder.appendingPathComponent("steamapps/common")
            rules = [compat.steamRules] + Mach9Adapter.unrealD3D11Rules(ProgramInspector.unrealGamesWithD3D11(in: common))
                + writableCodeRules(common) + rules + steamGameRules(in: program.environmentID)
        }
        // The mod loaders ExeHarbor put into a game, also while the Mod Manager is off.
        let games = program.isSteamClient ? programs.filter { $0.environmentID == program.environmentID && $0.steamAppID != nil } : [program]
        let loaderRules = games.compactMap(ModKeeper.shared.loaderRule)
        plan.logsModules = !program.isSteamClient && !loaderRules.isEmpty
        rules += loaderRules
        let text = rules.filter { !$0.isEmpty }.joined(separator: "\n")
        if text.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else {
            if (try? String(contentsOf: file, encoding: .utf8)) != text {
                try? text.write(to: file, atomically: true, encoding: .utf8)
            }
            plan.rulesFile = file
        }
        return plan
    }

    /// Through the program's own shortcut app, so the Dock and ⌘Tab show its
    /// name and icon; the environment's wineserver is started first and kept
    /// for a while after, which makes the next start faster.
    /// - Parameter requirementsTried: set on the second call, after the missing
    ///   components were installed (or failed to), so a failed install runs the
    ///   program once anyway instead of trying again forever.
    /// - Parameter address: what Steam's shortcut is opened with to start one of its games
    ///   (`steam://rungameid/…`). A Steam that runs gets it from a second steam.exe, which
    ///   ends at once: then there is no start of Steam to follow.
    func launch(_ program: ProgramRecord, diagnostic: Bool = false, requirementsTried: Bool = false, address: String? = nil) {
        if !diagnostic, program.overrides.antiCheatAccepted != true, let name = compat.antiCheat(of: program) {
            antiCheatWarning = AntiCheatWarning(program: program, antiCheat: name)
            WindowPresenter.showMainWindow()
            return
        }
        if let appID = program.steamAppID { return launchThroughSteam(program, appID: appID) }
        guard let engine else {
            errorMessage = String(localized: "The engine is not ready yet.", bundle: AppLocale.bundle)
            return
        }
        guard FileManager.default.fileExists(atPath: program.executablePath) else {
            errorMessage = String(localized: "\(program.name) is no longer at \(program.executablePath).", bundle: AppLocale.bundle)
            return
        }
        let handsOver = address != nil && (isRunning(program: program)
            || !NSRunningApplication.runningApplications(withBundleIdentifier: ShortcutAppBuilder.bundleID(for: program.id)).isEmpty)
        if !handsOver { starting.insert(program.id) }
        if !requirementsTried, baselineRunning[program.environmentID] != nil
            || !baselineTried.contains(program.environmentID)
            && store?.needsPreparing(prefix(of: program.environmentID)) == true {
            Task {
                await bringUpToBaseline(program.environmentID)
                launch(program, diagnostic: diagnostic, address: address)
            }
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
                launch(program, diagnostic: diagnostic, requirementsTried: true, address: address)
            }
            return
        }
        let plan = plan(for: program)
        let log = storage.logs.appendingPathComponent("\(program.id.uuidString).log")
        // Emptied, not removed: a program already running (Steam opens once) and what it started
        // keep writing to this file, and the Performance Overlay reads their frame times there.
        try? FileHandle(forWritingTo: log).truncate(atOffset: 0)
        do {
            guard let shortcut = try makeShortcut(for: program, plan: plan, diagnostic: diagnostic) else {
                starting.remove(program.id)
                return
            }
            try ServerKeeper(layout: engine).ensureRunning(
                prefix: prefix(of: program.environmentID), msync: plan.msync, cpuCount: plan.cpuCount,
                seconds: AppSettings.keepServerSeconds,
                log: storage.logs.appendingPathComponent("server-\(program.environmentID.uuidString).log"))
            let started = Date()
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.activates = true
            if let address { configuration.arguments = [address] }
            NSWorkspace.shared.openApplication(at: shortcut, configuration: configuration) { app, error in
                Task { @MainActor in
                    if let error {
                        Library.shared.starting.remove(program.id)
                        Library.shared.errorMessage = ErrorText.describe(error)
                        return
                    }
                    guard let app, !handsOver else {
                        Library.shared.starting.remove(program.id)
                        return
                    }
                    Library.shared.started(app.processIdentifier, program: program, at: started, log: log)
                }
            }
        } catch {
            starting.remove(program.id)
            errorMessage = ErrorText.describe(error)
        }
    }

    /// A game whose anti-cheat cannot work here, held before its first run until the user decides.
    struct AntiCheatWarning { let program: ProgramRecord, antiCheat: String }

    @discardableResult
    func acceptAntiCheat(of program: ProgramRecord) -> ProgramRecord {
        var overrides = program.overrides
        overrides.antiCheatAccepted = true
        setOverrides(overrides, for: program)
        return programs.first { $0.id == program.id } ?? program
    }

    /// The program's Mac app in ~/Applications/ExeHarbor, made when the
    /// program joins the library (so Spotlight and Launchpad find it before
    /// its first run) and given the current settings before every run.
    @discardableResult
    func makeShortcut(for program: ProgramRecord, plan: LaunchPlan? = nil, facts: ProgramFacts? = nil, diagnostic: Bool = false) throws -> URL? {
        guard let engine, let adapter, let launcherStub = Bundle.main.url(forResource: "ExeHarborLauncher", withExtension: nil) else { return nil }
        let config: String
        if let appID = program.steamAppID {
            // A Steam game's opens Steam's, made first when Steam has none yet.
            guard let steam = steamClient(in: program.environmentID),
                  let steamApp = try steam.shortcutPath.flatMap({ FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil })
                    ?? makeShortcut(for: steam) else { return nil }
            config = LaunchConfig.forwarding(to: steamApp, arguments: [SteamLibrary.runAddress(appID)])
        } else {
            var command = adapter.command(for: plan ?? self.plan(for: program, facts: facts), prefix: prefix(of: program.environmentID))
            if diagnostic {
                command.environment["WINEDEBUG"] = "err+all,warn+module,fixme-all"
                // With the debugger, whose backtrace goes in the log.
                command.environment["WINEDLLOVERRIDES"] = command.environment["WINEDLLOVERRIDES"]?.replacingOccurrences(of: ";winedbg.exe=d", with: "")
            }
            config = LaunchConfig.text(command, log: storage.logs.appendingPathComponent("\(program.id.uuidString).log"))
        }
        if let path = program.shortcutPath, FileManager.default.fileExists(atPath: path) {
            let existing = URL(fileURLWithPath: path)
            try ShortcutAppBuilder.updateConfig(config, launcher: launcherStub, loader: engine.loaderExecutable, in: existing)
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

    /// - Parameter isNew: false for one that ran before ExeHarbor opened. Its first window came before
    ///   anyone looked, and it keeps its row in the history when it has one from the last time ExeHarbor
    ///   was open (a Steam game's row is up to three minutes older than its process).
    private func started(_ pid: pid_t, program: ProgramRecord, at date: Date, log: URL, fromShortcut: Bool = false, isNew: Bool = true) {
        guard !running.contains(where: { $0.id == pid }) else { return }
        let known = isNew ? nil : (try? database?.launches(of: program.id))?.first { launch in
            launch.endedAt == nil && (-1...180).contains(date.timeIntervalSince(launch.startedAt))
                && !running.contains { $0.launchID == launch.id }
        }
        let launch = known ?? (try? database?.insert(LaunchRecord(programID: program.id, startedAt: date, logPath: log.path)))
        running.append(Running(id: pid, programID: program.id, name: program.name, environmentID: program.environmentID,
                               startedAt: launch?.startedAt ?? date, launchID: launch?.id, fromShortcut: fromShortcut))
        if launch != nil { reload() }
        if isNew { watchFirstWindow(of: pid, program: program, since: date, launchID: launch?.id) }
    }

    /// An app that turns out to be a program of the library, not started from here.
    private func follow(_ app: NSRunningApplication, isNew: Bool) {
        if let game = steamGame(of: app) {
            gameAppeared(app.processIdentifier, game: game, isNew: isNew)
        } else {
            shortcutAppeared(app.processIdentifier, bundleID: app.bundleIdentifier, launchedAt: app.launchDate, isNew: isNew)
        }
    }

    /// A program opened from its shortcut is a run like one started from here, which its launch adds
    /// itself. Not a Steam game's shortcut, which only opens Steam's, nor a second Steam, which hands
    /// the game to the first and ends.
    func shortcutAppeared(_ pid: pid_t, bundleID: String?, launchedAt: Date?, isNew: Bool = true) {
        guard let program = programs.first(where: { ShortcutAppBuilder.bundleID(for: $0.id) == bundleID }),
              program.steamAppID == nil, !starting.contains(program.id),
              !program.isSteamClient || !isRunning(program: program) else { return }
        started(pid, program: program, at: launchedAt ?? Date(), log: logFile(of: program), fromShortcut: true, isNew: isNew)
    }

    /// The first window of a launch, for its history; then the tile stops saying it starts. For a
    /// Steam game its own windows only: Steam's, of other processes of the engine, are not its.
    private func watchFirstWindow(of pid: pid_t, program: ProgramRecord, since date: Date, launchID: Int64?) {
        Task {
            let folder = program.steamAppID == nil ? storage.engines.path + "/" : nil
            let ms = await WindowWatcher.firstWindow(of: pid, orNewWindowUnder: folder, since: date)
            starting.remove(program.id)
            if let ms, let launchID { try? database?.setFirstWindow(ofLaunch: launchID, ms: ms) }
            if ms != nil, noExecuteTrials.remove(program.id) != nil, let current = programs.first(where: { $0.id == program.id }) {
                var overrides = current.overrides
                overrides.noExecute = false
                setOverrides(overrides, for: current)
            }
        }
    }

    func processEnded(_ pid: pid_t, bundleID: String?, launchedAt: Date?) {
        guard let item = running.first(where: { $0.id == pid }) else {
            if let bundleID, let launchedAt {
                shortcutRunEnded(bundleID: bundleID, launchedAt: launchedAt)
                installerEnded(bundleID: bundleID, launchedAt: launchedAt)
            }
            return
        }
        let steamGame = programs.first { $0.id == item.programID && $0.steamAppID != nil }
        // A Steam game goes on while another process of its own runs (its launcher, or the game it started).
        if let steamGame, let next = NSWorkspace.shared.runningApplications.first(where: {
            $0.processIdentifier != pid && !$0.isTerminated && self.steamGame(of: $0)?.id == steamGame.id
        }) {
            gameAppeared(next.processIdentifier, game: steamGame)
            if let launchID = item.launchID, (try? database?.launch(launchID))?.firstWindowMs == nil {
                watchFirstWindow(of: next.processIdentifier, program: steamGame, since: item.startedAt, launchID: launchID)
            }
            return
        }
        running.removeAll { $0.id == pid }
        if let programID = item.programID { starting.remove(programID) }
        // A run without no-execute that showed no window: the next start has it again.
        if let programID = item.programID, noExecuteTrials.remove(programID) != nil,
           let program = programs.first(where: { $0.id == programID }) {
            _ = try? makeShortcut(for: program)
        }
        guard let launchID = item.launchID,
              let launch = try? database?.launch(launchID), launch.endedAt == nil else { return }
        try? database?.setEnded(launch: launchID, at: Date())
        // Gone within seconds without a window: say so, instead of nothing happening. Not for a
        // Steam game, which has no diagnostics run of its own and whose launcher may end so, nor for
        // one opened from its shortcut, away from here.
        let program = programs.first { $0.id == item.programID }
        let marker = item.fromShortcut ? program.map(logMarker) : nil
        if launch.firstWindowMs == nil || item.fromShortcut, Date().timeIntervalSince(launch.startedAt) < 15, steamGame == nil {
            if let program, retriesWithoutNoExecute(program, log: launch.logPath, from: marker)
                || retriesWithWined3d(program, log: launch.logPath, from: marker) { return }
            if !item.fromShortcut {
                errorMessage = String(localized: "\(item.name) closed right after it started, without showing a window. Open it in Programs and choose Run with Diagnostics to see why.", bundle: AppLocale.bundle)
            }
        }
        if let program, steamGame == nil { retriesWithWined3dLater(program, log: launch.logPath, from: marker) }
    }

    /// A 32-bit program that crashed at once running code from memory it had not made
    /// executable (LogExplainer.showsNoExecuteCrash), as a launcher that patches code does: it
    /// runs once more with no-execute off, as Windows runs it, and keeps it off if a window shows.
    /// Once a session, and only while it has no-execute as the engine sets it.
    /// - Parameter marker: where this run's lines start in the log, its last line that has it.
    private func retriesWithoutNoExecute(_ program: ProgramRecord, log: String?, from marker: String? = nil) -> Bool {
        guard program.architecture == "x86", program.overrides.noExecute == nil, !noExecuteTried.contains(program.id),
              let text = runText(log, from: marker), LogExplainer.showsNoExecuteCrash(in: text) else { return false }
        logger.info("\(program.name, privacy: .public) crashed with no-execute on: once more with it off")
        noExecuteTried.insert(program.id)
        noExecuteTrials.insert(program.id)
        launch(program)
        return true
    }

    /// A program, or one it started, whose Direct3D 9 failed to initialize with the engine's own
    /// (LogExplainer.executablesWhereD3D9FailedToStart): the program runs once more with wined3d
    /// for those executables, and keeps it on this engine. Once a session for each. Not Steam,
    /// whose log holds its games' and which goes on running.
    private func retriesWithWined3d(_ program: ProgramRecord, log: String?, from marker: String? = nil) -> Bool {
        guard !program.isSteamClient, let text = runText(log, from: marker) else { return false }
        let known = program.overrides.wined3dExecutables ?? [:]
        let failed = LogExplainer.executablesWhereD3D9FailedToStart(in: text)
            .filter { known[$0] != descriptor.folderName && !wined3dTried.contains("\(program.id)/\($0.lowercased())") }
        guard !failed.isEmpty else { return false }
        logger.info("Direct3D 9 failed to start in \(failed, privacy: .public) of \(program.name, privacy: .public): once more with wined3d")
        wined3dTried.formUnion(failed.map { "\(program.id)/\($0.lowercased())" })
        var overrides = program.overrides
        overrides.wined3dExecutables = known.merging(failed.map { ($0, descriptor.folderName) }) { _, new in new }
        setOverrides(overrides, for: program)
        launch(programs.first { $0.id == program.id } ?? program)
        return true
    }

    /// The same after the program ended: a program it started may fail a moment later, as a game
    /// does that a launcher started with its login and then ended. Not when it runs again by then.
    private func retriesWithWined3dLater(_ program: ProgramRecord, log: String?, from marker: String? = nil) {
        Task {
            try? await Task.sleep(for: .seconds(10))
            guard !isRunning(program: program), !starting.contains(program.id),
                  let current = programs.first(where: { $0.id == program.id }) else { return }
            _ = retriesWithWined3d(current, log: log, from: marker)
        }
    }

    /// What this run wrote to the log: all of it, or from its last line that has `marker`.
    /// Bytes that are no UTF-8 (a launcher's own output) keep the rest readable.
    private func runText(_ log: String?, from marker: String?) -> String? {
        guard let data = log.flatMap({ FileManager.default.contents(atPath: $0) }) else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if let marker, let start = text.range(of: marker, options: .backwards) { text = String(text[start.lowerBound...]) }
        return text
    }

    /// Where the lines of a program's last run start in a log that goes on after the runs before:
    /// at the engine's line for its program.
    private func logMarker(_ program: ProgramRecord) -> String { "compatdb: \(program.executable.lastPathComponent) [" }

    /// A program started from its shortcut (the Dock, Spotlight, Finder), not from here, that ended
    /// before it was seen running: within seconds, the checks of a start from here; later, the one
    /// for what it started. macOS lists such a process only once the engine's Mac driver starts, so
    /// one that crashed before is seen only as it ends. Not Steam, whose shortcut a game's
    /// opens again to hand it the game, and which then ends.
    private func shortcutRunEnded(bundleID: String, launchedAt: Date) {
        guard let program = programs.first(where: { ShortcutAppBuilder.bundleID(for: $0.id) == bundleID }),
              program.steamAppID == nil, !program.isSteamClient, !starting.contains(program.id) else { return }
        SaveKeeper.shared.runEnded(program.id, from: launchedAt)
        let log = logFile(of: program).path, marker = logMarker(program)
        if Date().timeIntervalSince(launchedAt) < 15,
           retriesWithoutNoExecute(program, log: log, from: marker) || retriesWithWined3d(program, log: log, from: marker) { return }
        retriesWithWined3dLater(program, log: log, from: marker)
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

    /// Brings a running program's window forward. The window may belong to another process of the
    /// program (Steam's is its web helper's): the engine's processes from its folder count too.
    func show(_ item: Running) {
        let owners = WindowWatcher.windowOwners()
        let program = programs.first { $0.id == item.programID }
        let candidates = [item.id] + (program.map(processes) ?? []).filter { $0 != item.id }
        // Steam closed to its icon has no window to bring forward; asked by its address, the running one opens it.
        if let steam = programs.first(where: { $0.id == item.programID && $0.isSteamClient }), !candidates.contains(where: owners.onScreen.contains) {
            return launch(steam, address: SteamLibrary.windowAddress)
        }
        let pid = candidates.first(where: owners.onScreen.contains) ?? candidates.first(where: owners.elsewhere.contains) ?? item.id
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.unhide()
        // Only the app in front can pass that on, and the menu bar panel is clicked while another one is.
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        DispatchQueue.main.async {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: .activateAllWindows)
        }
    }

    /// The engine's processes whose program is in this program's folder.
    private func processes(of program: ProgramRecord) -> [pid_t] {
        let own = SteamLibrary.gameFolder(of: program.executable) ?? program.executable.deletingLastPathComponent()
        let folder = Mach9Adapter.windowsPath(own, prefix: prefix(of: program.environmentID)).lowercased() + "\\"
        return NSWorkspace.shared.runningApplications.filter { app in
            PerformanceOverlay.isEngineProcess(app) && ProcessArguments.of(app.processIdentifier)?.first?.lowercased().hasPrefix(folder) == true
        }.map(\.processIdentifier)
    }

    /// Whether anything of a program runs or is about to, however it was started.
    func hasProcesses(_ program: ProgramRecord) -> Bool {
        isRunning(program: program) || starting.contains(program.id) || !processes(of: program).isEmpty
    }

    /// Seconds from the start of this run to its first window, once it showed one.
    func secondsToWindow(of item: Running) -> Double? {
        item.launchID.flatMap { try? database?.launch($0) }?.firstWindowMs.map { Double($0) / 1000 }
    }

    /// A program's log and what it says went wrong.
    struct ProgramLog {
        let text: String
        let findings: [LogFinding]

        /// Without the Performance Overlay's frame times, a line a second, and the modules listed for a mod loader.
        init(file: URL) {
            let whole = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            text = whole.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.contains(FrameLog.marker) && !$0.contains(":trace:loaddll:") }.joined(separator: "\n")
            findings = LogExplainer.findings(in: text)
        }
    }

    /// Off the main thread: a game's log can be tens of MB, which takes seconds.
    func log(of program: ProgramRecord) async -> ProgramLog {
        let file = logFile(of: program)
        return await Task.detached { ProgramLog(file: file) }.value
    }

    // MARK: - Steam games

    /// The Steam client of an environment, which starts its games.
    func steamClient(in environmentID: UUID) -> ProgramRecord? {
        programs.first { $0.environmentID == environmentID && $0.isSteamClient }
    }

    /// Where a program's output goes: a Steam game's goes to Steam's, which started it.
    func logFile(of program: ProgramRecord) -> URL {
        let owner = program.steamAppID == nil ? program : steamClient(in: program.environmentID) ?? program
        return storage.logs.appendingPathComponent("\(owner.id.uuidString).log")
    }

    /// Steam's shortcut opened with the game's address: a Steam that does not run starts as
    /// itself and then the game, one that runs starts the game. The game's own process is
    /// followed from when it shows (appsChanged).
    private func launchThroughSteam(_ game: ProgramRecord, appID: Int) {
        guard engine != nil, let steam = steamClient(in: game.environmentID) else {
            errorMessage = engine == nil ? String(localized: "The engine is not ready yet.", bundle: AppLocale.bundle)
                : String(localized: "Steam is no longer in the library. Add it again to start \(game.name).", bundle: AppLocale.bundle)
            return
        }
        launch(steam, address: SteamLibrary.runAddress(appID))
        guard !isRunning(program: game) else { return }
        let asked = Date()
        steamStarts[game.id] = asked
        starting.insert(game.id)
        // Steam may update the game first or ask something: after three minutes the tile no longer says it starts.
        Task {
            try? await Task.sleep(for: .seconds(180))
            guard steamStarts[game.id] == asked else { return }
            steamStarts[game.id] = nil
            starting.remove(game.id)
        }
    }

    private func appsChanged() {
        let apps = NSWorkspace.shared.runningApplications
        let fresh = apps.filter { !knownApps.contains($0.processIdentifier) }
        knownApps = Set(apps.map(\.processIdentifier))
        for app in fresh { follow(app, isNew: true) }
    }

    /// The Steam game in the library whose folder holds the program an app of the engine runs.
    private func steamGame(of app: NSRunningApplication) -> ProgramRecord? {
        guard programs.contains(where: { $0.steamAppID != nil }), PerformanceOverlay.isEngineProcess(app),
              let image = ProcessArguments.of(app.processIdentifier)?.first else { return nil }
        return programs.first { game in
            guard game.steamAppID != nil, let folder = SteamLibrary.gameFolder(of: game.executable),
                  let path = Mach9Adapter.macPath(image, prefix: prefix(of: game.environmentID)) else { return false }
            return path.standardizedFileURL.path.lowercased().hasPrefix(folder.standardizedFileURL.path.lowercased() + "/")
        }
    }

    /// One run a game, however it was started (here, in Steam, from its shortcut), followed in its
    /// newest process: a game's launcher may start the game and end before it, or wait for it.
    private func gameAppeared(_ pid: pid_t, game: ProgramRecord, isNew: Bool = true) {
        if let index = running.firstIndex(where: { $0.programID == game.id }) {
            let item = running[index]
            running[index] = Running(id: pid, programID: item.programID, name: item.name, environmentID: item.environmentID,
                                     startedAt: item.startedAt, launchID: item.launchID)
            return
        }
        started(pid, program: game, at: steamStarts.removeValue(forKey: game.id) ?? ProcessArguments.startDate(of: pid) ?? Date(),
                log: logFile(of: game), isNew: isNew)
    }

    /// Each Steam game's own frame rate limit and Performance Overlay, for Steam's rules file.
    private func steamGameRules(in environmentID: UUID) -> [String] {
        programs.compactMap { game in
            guard game.environmentID == environmentID, let appID = game.steamAppID else { return nil }
            let frameLog = game.overrides.metalHUD == true && AppExtension.performanceOverlay.isAdded
            let driver = descriptor.hasMullion ? game.overrides.direct3D12Driver : nil
            guard game.overrides.maxFrameRate != nil || driver != nil || frameLog else { return nil }
            return Mach9Adapter.steamGameRule(appID: appID, product: (try? PEFile(url: game.executable))?.versionStrings["ProductName"],
                                              direct3D12Driver: driver,
                                              maxFrameRate: game.overrides.maxFrameRate, frameLog: frameLog)
        }
    }

    private struct SteamClientFolder: Sendable {
        let environmentID: UUID
        let steam: URL
        let prefix: URL
    }

    private struct SteamScan: Sendable {
        struct NewGame: Sendable {
            let environmentID: UUID
            let game: SteamLibrary.Game
            let executable: URL
            let facts: ProgramFacts
        }
        /// `AppSettings.steamGameKey` of every game with a manifest: one without is uninstalled.
        var listed: Set<String> = []
        /// The `steamapps` folders, whose manifests change when Steam installs or uninstalls.
        var folders: [URL] = []
        var new: [NewGame] = []
    }

    /// The games of each Steam client in the library as programs of their own: added once Steam
    /// has installed one, gone once Steam uninstalled it or Steam left the library. One removed
    /// from the library stays out until Steam uninstalls it. When the engine is ready, a Steam
    /// client joins or leaves, and a folder of Steam's libraries changes.
    func syncSteamGames() {
        guard engine != nil else { return }
        guard !steamSyncing else {
            steamSyncAgain = true
            return
        }
        steamSyncing = true
        let clients = programs.filter(\.isSteamClient).map {
            SteamClientFolder(environmentID: $0.environmentID, steam: $0.executable, prefix: prefix(of: $0.environmentID))
        }
        let known = Set(programs.compactMap { p in p.steamAppID.map { AppSettings.steamGameKey($0, in: p.environmentID) } })
            .union(AppSettings.hiddenSteamGames)
        let paths = Set(programs.map(\.executablePath))
        let modules = engineModules
        Task {
            let scan = await Task.detached { Self.scanSteam(clients, known: known, paths: paths, engineModules: modules) }.value
            applySteamScan(scan)
            steamSyncing = false
            if steamSyncAgain {
                steamSyncAgain = false
                syncSteamGames()
            }
        }
    }

    /// Off the main thread: the manifests, then the folder and the program of each new game.
    private nonisolated static func scanSteam(_ clients: [SteamClientFolder], known: Set<String>, paths: Set<String>,
                                              engineModules: Set<String>) -> SteamScan {
        var scan = SteamScan()
        for client in clients {
            scan.folders += SteamLibrary.libraryFolders(steam: client.steam, prefix: client.prefix).map { $0.appendingPathComponent("steamapps") }
            for id in SteamLibrary.appIDsWithManifest(steam: client.steam, prefix: client.prefix) {
                scan.listed.insert(AppSettings.steamGameKey(id, in: client.environmentID))
            }
            for game in SteamLibrary.games(steam: client.steam, prefix: client.prefix) {
                let key = AppSettings.steamGameKey(game.appID, in: client.environmentID)
                guard !known.contains(key), let executable = SteamLibrary.mainExecutable(in: game.folder),
                      !paths.contains(executable.path) else { continue }
                scan.new.append(.init(environmentID: client.environmentID, game: game, executable: executable,
                                      facts: ProgramInspector.inspect(executable, engineModules: engineModules)))
            }
        }
        return scan
    }

    private func applySteamScan(_ scan: SteamScan) {
        for game in programs {
            guard let appID = game.steamAppID, !scan.listed.contains(AppSettings.steamGameKey(appID, in: game.environmentID)) else { continue }
            discard(game)
        }
        // Uninstalled, a hidden game is hidden no more: installed again, it comes back.
        let hidden = AppSettings.hiddenSteamGames.intersection(scan.listed)
        if hidden != AppSettings.hiddenSteamGames { AppSettings.hiddenSteamGames = hidden }
        for item in scan.new where !hidden.contains(AppSettings.steamGameKey(item.game.appID, in: item.environmentID)) {
            guard let environment = environments.first(where: { $0.id == item.environmentID }) else { continue }
            add(item.executable, facts: item.facts, environment: environment, name: item.game.name, steamAppID: item.game.appID)
        }
        if Set(scan.folders) != Set(steamWatcher?.folders ?? []) {
            steamWatcher = scan.folders.isEmpty ? nil : FolderWatcher(folders: scan.folders) { Library.shared.syncSteamGames() }
        }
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
