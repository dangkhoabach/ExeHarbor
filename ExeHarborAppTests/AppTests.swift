import ExeHarborCore
import Foundation
import Testing
@testable import ExeHarbor

@Suite("App")
@MainActor
struct AppTests {
    /// For this process only: the app's own setting is the user's.
    private func use(_ language: String) {
        UserDefaults.standard.setVolatileDomain(["languagePreference": language], forName: UserDefaults.argumentDomain)
    }

    init() { use("en") }

    @Test func aboutReadsVersionAndReleaseDate() {
        let info = AboutInfo(info: ["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "1.0.0", "AppReleaseDate": "2026-11-28"])
        #expect(info.versionText == "1.0.0")
        #expect(info.releaseDate?.year == 2026)
        #expect(AboutInfo(info: ["CFBundleShortVersionString": "1.0", "CFBundleVersion": "7"]).versionText == "1.0 (7)")
    }

    @Test func errorsReadInVietnamese() throws {
        use("vi")
        #expect(ErrorText.describe(EngineInstaller.Failure.notAppleSilicon) == "Engine chỉ chạy trên máy Mac dùng Apple silicon.")
        let space = ErrorText.describe(EngineInstaller.Failure.notEnoughSpace(needed: 2_000_000_000, available: 1_000_000_000))
        #expect(space.hasPrefix("Engine và môi trường Windows đầu tiên cần 2"))
        #expect(ErrorText.describe(ComponentInstaller.Failure.installerFailed("VC++", 5)) == "VC++ không cài được (mã 5).")
        #expect(ErrorText.describe(URLError(.notConnectedToInternet)).hasPrefix("Máy Mac chưa kết nối internet"))
        use("en")
        #expect(ErrorText.describe(Downloader.Failure.http(404)) == "The server answered 404.")
    }

    @Test func acceptsWindowsFilesOnly() {
        #expect(SupportedFiles.accepts(URL(fileURLWithPath: "/x/Setup.EXE")))
        #expect(SupportedFiles.accepts(URL(fileURLWithPath: "/x/tool.msi")))
        #expect(!SupportedFiles.accepts(URL(fileURLWithPath: "/x/readme.txt")))
    }

    @Test func theBundleCarriesItsResources() throws {
        let rules = try #require(Bundle.main.url(forResource: "compat-rules", withExtension: "json"))
        #expect(try !CompatDatabase(json: Data(contentsOf: rules)).rules.isEmpty)
        let launcher = try #require(Bundle.main.url(forResource: "ExeHarborLauncher", withExtension: nil))
        #expect(FileManager.default.isExecutableFile(atPath: launcher.path))
    }

    @Test func theTestsLeaveTheRealLibraryAlone() {
        #expect(Library.shared.storage != .standard && Library.shared.programs.isEmpty)
        #expect(Library.shared.database != nil)
    }

    @Test func newEnvironmentDefaults() {
        let options = AppSettings.newEnvironmentOptions()
        #expect(options.commandIsControl)
        #expect(!options.retina)
    }

    @Test func everyStringHasAVietnameseTranslation() throws {
        let catalog = try #require(Bundle.main.path(forResource: "vi", ofType: "lproj").flatMap(Bundle.init(path:)))
        for key in ["Loading", "Open Another Copy", "Show", "In the harbor", "Something wrong?", "Programs", "Run", "Download the Engine", "Environments", "Open Windows Program…", "Import from Whisky…", "Stays behind"] {
            #expect(catalog.localizedString(forKey: key, value: "MISSING", table: nil) != "MISSING", "\(key)")
        }
    }

    @Test func overlayGoesWithTheProgramsWhoseOverlayIsOn() {
        let steam = "C:\\Program Files (x86)\\Steam"
        // A Steam game is in Steam's folder and inherits its frame times.
        #expect(PerformanceOverlay.isInFolder(image: "C:\\Program Files (x86)\\Steam\\steamapps\\common\\GTAV\\GTA5.exe", folder: steam))
        // Steam's web helper does not: the engine takes the HUD off it.
        #expect(!PerformanceOverlay.isInFolder(image: "C:\\Program Files (x86)\\Steam\\bin\\cef\\cef.win64\\steamwebhelper.exe", folder: steam))
        #expect(!PerformanceOverlay.isInFolder(image: "C:\\Program Files\\Notepad++\\notepad++.exe", folder: steam))
        #expect(!PerformanceOverlay.isInFolder(image: "C:\\Program Files (x86)\\SteamTools\\x.exe", folder: steam))
    }

    @Test func panelSitsInTheCornerItWasPut() {
        // A 1000×600 window at (100, 50) with a title bar, on a main display 1200 points high.
        let window = CGRect(x: 100, y: 50, width: 1000, height: 600), size = CGSize(width: 400, height: 30)
        let topRight = PerformanceOverlay.frame(of: size, at: .topRight, in: window, titleBar: 28, mainHeight: 1200)
        #expect(topRight == NSRect(x: 1100 - 12 - 400, y: 1200 - (50 + 28 + 12) - 30, width: 400, height: 30))
        let bottomLeft = PerformanceOverlay.frame(of: size, at: .bottomLeft, in: window, titleBar: 0, mainHeight: 1200)
        #expect(bottomLeft == NSRect(x: 112, y: 1200 - (650 - 12), width: 400, height: 30))
    }

    private func program(_ name: String, graphics: String = "", ran: TimeInterval? = nil, added: TimeInterval = 0, steam: Int? = nil) -> ProgramRecord {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        return ProgramRecord(environmentID: UUID(), name: name, executablePath: "/x/\(name).exe", version: "1.2", architecture: "x64", graphics: graphics,
                             addedAt: start.addingTimeInterval(added), lastLaunchedAt: ran.map(start.addingTimeInterval), steamAppID: steam)
    }

    @Test func programsSortByLastUseNameAndKind() {
        let all = [program("beta", ran: 10), program("Alpha", graphics: "direct3D11", ran: 30), program("gamma", added: 20), program("Delta", ran: 5, steam: 7)]
        #expect(ProgramOrder.recent.groups(all).map { $0.programs.map(\.name) } == [["Alpha", "gamma", "beta", "Delta"]])
        #expect(ProgramOrder.name.groups(all).map { $0.programs.map(\.name) } == [["Alpha", "beta", "Delta", "gamma"]])
        #expect(ProgramOrder.kind.groups(all).map { $0.programs.map(\.name) } == [["Alpha", "Delta"], ["beta", "gamma"]])
        // No empty group.
        #expect(ProgramOrder.kind.groups([all[0]]).count == 1)
    }

    @Test func aCardNamesTheGraphicsOnlyWhenTheFileNamesOne() {
        let en = Locale(identifier: "en"), now = Date(timeIntervalSince1970: 1_790_000_000)
        #expect(program("a", graphics: "direct3D11", ran: 0).summary(at: now, locale: en) == "Direct3D 11 · today")
        #expect(program("a", graphics: "direct3D11,direct3D12", ran: 0).summary(at: now, locale: en) == "1.2 · x64 · today")
        #expect(program("a").summary(at: now, locale: en) == "1.2 · x64")
    }

    @Test func lastRunCountsCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_790_035_200)   // 00:00 of a day
        func text(_ hoursAgo: Double, _ locale: String = "en") -> String {
            LastRun.text(now.addingTimeInterval(-hoursAgo * 3600 + 7200), now: now.addingTimeInterval(7200), locale: Locale(identifier: locale), calendar: calendar)
        }
        #expect(text(1) == "today")
        #expect(text(3) == "yesterday")   // three hours before 02:00
        #expect(text(3, "vi") == "hôm qua")
        #expect(text(24 * 3) == "3 days ago")
        #expect(text(24 * 8) == "last week")
        #expect(text(24 * 33) == "last month")
        #expect(text(24 * 400) == "last year")
    }

    @Test func runningTimeIsInWholeMinutes() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(RunningTime.duration(since: start, now: start.addingTimeInterval(59)) == .seconds(0))
        #expect(RunningTime.duration(since: start, now: start.addingTimeInterval(72 * 60 + 30)) == .seconds(72 * 60))
        #expect(RunningTime.duration(since: start, now: start.addingTimeInterval(-5)) == .seconds(0))
    }

    @Test func choosingAPageInTheSidebarLeavesTheProgramsPage() {
        let navigation = AppNavigationState.shared
        defer { navigation.sidebarSelection = nil }
        for section in [SidebarSection.performance, .programs, .programs] {
            navigation.programPath = [.program(UUID())]
            navigation.sidebarSelection = section
            #expect(navigation.programPath.isEmpty)
        }
    }

    @Test func theMainButtonShowsAProgramThatRuns() {
        #expect(ProgramAction(isRunning: false, isStarting: false) == .run)
        #expect(ProgramAction(isRunning: false, isStarting: true) == .run)
        #expect(ProgramAction(isRunning: true, isStarting: true) == .run)   // no window yet
        #expect(ProgramAction(isRunning: true, isStarting: false) == .show)
        #expect(ProgramAction.run.title == "Run" && ProgramAction.show.title == "Show")
    }

    @Test func openingTheFileOfARunningProgramShowsIt() {
        let tool = program("Tool"), other = program("Other")
        func copy(_ pid: pid_t, _ program: ProgramRecord) -> Library.Running {
            .init(id: pid, programID: program.id, name: program.name, environmentID: program.environmentID, startedAt: Date(timeIntervalSince1970: 0), launchID: nil)
        }
        let running = [copy(7, tool), copy(8, other), copy(9, tool)]
        #expect(Library.opening("/x/Tool.exe", programs: [tool, other], running: []) == .run(tool))
        #expect(Library.opening("/x/Tool.exe", programs: [tool, other], running: [running[1]]) == .run(tool))
        #expect(Library.opening("/x/Tool.exe", programs: [tool, other], running: running) == .show(running[2]))   // the copy started last
        #expect(Library.opening("/x/New.exe", programs: [tool, other], running: running) == .inspect)
    }

    /// The library of the tests, empty again afterwards.
    private func withPrograms(_ programs: [ProgramRecord], _ body: (Library, AppDatabase) throws -> Void) throws {
        let library = Library.shared, database = try #require(library.database)
        let environment = EnvironmentRecord(name: "Default", engine: "e", isDefault: true)
        try database.save(environment)
        for var program in programs {
            program.environmentID = environment.id
            try database.save(program)
        }
        library.reload()
        defer {
            try? database.deleteEnvironment(environment.id)
            library.reload()
        }
        try body(library, database)
    }

    @Test func aProgramOpenedFromItsShortcutIsRunning() throws {
        let tool = program("Tool"), game = program("Game", steam: 7), id = { ShortcutAppBuilder.bundleID(for: $0) }
        let steam = ProgramRecord(environmentID: UUID(), name: "Steam", executablePath: "/x/Steam/steam.exe", company: "Valve Corporation")
        try withPrograms([tool, game, steam]) { library, database throws in
            let opened = Date().addingTimeInterval(-60)
            library.shortcutAppeared(900_001, bundleID: id(tool.id), launchedAt: opened)
            library.shortcutAppeared(900_001, bundleID: id(tool.id), launchedAt: opened)   // the same one
            library.shortcutAppeared(900_002, bundleID: id(game.id), launchedAt: opened)   // only opens Steam's
            library.shortcutAppeared(900_003, bundleID: id(steam.id), launchedAt: opened)
            library.shortcutAppeared(900_004, bundleID: id(steam.id), launchedAt: opened)   // hands over to the first
            library.shortcutAppeared(900_005, bundleID: "com.example.other", launchedAt: opened)
            library.shortcutAppeared(900_006, bundleID: nil, launchedAt: nil)
            #expect(library.running.map(\.id) == [900_001, 900_003] && library.isRunning(program: tool))
            #expect(try database.launchCount(of: tool.id) == 1)
            for pid in [900_001, 900_003] as [pid_t] { library.processEnded(pid, bundleID: nil, launchedAt: nil) }
            #expect(library.running.isEmpty && library.errorMessage == nil)
            #expect(try database.launches(of: tool.id).first?.endedAt != nil)
        }
    }

    @Test func aProgramThatRanBeforeTheAppOpenedKeepsItsRow() throws {
        let tool = program("Tool"), id = ShortcutAppBuilder.bundleID(for: tool.id)
        try withPrograms([tool]) { library, database throws in
            let asked = Date().addingTimeInterval(-600)
            let launch = try database.insert(LaunchRecord(programID: tool.id, startedAt: asked))
            library.shortcutAppeared(900_011, bundleID: id, launchedAt: asked.addingTimeInterval(2), isNew: false)
            library.shortcutAppeared(900_012, bundleID: id, launchedAt: asked.addingTimeInterval(300), isNew: false)   // a later start of its own
            #expect(library.running.first?.launchID == launch.id)
            #expect(try database.launchCount(of: tool.id) == 2)
            for pid in [900_011, 900_012] as [pid_t] { library.processEnded(pid, bundleID: nil, launchedAt: nil) }
            #expect(library.running.isEmpty)
        }
    }

    @Test func aSecondCopyIsOfferedForProgramsThatCanRunTwice() {
        #expect(program("Tool").opensMoreThanOnce)
        #expect(!program("Game", steam: 7).opensMoreThanOnce)
        #expect(!ProgramRecord(environmentID: UUID(), name: "Steam", executablePath: "/x/Steam/steam.exe", company: "Valve Corporation").opensMoreThanOnce)
    }

    @Test func aProgramsLogIsReadWithoutFrameTimesAndExplained() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(Library.ProgramLog(file: file).text.isEmpty)   // not run yet: an empty log, not one still being read
        try "one\n\(FrameLog.marker) 60\n0264:fixme:powershell:wmain stub.\n".write(to: file, atomically: true, encoding: .utf8)
        let log = Library.ProgramLog(file: file)
        #expect(log.text == "one\n0264:fixme:powershell:wmain stub.\n")
        #expect(log.findings == [.usesPowerShell])
    }

    // MARK: - Frame rate

    private func recorder() throws -> (FrameRecorder, AppDatabase, ProgramRecord, StorageLayout) {
        let storage = StorageLayout(root: FileManager.default.temporaryDirectory.appendingPathComponent("sessions-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: storage.logs, withIntermediateDirectories: true)
        let database = try AppDatabase()
        let environment = EnvironmentRecord(name: "Default", engine: "e", isDefault: true)
        try database.save(environment)
        let game = ProgramRecord(environmentID: environment.id, name: "Game", executablePath: "/x/Game.exe")
        try database.save(game)
        return (FrameRecorder(database: database, storage: storage), database, game, storage)
    }

    /// `seconds` lines of the HUD, each with 50 frames of 20 ms, from `second` on.
    private func write(_ seconds: Int, from second: Int = 0, pid: Int = 7, to log: URL) throws {
        if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        for s in second..<(second + seconds) {
            try handle.write(contentsOf: Data(("2026-12-24 10:\(String(format: "%02d:%02d", s / 60, s % 60)).000 wine[\(pid):9] \(FrameLog.marker)\(s * 50),1.00,2.00,"
                + String(repeating: "20.00,3.00,", count: 50) + "\n").utf8))
        }
    }

    @Test func aSessionIsKeptFromStartToEnd() async throws {
        let (recorder, database, game, storage) = try recorder()
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let log = storage.logs.appendingPathComponent("game.log"), start = Date(timeIntervalSince1970: 1_790_000_000)
        try write(1, to: log)   // from before this run
        func source(_ launch: Int64, pid: pid_t) -> FrameRecorder.Source { .init(launchID: launch, programID: game.id, pid: pid, log: log, maxFrameRate: 60) }
        let launch = try #require(try database.insert(LaunchRecord(programID: game.id, startedAt: start)).id)
        let window = { (_: pid_t) in FrameRecorder.Window(width: 1280, height: 720, displayHz: 120) }
        recorder.update([source(launch, pid: 7)], at: start, window: window)
        for second in 0..<8 {
            try write(1, from: second, to: log)
            recorder.update([source(launch, pid: 7)], at: start.addingTimeInterval(Double(second + 1)), window: window)
        }
        #expect(recorder.rates == [7: 50] && recorder.reads(7))
        // Its launcher gives way to the game: the same run in another process. What the first wrote last still counts.
        try write(1, from: 8, to: log)
        recorder.update([source(launch, pid: 8)], at: start.addingTimeInterval(9), window: window)
        try write(6, from: 9, pid: 8, to: log)
        recorder.update([], at: start.addingTimeInterval(16), window: window)
        await recorder.storing?.value
        let session = try #require(try database.frameSessions(of: game.id).first)
        #expect(session.frameCount == 15 * 50 && session.averageFPS == 50 && session.onePercentLow == nil)
        #expect(session.launchID == launch && session.windowWidth == 1280 && session.displayHz == 120 && session.maxFrameRate == 60)
        #expect(session.endedAt.timeIntervalSince(session.startedAt) == 15)
        #expect(try await recorder.timeline(of: session).intervals.count == 750)
        #expect(recorder.revision == 1 && recorder.rates.isEmpty)
        // Nine seconds, or a run that draws nothing, leave nothing.
        recorder.update([source(launch, pid: 9)], at: start, window: window)
        try write(9, from: 20, pid: 9, to: log)
        recorder.update([], at: start.addingTimeInterval(9), window: window)
        await recorder.storing?.value
        #expect(try database.frameSessions(of: game.id).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.frameSessions(of: game.id).path).count == 1)
    }

    @Test func theOldestUnpinnedSessionGoesFirst() async throws {
        let (recorder, database, game, storage) = try recorder()
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let log = storage.logs.appendingPathComponent("game.log"), start = Date(timeIntervalSince1970: 1_790_000_000)
        try write(0, to: log)
        for run in 0..<(FrameRecorder.kept + 2) {
            let launch = try #require(try database.insert(LaunchRecord(programID: game.id)).id)
            let at = start.addingTimeInterval(Double(run) * 100)
            recorder.update([.init(launchID: launch, programID: game.id, pid: 7, log: log)], at: at, window: { _ in nil })
            try write(12, from: run * 20, to: log)
            recorder.update([], at: at.addingTimeInterval(12), window: { _ in nil })
            await recorder.storing?.value
            if run == 0 {
                var first = try #require(try database.frameSessions(of: game.id).first)
                first.isPinned = true
                recorder.save(first)
            }
        }
        let sessions = try database.frameSessions(of: game.id)
        #expect(sessions.count == FrameRecorder.kept + 1 && sessions.last?.isPinned == true)
        #expect(sessions.dropLast().last?.startedAt == start.addingTimeInterval(212))   // the second run went, the third stayed
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.frameSessions(of: game.id).path).count == sessions.count)
    }

    private func session(_ milliseconds: Float, frames: Int = 1000) throws -> FrameSessionRecord {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        return FrameSessionRecord(programID: UUID(), launchID: nil, startedAt: start, endedAt: start.addingTimeInterval(65),
                                  statistics: try #require(FrameStatistics(intervals: [Float](repeating: milliseconds, count: frames))),
                                  engine: "e", graphics: "direct3D11", maxFrameRate: 60, windowWidth: 1280, windowHeight: 720, displayHz: 120)
    }

    @Test func theFrameRateCardSaysHowToTurnItOn() throws {
        #expect(FrameRateCardState.of(isAdded: false, isOn: false, sessions: []) == .addExtension)
        #expect(FrameRateCardState.of(isAdded: false, isOn: true, sessions: []) == .addExtension)
        #expect(FrameRateCardState.of(isAdded: true, isOn: false, sessions: []) == .turnOn)
        #expect(FrameRateCardState.of(isAdded: true, isOn: true, sessions: []) == .play)
        // What was kept stays in sight when it is turned off again.
        let kept = try session(10)
        #expect(FrameRateCardState.of(isAdded: false, isOn: false, sessions: [kept]) == .latest(kept))
    }

    @Test func comparingTwoSessionsGivesTheirDifference() throws {
        let en = Locale(identifier: "en"), a = try session(20), b = try session(16)
        let figures = FrameFigure.all(a, nil, b, nil, en)
        #expect(figures[0].first == "50.0 fps" && figures[0].second == "62.5 fps" && figures[0].difference == "+25%")
        #expect(figures[1].difference == "+25%")
        #expect(figures[2].first == "–" && figures[2].second == nil && figures[2].difference == nil)   // too few frames
        #expect(figures[3].first == "20.0 ms" && figures[3].difference == "-20%")
        #expect(FrameFigure.all(a, nil, a, nil, en)[0].difference == "0%")
        #expect(FrameFigure.all(a, nil, nil, nil, Locale(identifier: "vi"))[0].first == "50,0 fps")
        #expect(FrameFigure.conditions(a, en).hasSuffix("1 min, 5 sec · 1280×720 · 120 Hz · limit 60 fps · Direct3D 11"))
    }

    @Test func oneHitchDoesNotFlattenTheChart() {
        let steady = FrameTimeline.Column(fastest: 10, slowest: 20, average: 16)
        var columns = [FrameTimeline.Column?](repeating: steady, count: 200)
        columns[50] = .init(fastest: 10, slowest: 900, average: 120)
        columns[51] = nil
        #expect(abs(FrameTimesChart.top([columns]) - 23) < 0.01)
        #expect(FrameTimesChart.top([[nil]]) == 1)
    }

    /// A library of one environment with a game in it, and what keeps its saves.
    private func keeper(isRunning: @escaping (ProgramRecord) -> Bool = { _ in false }) throws -> (SaveKeeper, AppDatabase, ProgramRecord, root: URL, prefix: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("saves-\(UUID().uuidString)"), prefix = root.appendingPathComponent("prefix")
        let folder = prefix.appendingPathComponent("drive_c/Games/Game")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try AppDatabase(), environment = EnvironmentRecord(name: "Default", engine: "e", isDefault: true)
        try database.save(environment)
        let game = ProgramRecord(environmentID: environment.id, name: "Game", executablePath: folder.appendingPathComponent("Game.exe").path, graphics: "direct3D11")
        try database.save(game)
        let keeper = SaveKeeper(database: database, store: { SaveBackupStore(root: root.appendingPathComponent("backups"), app: "1.0") },
                                prefix: { _ in prefix }, isRunning: isRunning)
        return (keeper, database, game, root, prefix)
    }

    private func save(_ text: String, in folder: String, _ prefix: URL) throws {
        let url = prefix.appendingPathComponent("drive_c/\(folder)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url.appendingPathComponent("1.sav"))
    }

    @Test func savesAreOfferedOnlyForGames() {
        func program(_ graphics: String, steam: Int? = nil, file: String = "a.exe", company: String? = nil) -> ProgramRecord {
            ProgramRecord(environmentID: UUID(), name: "a", executablePath: "/x/\(file)", company: company, graphics: graphics, steamAppID: steam)
        }
        #expect(program("direct3D11").isGame && program("", steam: 42).isGame)
        #expect(!program("").isGame && !program("direct2D").isGame)
        #expect(!program("direct3D11", file: "steam.exe", company: "Valve Corporation").isGame)
    }

    @Test func aRunNamesItsFoldersAndIsBackedUpWhenAskedTo() async throws {
        var (keeper, database, game, root, prefix) = try keeper()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date()
        try save("one", in: "users/me/AppData/Local/Game", prefix)
        try save("cache", in: "Games/Game/data", prefix)
        await keeper.look(game, steam: nil, from: start, to: Date())
        #expect(keeper.locations(of: game).map(\.isOn) == [false, true])   // the game's own folder waits for the user
        #expect(keeper.locations(of: game).map(\.root) == [.game, .local])
        #expect(await keeper.backups(of: game).isEmpty)   // off until it is turned on
        game.overrides.backsUpSaves = true
        try database.save(game)
        await keeper.look(game, steam: nil, from: start, to: Date())
        await keeper.look(game, steam: nil, from: start, to: Date())
        let backups = await keeper.backups(of: game)
        #expect(backups.map(\.info.kind) == [.automatic] && backups.first?.bytes == 3)
    }

    @Test func aGameInDocumentsIsNotLookedThroughUnasked() {
        let home = FileManager.default.homeDirectoryForCurrentUser, prefix = URL(fileURLWithPath: "/x/prefix")
        func searched(_ path: String) -> String? {
            SaveKeeper.searchedFolder(of: ProgramRecord(environmentID: UUID(), name: "Game", executablePath: home.path + path, graphics: "direct3D11"), prefix: prefix)?.path
        }
        for folder in ["Documents", "Downloads", "Desktop"] { #expect(searched("/\(folder)/Game/Game.exe") == nil) }
        #expect(searched("/Games/Game/Game.exe") == home.path + "/Games/Game")
    }

    @Test func restoreIsRefusedWhileTheGameRuns() async throws {
        var runs = false
        let (keeper, _, game, root, prefix) = try keeper { _ in runs }
        defer { try? FileManager.default.removeItem(at: root) }
        try save("one", in: "users/me/AppData/Local/Game", prefix)
        try keeper.add(prefix.appendingPathComponent("drive_c/users/me/AppData/Local/Game"), to: game)
        let backup = try #require(try await keeper.backUp(game))
        try save("two", in: "users/me/AppData/Local/Game", prefix)
        let file = prefix.appendingPathComponent("drive_c/users/me/AppData/Local/Game/1.sav")
        runs = true
        await #expect(throws: SaveKeeper.Failure.running("Game")) { try await keeper.restore(backup, of: game) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "two")
        runs = false
        try await keeper.restore(backup, of: game)
        #expect(try String(contentsOf: file, encoding: .utf8) == "one")
        #expect(await keeper.backups(of: game).map(\.info.kind).contains(.beforeRestore))
    }

    @Test func deletingAnEnvironmentAsksAboutItsSaves() throws {
        let (keeper, _, game, root, prefix) = try keeper()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(keeper.gamesWithSaves(in: game.environmentID, of: [game]).isEmpty)
        // A folder of the Mac's stays without the environment.
        try keeper.add(root.appendingPathComponent("elsewhere"), to: game)
        #expect(keeper.gamesWithSaves(in: game.environmentID, of: [game]).isEmpty)
        try keeper.add(prefix.appendingPathComponent("drive_c/users/me/Saved Games/Game"), to: game)
        #expect(keeper.gamesWithSaves(in: game.environmentID, of: [game]).map(\.id) == [game.id])
        #expect(keeper.gamesWithSaves(in: UUID(), of: [game]).isEmpty)
    }

    @Test func aFolderThatHoldsMoreThanTheGameIsRefused() throws {
        let (keeper, _, game, root, prefix) = try keeper()
        defer { try? FileManager.default.removeItem(at: root) }
        try save("one", in: "users/me/AppData/Local/Game", prefix)
        let home = FileManager.default.homeDirectoryForCurrentUser
        for folder in [prefix, prefix.appendingPathComponent("drive_c"), prefix.appendingPathComponent("drive_c/users/me/AppData"),
                       home, home.appendingPathComponent("Documents"), URL(fileURLWithPath: "/"), root.appendingPathComponent("backups")] {
            #expect(throws: SaveKeeper.Failure.tooWide, "\(folder.path)") { try keeper.add(folder, to: game) }
        }
        #expect(SaveKeeper.gameFolder(of: game, prefix: prefix)?.lastPathComponent == "Game")
        #expect(keeper.locations(of: game).isEmpty)
    }

    // MARK: - Mods

    /// A game in a folder of its own, and what keeps its mods.
    private func mods(isRunning: @escaping (ProgramRecord) -> Bool = { _ in false }, changed: @escaping (ProgramRecord) -> Void = { _ in })
        throws -> (ModKeeper, ProgramRecord, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mods-\(UUID().uuidString)")
        for (path, text) in ["Game/Game.exe": "", "Game/Data/one.txt": "one", "in/Data/one.txt": "mod", "in/Data/two.txt": "mod"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let game = ProgramRecord(environmentID: UUID(), name: "Game", executablePath: root.appendingPathComponent("Game/Game.exe").path, graphics: "direct3D11")
        return (ModKeeper(folder: { root.appendingPathComponent("Mods/\($0.id)") }, prefix: { _ in root.appendingPathComponent("prefix") }, isRunning: isRunning, changed: changed), game, root)
    }

    private func add(_ keeper: ModKeeper, _ game: ProgramRecord, _ root: URL) async throws {
        await keeper.unpack([root.appendingPathComponent("in")], for: game)
        let question = try #require(keeper.questions.first)
        #expect(question.target == "" && question.replaced == 1 && question.needs == nil)
        try keeper.accept(question, of: game)
    }

    @Test func aModIsAskedAboutThenAddedAndTakenOut() async throws {
        var changes = 0
        let (keeper, game, root) = try mods { _ in false } changed: { _ in changes += 1 }
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Game/Data/one.txt")
        await keeper.unpack([root.appendingPathComponent("in")], for: game)
        #expect(try String(contentsOf: file, encoding: .utf8) == "one" && !keeper.isDeployed(for: game))
        keeper.refuse(try #require(keeper.questions.first), of: game)
        #expect(keeper.questions.isEmpty)
        try await add(keeper, game, root)
        #expect(try String(contentsOf: file, encoding: .utf8) == "mod")
        #expect(keeper.deployed(of: [game]).map(\.id) == [game.id] && changes == 1)
        #expect(await keeper.overview(of: game, lastRun: nil, log: nil).mods.map(\.name) == ["in"])
        // Out of the library: the game as it was, and nothing left here.
        try keeper.clear(game)
        #expect(try String(contentsOf: file, encoding: .utf8) == "one")
        #expect(!FileManager.default.fileExists(atPath: root.path + "/Game/Data/two.txt") && !FileManager.default.fileExists(atPath: root.path + "/Mods/\(game.id)"))
    }

    @Test func modsStayAsTheyAreWhileTheGameRuns() async throws {
        var runs = false
        let (keeper, game, root) = try mods { _ in runs }
        defer { try? FileManager.default.removeItem(at: root) }
        try await add(keeper, game, root)
        let mod = try #require(await keeper.overview(of: game, lastRun: nil, log: nil).mods.first)
        runs = true
        #expect(throws: ModKeeper.Failure.running("Game")) { try keeper.turn(mod, on: false, of: game) }
        #expect(throws: ModKeeper.Failure.running("Game")) { try keeper.clear(game) }
        #expect(keeper.isDeployed(for: game))
        runs = false
        try keeper.turn(mod, on: false, of: game)
        #expect(!keeper.isDeployed(for: game))
    }

    @Test func aFolderThatHoldsMoreThanAModIsNotCopied() async throws {
        let (keeper, game, root) = try mods()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        // The folder around the game last: it exists, and would be copied.
        for folder in [home, home.appendingPathComponent("Documents"), root.appendingPathComponent("Game"), root] {
            await keeper.unpack([folder], for: game)
            #expect(keeper.questions.isEmpty, "\(folder.path)")
        }
        #expect(!FileManager.default.fileExists(atPath: root.path + "/Mods"))
        Library.shared.errorMessage = nil
    }

    @Test func theFolderForAModIsInTheGame() async throws {
        let (keeper, game, root) = try mods()
        defer { try? FileManager.default.removeItem(at: root) }
        await keeper.unpack([root.appendingPathComponent("in")], for: game)
        #expect(throws: ModKeeper.Failure.outside) { try keeper.ask(try #require(keeper.questions.first), of: game, folder: root) }
        try keeper.ask(try #require(keeper.questions.first), of: game, folder: root.appendingPathComponent("Game/Data"))
        let question = try #require(keeper.questions.first)
        #expect(question.target == "Data" && question.replaced == 0 && keeper.questions.count == 1)
    }

    // MARK: - Bringing over from Whisky

    /// A home with a bottle of Whisky, and a template of an environment to bring it into.
    private struct Whisky {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        var bottles: URL { root.appendingPathComponent("Whisky") }
        var bottle: URL { bottles.appendingPathComponent("Bottles/A") }
        let store: EnvironmentStore

        init() throws {
            store = EnvironmentStore(storage: StorageLayout(root: root.appendingPathComponent("Store")), engine: EngineLayout(root: root.appendingPathComponent("engine")), descriptor: .mach9v091)
            let template = store.templateURL.path + "/", bottle = bottle.path + "/", files = FileManager.default
            for path in [template + "drive_c/windows", template + "drive_c/Program Files", template + "drive_c/users/me/AppData/Roaming", template + "dosdevices", bottle + "drive_c/windows/system32", bottle + "dosdevices",
                         bottle + "drive_c/Program Files/Example App", bottle + "drive_c/users/crossover/AppData/Roaming/Example App"] {
                try files.createDirectory(atPath: path, withIntermediateDirectories: true)
            }
            for (path, text) in ["drive_c/Program Files/Example App/example.exe": "MZ", "drive_c/users/crossover/AppData/Roaming/Example App/save.dat": "save", "drive_c/windows/system32/example.dll": "MZ"] {
                try Data(text.utf8).write(to: URL(fileURLWithPath: bottle + path))
            }
            for folder in [template, bottle] {
                for (name, text) in ["system.reg": "WINE REGISTRY Version 2\n;; All keys relative to \\\\Machine\n\n#arch=win64\n", "user.reg": "WINE REGISTRY Version 2\n;; All keys relative to \\\\User\\\\S-1-5-21-0-0-0-1000\n\n#arch=win64\n"] {
                    try Data(text.utf8).write(to: URL(fileURLWithPath: folder + name))
                }
                try files.createSymbolicLink(atPath: folder + "dosdevices/c:", withDestinationPath: "../drive_c")
            }
            let pin = URL(fileURLWithPath: bottle + "drive_c/Program Files/Example App/example.exe").absoluteString
            try PropertyListSerialization.data(fromPropertyList: ["info": ["name": "Games", "pins": [["name": "Example App", "url": ["relative": pin]]]]], format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: bottle + "Metadata.plist"))
            try PropertyListSerialization.data(fromPropertyList: ["paths": [["relative": URL(fileURLWithPath: bottle).absoluteString], ["relative": "file:///Volumes/Gone/B/"]]], format: .xml, options: 0)
                .write(to: bottles.appendingPathComponent("BottleVM.plist"))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private func wait(for condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func theBottlesAreListedWithTheirReports() async throws {
        let whisky = try Whisky()
        defer { whisky.remove() }
        let model = WhiskyImport(folder: whisky.bottles, store: { whisky.store })
        #expect(model.entries.isEmpty)
        model.look()
        await wait { model.report != nil }
        #expect(model.page == .pick && model.entries.count == 2 && model.bottle?.name == "Games")
        guard case .missing(let gone) = model.entries.last else { Issue.record("\(model.entries)"); return }
        #expect(gone.path == "/Volumes/Gone/B")
        let report = try #require(model.report)
        #expect(report.programs.map(\.name) == ["Example App"] && model.chosen == [0] && model.available == [0])
        #expect(model.space?.isEnough == true && model.space?.isCopied == false)

        #expect(ImportRows.comesOver(report).map(\.title) == ["Files of programs", "Saves and settings"])
        #expect(ImportRows.attention(report).isEmpty)
        #expect(ImportRows.staysBehind(report).contains { $0.title == "1 file an installer put in Windows’ own folders" && $0.all.hasSuffix("example.dll") })
        #expect(ImportRows.nextSteps(report, programs: report.programs) == ["If a program asks for a missing file, run its installer in this environment."])
        let text = ImportRows.text(report, of: "Games", skipped: ["drive_c/x"])
        for part in ["“Games”", "- Example App", "AppData/Roaming/Example App", "system32/example.dll", "drive_c/x"] { #expect(text.contains(part), "\(part)") }
        use("vi")
        #expect(ImportRows.staysBehind(report).contains { $0.title == "1 tệp mà một trình cài đã đặt vào thư mục của Windows" })
        use("en")
    }

    @Test func aFolderWithoutABottleIsNamedAsSuch() async throws {
        let whisky = try Whisky()
        defer { whisky.remove() }
        let model = WhiskyImport(folder: whisky.root.appendingPathComponent("nothing"), store: { whisky.store })
        model.look()
        await wait { model.page != .find }
        #expect(model.page == .nothingFound)
        model.open(whisky.root)
        await wait { model.page != .nothingFound }
        #expect(model.page == .notABottle)
        model.open(whisky.bottle)
        await wait { model.page == .pick }
        #expect(model.entries.count == 1 && model.bottle?.name == "Games")
    }

    @Test func aFailedImportSaysWhyAndLeavesTheLibraryAlone() async throws {
        let whisky = try Whisky()   // its engine is not there
        defer { whisky.remove() }
        let model = WhiskyImport(folder: whisky.bottles, store: { whisky.store }), before = Library.shared.environments.count
        model.look()
        await wait { model.report != nil }
        model.start()
        #expect(model.page == .importing)
        model.isPresented = false
        await wait { model.isPresented }
        guard case .failed(let error) = model.page else { Issue.record("\(model.page)"); return }
        #expect(!error.isEmpty && Library.shared.environments.count == before && Library.shared.activity == nil)
        model.showReport()
        #expect(model.report != nil)   // Try Again goes back to what was chosen
    }

    @Test func importErrorsAreSaidInBothLanguages() {
        #expect(ErrorText.describe(ImportFailure.running) == "Quit Whisky and its programs first.")
        #expect(ErrorText.describe(ImportFailure.copy("drive_c/a", ENOSPC)) == "The disk is full. It stopped at drive_c/a.")
        #expect(ErrorText.describe(ImportFailure.notEnoughSpace(needed: 2_000_000_000, available: 1_000_000_000)).contains("2 GB"))
        use("vi")
        #expect(ErrorText.describe(ImportFailure.running) == "Thoát Whisky và các chương trình của nó trước đã.")
        use("en")
    }

    @Test func waterMovesOnlyInFrontAndWithMotionAllowed() {
        #expect(WaterView.moves(isKey: true, isVisible: true, reduceMotion: false))
        #expect(!WaterView.moves(isKey: false, isVisible: true, reduceMotion: false))
        #expect(!WaterView.moves(isKey: true, isVisible: false, reduceMotion: false))
        #expect(!WaterView.moves(isKey: true, isVisible: true, reduceMotion: true))
    }
}
