import AppKit
import ExeHarborCore
import SwiftUI
import UniformTypeIdentifiers

/// The mods of a game on its page: how many, and whether their loader works.
struct ModsCard: View {
    let program: ProgramRecord
    private var keeper = ModKeeper.shared
    @State private var overview: ModKeeper.Overview?
    @State private var isTargeted = false

    init(program: ProgramRecord) { self.program = program }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mods").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            Group {
                if let overview {
                    if overview.mods.isEmpty {
                        Text("Drop a mod here, as zip, 7z, rar or a folder. ExeHarbor puts its files into the game and can take them out again.")
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("In the game: \(overview.mods.filter(\.isOn).count) of \(overview.mods.count)")
                            if let state = LoaderState.text(overview) { Text(verbatim: state) }
                        }
                    }
                } else {
                    SkeletonBlock(width: 150).skeleton()
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(Palette.mutedText).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add Mod…") { ModsView.choose { add($0) } }
                Spacer(minLength: 0)
                Button("All Mods") { AppNavigationState.shared.programPath.append(.mods(program.id)) }
            }
            .secondaryButton()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .card()
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.accent, lineWidth: 2) } }
        .dropDestination(for: URL.self) { urls, _ in add(urls) } isTargeted: { isTargeted = $0 }
        .modOverview($overview, of: program)
    }

    /// The questions about them are asked on the page of the mods.
    @discardableResult
    private func add(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        AppNavigationState.shared.programPath.append(.mods(program.id))
        Task { await keeper.unpack(urls, for: program) }
        return true
    }
}

private enum LoaderState {
    /// Nil without a loader.
    static func text(_ overview: ModKeeper.Overview) -> String? {
        guard overview.mods.contains(where: { if $0.isOn, case .loader = $0.kind { true } else { false } }) else { return nil }
        return switch overview.wasLoaded {
        case true?: String(localized: "The mod loader was loaded in the last run.", bundle: AppLocale.bundle)
        case false?: String(localized: "The mod loader was not loaded in the last run.", bundle: AppLocale.bundle)
        case nil: String(localized: "Whether the mod loader works shows after a run.", bundle: AppLocale.bundle)
        }
    }
}

private extension View {
    /// Read when the mods change and when a run of the game ends.
    func modOverview(_ overview: Binding<ModKeeper.Overview?>, of program: ProgramRecord) -> some View {
        task(id: "\(ModKeeper.shared.revision) \(Library.shared.running.contains { $0.programID == program.id })") {
            let library = Library.shared
            overview.wrappedValue = await ModKeeper.shared.overview(
                of: program, lastRun: try? library.database?.launches(of: program.id, limit: 1).first?.startedAt,
                log: program.steamAppID == nil ? library.logFile(of: program) : nil)
        }
    }
}

/// The mods of a game in their order, and the questions about new ones.
struct ModsView: View {
    let program: ProgramRecord
    private var keeper = ModKeeper.shared
    @State private var overview: ModKeeper.Overview?
    @State private var asking: ModKeeper.Question?
    @State private var isAsking = false
    @State private var deleting: Mod?
    @State private var isTargeted = false
    @Environment(\.locale) private var locale

    init(program: ProgramRecord) { self.program = program }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let name = Library.shared.compat.antiCheat(of: program) {
                    notice(Text("This game uses \(name), anti-cheat that may ban an account for mods."), systemImage: "exclamationmark.shield", color: Palette.warning)
                }
                if let report = keeper.reports[program.id] { left(report) }
                list
                Text("When two mods bring the same file, the one lower in the list wins. A file the game or its update changed since is never deleted or written over.")
                    .font(.system(size: 12)).foregroundStyle(Palette.mutedText).padding(.horizontal, 4)
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 22)
        }
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.accent, lineWidth: 2).padding(8) } }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return !urls.isEmpty
        } isTargeted: { isTargeted = $0 }
        .pageBackground()
        .navigationTitle(Text(verbatim: String(localized: "Mods of \(program.name)", bundle: AppLocale.bundle)))
        .modOverview($overview, of: program)
        // One at a time: the next once the alert before is gone.
        .task(id: keeper.questions.first { $0.programID == program.id }?.id) {
            isAsking = false
            guard let next = keeper.questions.first(where: { $0.programID == program.id }) else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            asking = next
            isAsking = true
        }
        .alert(Text("Add \(asking?.candidate.name ?? "")?"), isPresented: $isAsking, presenting: asking) { question in
            Button("Cancel", role: .cancel) { keeper.refuse(question, of: program) }
            if question.target != nil {
                Button("Add") { attempt { try keeper.accept(question, of: program) } }.keyboardShortcut(.defaultAction)
                Button("Choose Folder…") { chooseFolder(for: question) }
            } else {
                Button("Choose Folder…") { chooseFolder(for: question) }.keyboardShortcut(.defaultAction)
            }
        } message: { Text(verbatim: message($0)) }
        .confirmationDialog(Text("Delete this mod?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { mod in
            Button("Delete \(mod.name)", role: .destructive) { attempt { try keeper.delete(mod, of: program) } }
        } message: { _ in Text("Its files are taken out of the game, and ExeHarbor's copy is deleted.") }
    }

    // MARK: - Notices

    private func notice(_ text: Text, systemImage: String, color: Color) -> some View {
        Label { text.foregroundStyle(Palette.text) } icon: { Image(systemName: systemImage).foregroundStyle(color) }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .card()
    }

    /// What stays in the game's folder after mods went, and why.
    private func left(_ report: ModStore.Report) -> some View {
        let store = keeper.store(of: program)
        let hasOutdated = FileManager.default.fileExists(atPath: store.outdated.path)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                if !report.changed.isEmpty {
                    Text("These files changed since the mod was added, so they stay: \(list(report.changed)).")
                    if hasOutdated { Text("The game's own files that they replaced are kept in a folder of their own.") }
                }
                if !report.folders.isEmpty {
                    Text("The game or a mod made files of its own in \(list(report.folders)), so these folders stay.")
                }
            }
            .font(.system(size: 13)).foregroundStyle(Palette.text)
            HStack(spacing: 6) {
                if hasOutdated {
                    Button("Show Those Files") { NSWorkspace.shared.activateFileViewerSelecting([store.outdated]) }
                }
                Button("Show Game Folder") { NSWorkspace.shared.open(store.game.root) }
                Button("OK") { keeper.dismissReport(of: program) }
            }
            .secondaryButton()
        }
        .padding(.horizontal, 18).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func list(_ paths: [String]) -> String {
        let shown = paths.prefix(3).joined(separator: ", ")
        return paths.count > 3 ? shown + " +\(paths.count - 3)" : shown
    }

    // MARK: - The list

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("In this order").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                Spacer()
                if overview?.mods.contains(where: \.isOn) == true {
                    Button("Take All Out") { attempt { try keeper.takeAllOut(of: program) } }.secondaryButton()
                }
                Button("Add Mod…") { Self.choose(add) }.secondaryButton()
            }
            .padding(.top, 12).padding(.bottom, 8)
            if let overview {
                if let state = LoaderState.text(overview) {
                    Text(verbatim: state).font(.system(size: 12.5)).foregroundStyle(Palette.mutedText).padding(.bottom, 10)
                }
                if overview.mods.isEmpty, keeper.unpacking[program.id] == nil {
                    Text("Drop mods here, as zip, 7z, rar or a folder. Add the mod loader first if a mod needs one.")
                        .font(.system(size: 12.5)).foregroundStyle(Palette.mutedText).padding(.bottom, 12)
                }
                ForEach(Array(overview.mods.enumerated()), id: \.element.id) { index, mod in
                    line
                    row(mod, note(mod, overview)) {
                        Toggle(isOn: Binding(get: { mod.isOn }, set: { on in attempt { try keeper.turn(mod, on: on, of: program) } })) { Text(verbatim: mod.name) }.labelsHidden()
                        Menu {
                            Button("Move Up") { attempt { try keeper.move(mod, by: -1, of: program) } }.disabled(index == 0)
                            Button("Move Down") { attempt { try keeper.move(mod, by: 1, of: program) } }.disabled(index == overview.mods.count - 1)
                            Button("Show Its Files") { NSWorkspace.shared.open(keeper.store(of: program).files(of: mod)) }
                            Divider()
                            Button("Delete…", role: .destructive) { deleting = mod }
                        } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }
                        .menuStyle(.button).buttonStyle(.glass).menuIndicator(.hidden).accessibilityLabel(Text("More"))
                    }
                    .secondaryButton()
                }
            } else {
                SkeletonRows(count: 2, icon: 0, secondLine: true, fills: false).padding(.bottom, 12)
            }
            if let name = keeper.unpacking[program.id] {
                line
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Unpacking \(name)…").font(.system(size: 12.5)).foregroundStyle(Palette.mutedText).lineLimit(1).truncationMode(.middle)
                }
                .padding(.vertical, 11)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 2)
        .card()
    }

    private var line: some View { Rectangle().fill(Palette.cardLine).frame(height: 1) }

    private func row(_ mod: Mod, _ note: String, @ViewBuilder controls: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: mod.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                Text(verbatim: note).font(.system(size: 12)).foregroundStyle(Palette.mutedText).lineLimit(2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) { controls() }.fixedSize()
        }
        .padding(.vertical, 9)
    }

    private func note(_ mod: Mod, _ overview: ModKeeper.Overview) -> String {
        var parts: [String] = []
        switch mod.kind {
        case .loader(let name): parts.append(String(localized: "Mod loader: \(name)", bundle: AppLocale.bundle))
        case .addOn(let loader):
            parts.append(overview.missing[mod.id] == nil ? String(localized: "For \(loader)", bundle: AppLocale.bundle)
                : String(localized: "Needs \(loader), which the game does not have", bundle: AppLocale.bundle))
        case .files: break
        }
        parts.append(mod.target.isEmpty ? String(localized: "in the game's folder", bundle: AppLocale.bundle) : String(localized: "in \(mod.target)", bundle: AppLocale.bundle))
        parts.append(Int64(mod.bytes).formatted(.byteCount(style: .file).locale(locale)))
        if let covered = overview.covered[mod.id] { parts.append(String(localized: "files replaced by a later mod: \(covered)", bundle: AppLocale.bundle)) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Adding

    private func message(_ question: ModKeeper.Question) -> String {
        let contents = question.candidate.contents
        var parts: [String] = []
        if let target = question.target {
            let place = target.isEmpty ? String(localized: "the game's folder", bundle: AppLocale.bundle) : target
            parts.append(String(localized: "Files it puts into \(place): \(contents.files.count).", bundle: AppLocale.bundle))
            if question.replaced > 0 {
                parts.append(String(localized: "Files of the game it replaces: \(question.replaced). They are set aside and come back when the mod goes.", bundle: AppLocale.bundle))
            }
        } else {
            parts.append(String(localized: "Its files do not show where they go. Choose the folder in the game, as the mod's page says.", bundle: AppLocale.bundle))
        }
        if let loader = question.needs { parts.append(String(localized: "It needs \(loader), which the game does not have. Add that too.", bundle: AppLocale.bundle)) }
        if contents.kind != .files { parts.append(String(localized: "It runs with everything the game may do. Add it only if you trust where it came from.", bundle: AppLocale.bundle)) }
        return parts.joined(separator: "\n\n")
    }

    static func choose(_ add: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["zip", "7z", "rar"].compactMap { UTType(filenameExtension: $0) } + [.folder]
        panel.message = String(localized: "Choose mods: archives, or folders already unpacked", bundle: AppLocale.bundle)
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func add(_ urls: [URL]) { Task { await keeper.unpack(urls, for: program) } }

    private func chooseFolder(for question: ModKeeper.Question) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = keeper.store(of: program).game.root
        panel.message = String(localized: "Choose the folder in the game for the files of \(question.candidate.name)", bundle: AppLocale.bundle)
        let folder = panel.runModal() == .OK ? panel.url : nil
        attempt { try keeper.ask(question, of: program, folder: folder) }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { Library.shared.errorMessage = ErrorText.describe(error) }
    }
}
