import AppKit
import ExeHarborCore
import Observation

/// The mods of the library's games: unpacked here, put into the game's folder and taken out of it.
@MainActor @Observable
final class ModKeeper {
    static let shared = ModKeeper(folder: { Library.shared.storage.mods(of: $0.id) }, prefix: { Library.shared.prefix(of: $0.environmentID) }, isRunning: { Library.shared.hasProcesses($0) },
                                  changed: { Library.shared.modsChanged(of: $0) })

    enum Failure: Error, Equatable {
        case running(String)
        /// Another loader has a DLL of the same name.
        case rival(String)
        case outside
        /// A folder that holds more than a mod.
        case tooWide
    }

    /// What a game's page shows of its mods.
    struct Overview: Sendable {
        var mods: [Mod] = []
        /// By mod, how many of its files a later one replaces.
        var covered: [UUID: Int] = [:]
        /// By mod, the loader it needs and the game does not have.
        var missing: [UUID: String] = [:]
        /// Whether the last run loaded the loaders; nil when that is not known.
        var wasLoaded: Bool?
    }

    /// A mod unpacked, waiting for the user to say yes.
    struct Question: Identifiable {
        /// Another each time it is asked anew.
        var id = UUID()
        let programID: UUID
        var candidate: ModStore.Candidate
        var target: String?
        var replaced = 0
        var needs: String?
    }

    /// Counts up when the mods of a game changed.
    private(set) var revision = 0
    private(set) var questions: [Question] = []
    /// The archive being unpacked, by program.
    private(set) var unpacking: [UUID: String] = [:]
    /// What the last change could not take back, by program.
    private(set) var reports: [UUID: ModStore.Report] = [:]
    private let folder: (ProgramRecord) -> URL
    private let prefix: (ProgramRecord) -> URL
    private let isRunning: (ProgramRecord) -> Bool
    private let changed: (ProgramRecord) -> Void

    init(folder: @escaping (ProgramRecord) -> URL, prefix: @escaping (ProgramRecord) -> URL, isRunning: @escaping (ProgramRecord) -> Bool, changed: @escaping (ProgramRecord) -> Void) {
        self.folder = folder
        self.prefix = prefix
        self.isRunning = isRunning
        self.changed = changed
    }

    func store(of program: ProgramRecord) -> ModStore { ModStore(folder: folder(program), game: GameFolder(executable: program.executable)) }

    private func hasMods(_ program: ProgramRecord) -> Bool { FileManager.default.fileExists(atPath: folder(program).path) }

    func isDeployed(for program: ProgramRecord) -> Bool { hasMods(program) && store(of: program).isDeployed }
    func deployed(of programs: [ProgramRecord]) -> [ProgramRecord] { programs.filter(isDeployed) }

    /// The engine's rule for the loaders among its mods.
    func loaderRule(of program: ProgramRecord) -> String? {
        guard hasMods(program) else { return nil }
        let store = store(of: program)
        return Mach9Adapter.nativeDLLRule(store.game.program.lastPathComponent, store.loaderDLLs())
    }

    /// - Parameter log: the program's own; Steam's says nothing of which game loaded what.
    func overview(of program: ProgramRecord, lastRun: Date?, log: URL?) async -> Overview {
        guard hasMods(program) else { return Overview() }
        let folder = folder(program)
        return await Task.detached {
            let store = ModStore(folder: folder, game: GameFolder(executable: program.executable))
            guard let mods = try? store.mods() else { return Overview() }
            var missing: [UUID: String] = [:]
            for mod in mods where mod.isOn { if case .addOn(let loader) = mod.kind, !ModContents.hasLoader(loader, in: store.game) { missing[mod.id] = loader } }
            var wasLoaded: Bool?
            if let changed = store.changed, !store.loaderDLLs().isEmpty {
                let written = try? log?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let text = written.map { $0 > changed } == true ? log.flatMap { FileManager.default.contents(atPath: $0.path) }.map { String(decoding: $0, as: UTF8.self) } : nil
                wasLoaded = store.wasLoaded(log: text, since: max(changed, lastRun ?? changed))
            }
            return Overview(mods: mods, covered: ModStore.covered(mods), missing: missing, wasLoaded: wasLoaded)
        }.value
    }

    // MARK: - Adding

    /// Unpacks each and asks about it; `questions` has what is left to answer.
    func unpack(_ archives: [URL], for program: ProgramRecord) async {
        let store = store(of: program)
        for archive in archives {
            unpacking[program.id] = archive.lastPathComponent
            defer { unpacking[program.id] = nil }
            do {
                // An open panel gives the folder it shows when nothing in it is selected: Documents would be copied whole.
                if SaveKeeper.isTooWide(archive, prefix: prefix(program), backups: store.game.root) { throw Failure.tooWide }
                let candidate = try await Task.detached { try await store.unpack(archive) }.value
                questions.append(question(candidate, target: candidate.contents.target, program, store))
            } catch {
                Library.shared.errorMessage = String(localized: "\(archive.lastPathComponent) was not added. \(ErrorText.describe(error))", bundle: AppLocale.bundle)
            }
        }
    }

    private func question(_ candidate: ModStore.Candidate, target: String?, _ program: ProgramRecord, _ store: ModStore) -> Question {
        var question = Question(programID: program.id, candidate: candidate, target: target)
        if let target { question.replaced = (try? store.replaced(by: candidate, target: target).count) ?? 0 }
        if case .addOn(let loader) = candidate.contents.kind, !ModContents.hasLoader(loader, in: store.game) { question.needs = loader }
        return question
    }

    /// The same question with another folder for its files, or the same when `folder` is nil.
    func ask(_ question: Question, of program: ProgramRecord, folder: URL?) throws {
        guard let index = questions.firstIndex(where: { $0.id == question.id }) else { return }
        let store = store(of: program)
        questions[index].id = UUID()
        guard let folder else { return }
        let root = store.game.root.resolvingSymlinksInPath().pathComponents, chosen = folder.resolvingSymlinksInPath().pathComponents
        guard chosen.starts(with: root) else { throw Failure.outside }
        questions[index] = self.question(question.candidate, target: chosen.dropFirst(root.count).joined(separator: "/"), program, store)
    }

    func refuse(_ question: Question, of program: ProgramRecord) {
        questions.removeAll { $0.id == question.id }
        store(of: program).discard(question.candidate)
    }

    func accept(_ question: Question, of program: ProgramRecord) throws {
        questions.removeAll { $0.id == question.id }
        let store = store(of: program), target = question.target ?? ""
        do {
            try change(program, store) {
                if let rival = ModStore.rival(of: question.candidate.contents, target: target, among: try store.mods()) { throw Failure.rival(rival.name) }
                return try store.add(question.candidate, target: target)
            }
        } catch {
            store.discard(question.candidate)
            throw error
        }
    }

    // MARK: - Changing

    func turn(_ mod: Mod, on: Bool, of program: ProgramRecord) throws {
        let store = store(of: program)
        try change(program, store) {
            var mods = try store.mods()
            guard let index = mods.firstIndex(where: { $0.id == mod.id }) else { return nil }
            if on, let rival = ModStore.rival(of: mod, among: mods) { throw Failure.rival(rival.name) }
            mods[index].isOn = on
            return try store.set(mods)
        }
    }

    /// One place earlier (-1) or later (1) in the order.
    func move(_ mod: Mod, by step: Int, of program: ProgramRecord) throws {
        let store = store(of: program)
        try change(program, store) {
            var mods = try store.mods()
            guard let index = mods.firstIndex(where: { $0.id == mod.id }), mods.indices.contains(index + step) else { return nil }
            mods.swapAt(index, index + step)
            return try store.set(mods)
        }
    }

    func delete(_ mod: Mod, of program: ProgramRecord) throws {
        let store = store(of: program)
        try change(program, store) { try store.set(try store.mods().filter { $0.id != mod.id }) }
    }

    func takeAllOut(of program: ProgramRecord) throws {
        let store = store(of: program)
        try change(program, store) { try store.takeAllBack() }
    }

    /// Out of the game and out of ExeHarbor, with a program that leaves the library.
    func clear(_ program: ProgramRecord) throws {
        guard hasMods(program) else { return }
        let store = store(of: program)
        if store.isDeployed { try checkNotRunning(program) }
        try store.clear()
        questions.removeAll { $0.programID == program.id }
        done(program, nil)
        changed(program)
    }

    /// Out of ExeHarbor only: the game's folder goes too.
    func forget(_ program: ProgramRecord) {
        try? FileManager.default.removeItem(at: folder(program))
        done(program, nil)
    }

    func dismissReport(of program: ProgramRecord) { reports[program.id] = nil }

    private func checkNotRunning(_ program: ProgramRecord) throws {
        if isRunning(program) { throw Failure.running(program.name) }
    }

    /// Nothing of a game changes while it runs. A failure may have changed a part, which the engine's rule follows too.
    private func change(_ program: ProgramRecord, _ store: ModStore, _ work: () throws -> ModStore.Report?) throws {
        defer { changed(program) }
        do {
            try checkNotRunning(program)
            done(program, try work())
        } catch {
            revision += 1
            throw error
        }
    }

    private func done(_ program: ProgramRecord, _ report: ModStore.Report?) {
        reports[program.id] = report == .init() ? nil : report
        revision += 1
    }
}
