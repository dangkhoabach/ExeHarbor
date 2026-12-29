import AppKit
import ExeHarborCore
import Observation

/// Bringing over a bottle of Whisky, from looking for the bottles to the programs in the library.
/// The sheet shows it; closing the sheet does not stop an import.
@MainActor
@Observable
final class WhiskyImport {
    static let shared = WhiskyImport()

    enum Page: Equatable {
        case find, nothingFound, denied, notABottle, pick, report, importing, done, cancelled
        case failed(String)
    }

    enum Step: Int { case environment, files, registry, library }

    /// What came of an import.
    struct Result: Equatable {
        var name: String
        var environment: UUID
        var seconds: Int
        var notes: [String]
        /// Files that could not be read.
        var skipped: [String]
    }

    private(set) var page = Page.find
    var isPresented = false
    private(set) var entries: [WhiskyBottles.Entry] = []
    private(set) var bottle: WhiskyBottle?
    /// By the bottle's folder; read one after the other as soon as the bottles are listed.
    private(set) var reports: [URL: ImportReport] = [:]
    private(set) var spaces: [URL: ImportSpace] = [:]
    private(set) var unreadable: [URL: String] = [:]
    /// The programs that go into the library, by their place in the report.
    private(set) var chosen: Set<Int> = []
    /// Letters of drives the environment gets as well. None at first: their folders would then be
    /// used by both.
    private(set) var drives: Set<String> = []
    private(set) var step = Step.environment
    private(set) var progress: (name: String, bytes: Int, total: Int)?
    private(set) var result: Result?
    private(set) var isWhiskyRunning = false

    private let folder: URL
    private let store: () -> EnvironmentStore?
    private var reading: Task<Void, Never>?
    private var importing: Task<Void, Never>?

    init(folder: URL = WhiskyBottles.folder, store: @escaping () -> EnvironmentStore? = { Library.shared.store }) {
        self.folder = folder
        self.store = store
    }

    var report: ImportReport? { bottle.flatMap { reports[$0.folder] } }
    var space: ImportSpace? { bottle.flatMap { spaces[$0.folder] } }

    // MARK: - Whisky on this Mac

    nonisolated static let bundleID = "com.isaacmarovitz.Whisky"

    /// Whisky is or was on this Mac. Only asks whether files exist, none of them in its folder with
    /// the bottles, which is read once the user asks for it.
    static var leftTraces: Bool {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
            || ["Preferences/\(bundleID).plist", "Application Support/\(bundleID)"].contains {
                FileManager.default.fileExists(atPath: library.appendingPathComponent($0).path)
            }
    }

    // MARK: - Pages

    func present() {
        guard !isPresented else { return }
        // One that is under way, or ended while the sheet was closed, is shown as it is.
        if importing == nil, page != .done { page = .find }
        isPresented = true
    }

    /// Asks Whisky's own list. This is the first time its folder is read.
    func look() {
        Task {
            let folder = folder
            do {
                let found = try await Task.detached { try WhiskyBottles.list(in: folder) }.value
                show(found, otherwise: .nothingFound)
            } catch CocoaError.fileReadNoPermission {
                page = .denied
            } catch {
                page = .failed(ErrorText.describe(error))
            }
        }
    }

    /// A folder the user picked: a bottle, or the folder of Whisky with its list.
    func open(_ folder: URL) {
        Task {
            let found = await Task.detached { () -> [WhiskyBottles.Entry] in
                if let bottle = try? WhiskyBottle(folder: folder) { return [.bottle(bottle)] }
                return (try? WhiskyBottles.list(in: folder)) ?? []
            }.value
            show(found, otherwise: .notABottle)
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.message = String(localized: "Choose the folder of a Whisky bottle. It has “drive_c” in it.", bundle: AppLocale.bundle)
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    private func show(_ found: [WhiskyBottles.Entry], otherwise: Page) {
        guard !found.isEmpty else {
            page = otherwise
            return
        }
        entries = found
        (reports, spaces, unreadable) = ([:], [:], [:])
        let bottles = found.compactMap { if case .bottle(let bottle) = $0 { bottle } else { nil } }
        page = .pick
        select(bottles.first)
        reading?.cancel()
        reading = Task { for bottle in bottles where !Task.isCancelled { await read(bottle) } }
    }

    func select(_ bottle: WhiskyBottle?) {
        self.bottle = bottle
        drives = []
        chosen = []
        isWhiskyRunning = isRunning(bottle)
        takeDefaults()
    }

    /// The report of a bottle, which takes up to a few seconds for a large one.
    private func read(_ bottle: WhiskyBottle) async {
        guard let store = store(), reports[bottle.folder] == nil else { return }
        let modules = Library.shared.engineModules
        do {
            let (report, space) = try await Task.detached {
                let report = try await ImportReport(of: bottle, into: store.templateURL, engineModules: modules)
                return (report, try store.space(for: bottle, bytes: report.files.bytes))
            }.value
            guard !Task.isCancelled else { return }
            reports[bottle.folder] = report
            spaces[bottle.folder] = space
            if bottle.folder == self.bottle?.folder { takeDefaults() }
        } catch {
            if !Task.isCancelled { unreadable[bottle.folder] = ErrorText.describe(error) }
        }
    }

    /// Every program but the ones that cannot run on a Mac.
    private func takeDefaults() {
        guard let report else { return }
        chosen = Set(report.programs.indices.filter { !report.programs[$0].facts.isBlocked && report.programs[$0].place != .staysBehind })
    }

    /// Whisky or a program of the bottle: its files may change while they are copied.
    private func isRunning(_ bottle: WhiskyBottle?) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty || bottle.map { store()?.isRunning($0) == true } ?? false
    }

    /// While the page that waits for it is open.
    func watchWhisky() async {
        while !Task.isCancelled {
            let now = isRunning(bottle)
            if now != isWhiskyRunning { isWhiskyRunning = now }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func back() { page = .pick }
    func showReport() { page = .report }

    // MARK: - Choices

    /// The drive a program is on, when it is one that the environment gets only if the user wants it.
    func drive(of program: ImportReport.Program) -> PrefixSurvey.Drive? {
        guard program.place == .elsewhere, program.steamAppID != nil else { return nil }
        return report?.files.drives.first { program.file.path.lowercased().hasPrefix($0.target.resolvingSymlinksInPath().path.lowercased() + "/") }
    }

    /// The programs that can be chosen: Steam finds its games on another drive only when it has that drive.
    var available: [Int] {
        report?.programs.indices.filter { drive(of: report!.programs[$0]).map { drives.contains($0.letter) } ?? true } ?? []
    }

    func setChosen(_ index: Int, _ isOn: Bool) { if isOn { chosen.insert(index) } else { chosen.remove(index) } }
    func setDrive(_ letter: String, _ isOn: Bool) { if isOn { drives.insert(letter) } else { drives.remove(letter) } }

    // MARK: - Import

    /// Whether the bottle was brought over before, and when.
    func date(of bottle: WhiskyBottle) -> Date? {
        Library.shared.environments.compactMap { ImportRecord(of: Library.shared.prefix(of: $0.id)) }
            .filter { $0.path == bottle.folder.path }.map(\.date).max()
    }

    func start() {
        guard importing == nil, let bottle, let report, let store = store() else { return }
        guard !isRunning(bottle) else {
            isWhiskyRunning = true
            page = .pick
            return
        }
        (page, step, progress, result) = (.importing, .environment, nil, nil)
        let available = available, programs = available.filter(chosen.contains).map { report.programs[$0] }
        let refused = available.filter { !chosen.contains($0) }.compactMap { report.programs[$0].steamAppID }
        let started = ContinuousClock.now
        let (steps, continuation) = AsyncStream.makeStream(of: EnvironmentStore.ImportStep.self)
        Task {
            for await step in steps {
                switch step {
                case .environment: self.step = .environment
                case .files(let name, let bytes, let total): (self.step, progress) = (.files, (name, bytes, total))
                case .registry: self.step = .registry
                }
            }
        }
        importing = Task {
            defer { importing = nil }
            do {
                let made = try await Library.shared.bringOver(bottle, programs: programs, refusedSteamGames: refused, drives: drives, retina: report.retina, store: store) {
                    continuation.yield($0)
                } willFill: {
                    continuation.finish()
                    self.step = .library
                }
                result = Result(name: made.environment.name, environment: made.environment.id, seconds: max(1, Int((ContinuousClock.now - started).components.seconds)),
                                notes: ImportRows.nextSteps(report, programs: programs), skipped: made.skipped)
                page = .done
            } catch is CancellationError {
                page = .cancelled
            } catch ImportFailure.running {
                isWhiskyRunning = true
                page = .pick
            } catch {
                page = .failed(ErrorText.describe(error))
            }
            continuation.finish()
            // Closed in the meantime: the answer to what the user started comes back.
            isPresented = true
        }
    }

    func cancel() { importing?.cancel() }

    /// The sheet's last button.
    func finish() {
        isPresented = false
        page = .find
    }

    /// The whole report as text, for the clipboard.
    func copyReport() {
        guard let bottle, let report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ImportRows.text(report, of: bottle.name, skipped: result?.skipped ?? []), forType: .string)
    }
}
