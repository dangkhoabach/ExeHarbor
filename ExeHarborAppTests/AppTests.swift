import ExeHarborCore
import Foundation
import Testing
@testable import ExeHarbor

@Suite("App")
@MainActor
struct AppTests {
    @Test func aboutReadsVersionAndReleaseDate() {
        let info = AboutInfo(info: ["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "1.0.0", "AppReleaseDate": "2026-11-28"])
        #expect(info.versionText == "1.0.0")
        #expect(info.releaseDate?.year == 2026)
        #expect(AboutInfo(info: ["CFBundleShortVersionString": "1.0", "CFBundleVersion": "7"]).versionText == "1.0 (7)")
    }

    @Test func errorsReadInVietnamese() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "languagePreference")
        defer { defaults.set(saved, forKey: "languagePreference") }
        defaults.set("vi", forKey: "languagePreference")
        #expect(ErrorText.describe(EngineInstaller.Failure.notAppleSilicon) == "Engine chỉ chạy trên máy Mac dùng Apple silicon.")
        let space = ErrorText.describe(EngineInstaller.Failure.notEnoughSpace(needed: 2_000_000_000, available: 1_000_000_000))
        #expect(space.hasPrefix("Engine và môi trường Windows đầu tiên cần 2"))
        #expect(ErrorText.describe(ComponentInstaller.Failure.installerFailed("VC++", 5)) == "VC++ không cài được (mã 5).")
        #expect(ErrorText.describe(URLError(.notConnectedToInternet)).hasPrefix("Máy Mac chưa kết nối internet"))
        defaults.set("en", forKey: "languagePreference")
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

    @Test func newEnvironmentDefaults() {
        let options = AppSettings.newEnvironmentOptions()
        #expect(options.commandIsControl)
        #expect(!options.retina)
    }

    @Test func everyStringHasAVietnameseTranslation() throws {
        let catalog = try #require(Bundle.main.path(forResource: "vi", ofType: "lproj").flatMap(Bundle.init(path:)))
        for key in ["Loading", "Open Another Copy", "Show", "In the harbor", "Something wrong?", "Programs", "Run", "Download the Engine", "Environments", "Open Windows Program…"] {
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
            navigation.programPath = [UUID()]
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

    @Test func waterMovesOnlyInFrontAndWithMotionAllowed() {
        #expect(WaterView.moves(isKey: true, isVisible: true, reduceMotion: false))
        #expect(!WaterView.moves(isKey: false, isVisible: true, reduceMotion: false))
        #expect(!WaterView.moves(isKey: true, isVisible: false, reduceMotion: false))
        #expect(!WaterView.moves(isKey: true, isVisible: true, reduceMotion: true))
    }
}
