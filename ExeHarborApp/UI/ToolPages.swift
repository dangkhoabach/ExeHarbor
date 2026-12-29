import ExeHarborCore
import SwiftUI

/// What runs now, in the harbor, and the environments whose Windows is up.
struct RunningView: View {
    private var library = Library.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HarborView()
                VStack(alignment: .leading, spacing: 11) {
                    Text("Environments").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(library.environments) { env in
                            let isUp = library.isRunning(env.id)
                            HStack(spacing: 10) {
                                StatusDot(isOn: isUp)
                                Text(verbatim: env.displayName).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                                Text(isUp ? "Running" : "Stopped").font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
                                Spacer()
                                if isUp {
                                    Button("Stop Everything in It") { library.stop(env.id) }.secondaryButton()
                                }
                            }
                            .frame(minHeight: 48)
                            .overlay(alignment: .bottom) {
                                if env.id != library.environments.last?.id { Rectangle().fill(Palette.cardLine).frame(height: 1) }
                            }
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 4)
                    .card()
                    Text("An environment stays up for a while after its last program quits, so the next start is faster (Settings).")
                        .font(.system(size: 12)).foregroundStyle(Palette.mutedText)
                }
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 22)
        }
        .pageBackground()
        .navigationTitle(Text(verbatim: String(localized: "Running", bundle: AppLocale.bundle)))
    }
}

/// Whether something runs; the word is beside it.
struct StatusDot: View {
    let isOn: Bool

    var body: some View {
        Circle().fill(isOn ? Palette.accent : Palette.bar).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// Windows environments: one Default for single programs, one per installer.
struct EnvironmentsView: View {
    private var library = Library.shared
    @State private var deleting: EnvironmentRecord?
    @State private var removing: ProgramRecord?
    @State private var newName = ""

    var body: some View {
        Form {
            ForEach(library.environments) { env in
                EnvironmentSection(environment: env, deleting: $deleting, removing: $removing)
            }
            Section("New Environment") {
                HStack {
                    TextField("Name", text: $newName).textFieldStyle(.roundedBorder)
                    Button("Create") {
                        let name = newName
                        newName = ""
                        Task { await library.createEnvironment(name: name, isDefault: false, options: AppSettings.newEnvironmentOptions()) }
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Every environment is a separate Windows. A new one takes under a second and almost no disk: it shares the template's files until it changes them.")
                    .font(.caption).foregroundStyle(Palette.mutedText)
            }
            Section("Bring Over from Whisky") {
                HStack(spacing: 14) {
                    Text("Your programs, saves and settings from Whisky, copied into ExeHarbor. Whisky and its bottles stay as they are.")
                        .foregroundStyle(Palette.mutedText).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Import from Whisky…") { WhiskyImport.shared.present() }
                }
            }
        }
        .pageForm()
        .navigationTitle(Text(verbatim: String(localized: "Environments", bundle: AppLocale.bundle)))
        .confirmsRemoval(of: $removing)
        .confirmationDialog(Text("Delete this environment?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { env in
            if !SaveKeeper.shared.gamesWithSaves(in: env.id, of: library.programs).isEmpty {
                Button("Back Up Its Saves, Then Delete") { library.delete(environment: env, savesFirst: true) }
            }
            Button("Delete \(env.displayName) and Its Programs", role: .destructive) { library.delete(environment: env) }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { env in
            let games = SaveKeeper.shared.gamesWithSaves(in: env.id, of: library.programs).map(\.name)
            if games.isEmpty {
                Text("Everything installed in it and its files on drive C: are removed. Files the programs saved in your Mac folders stay.")
            } else {
                Text("Everything installed in it and its files on drive C: are removed, with the saves of \(games.formatted(.list(type: .and).locale(AppLocale.selected.locale))). Files the programs saved in your Mac folders stay.")
            }
        }
    }
}

/// One environment: whether it runs, the programs in it as icons (a double
/// click runs one, its menu has the rest), its settings and what to do with it.
private struct EnvironmentSection: View {
    let environment: EnvironmentRecord
    @Binding var deleting: EnvironmentRecord?
    @Binding var removing: ProgramRecord?
    private var library = Library.shared
    @State private var options = EnvironmentOptions()
    @State private var imported: ImportRecord?

    init(environment: EnvironmentRecord, deleting: Binding<EnvironmentRecord?>, removing: Binding<ProgramRecord?>) {
        self.environment = environment
        _deleting = deleting
        _removing = removing
    }

    private var programs: [ProgramRecord] { library.programs.filter { $0.environmentID == environment.id } }
    private var prefix: URL { library.prefix(of: environment.id) }
    private var isRunning: Bool { library.isRunning(environment.id) }

    var body: some View {
        Section {
            if programs.isEmpty {
                Text("No programs in it yet.").foregroundStyle(Palette.mutedText)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 110), spacing: 10, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(programs) { program in
                        ProgramTile(program: program)
                            .onTapGesture(count: 2) { library.runOrShow(program) }
                            .contextMenu { ProgramMenu(program: program, removing: $removing) }
                    }
                }
                .padding(.vertical, 6)
            }
            Toggle("⌘ works as Ctrl (⌘C, ⌘V, ⌘S)", isOn: optionBinding(\.commandIsControl))
            Toggle("Retina (sharper, for programs that handle high DPI; slower 3D)", isOn: optionBinding(\.retina))
            Toggle("Use my Documents, Downloads, Music, Pictures and Movies", isOn: optionBinding(\.sharesUserFolders))
            Toggle("PlayStation controllers as PlayStation (for Steam Input and games that support them; other games then don't see them)",
                   isOn: optionBinding(\.playStationControllersRaw))
            HStack {
                Button { pickProgram() } label: { Label("Run a Program from It…", systemImage: "play") }
                Button { NSWorkspace.shared.open(prefix.appendingPathComponent("drive_c")) } label: {
                    Label("Open Drive C:", systemImage: "internaldrive")
                }
                Menu {
                    ForEach(Component.allCases) { component in
                        Button(component.displayName) { library.install(component, in: environment.id) }
                    }
                } label: {
                    Label("Install Component", systemImage: "square.and.arrow.down")
                }
                .menuStyle(.button).rowMenu().labelsVisibility(.visible)
                Spacer()
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changing a setting stops what runs in this environment.")
                    if let imported { Text("Brought over from Whisky on \(imported.date.formatted(.dateTime.day().month().year().locale(AppLocale.selected.locale))).") }
                }
                .font(.caption).foregroundStyle(Palette.mutedText)
                Spacer()
                if isRunning {
                    Button { library.stop(environment.id) } label: { Label("Stop", systemImage: "stop.fill") }
                }
                Button("Delete…", role: .destructive) { deleting = environment }
            }
        } header: {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox").foregroundStyle(Palette.mutedText)
                Text(verbatim: environment.displayName)
                Spacer()
                StatusDot(isOn: isRunning)
                Text(isRunning ? "Running" : "Stopped").font(.caption).foregroundStyle(Palette.mutedText)
            }
        }
        .onAppear {
            options = EnvironmentStore.options(of: prefix)
            imported = ImportRecord(of: prefix)
        }
    }

    private func optionBinding(_ key: WritableKeyPath<EnvironmentOptions, Bool>) -> Binding<Bool> {
        Binding(get: { options[keyPath: key] }, set: {
            options[keyPath: key] = $0
            library.setOptions(options, for: environment.id)
        })
    }

    /// For an installer that put no shortcut in the Start menu.
    private func pickProgram() {
        let panel = NSOpenPanel()
        panel.directoryURL = prefix.appendingPathComponent("drive_c")
        panel.allowedContentTypes = SupportedFiles.types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let facts = ProgramInspector.inspect(url, engineModules: library.engineModules)
        if let program = library.add(url, facts: facts, environment: environment) { library.launch(program) }
    }
}

/// The in-app benchmark and how fast programs start.
struct PerformanceView: View {
    private var library = Library.shared
    @State private var results: [BenchResultRecord] = []
    @State private var step: String?

    var body: some View {
        Form {
            Section {
                Text("7-Zip's own benchmark, run as the Mac build, as a Windows ARM64 program (no translation) and as a Windows x64 program (translated by FEX). It shows what translation costs on this Mac. The first run downloads 7-Zip from its project (about 4 MB).")
                    .foregroundStyle(Palette.mutedText)
                HStack {
                    Button("Run Benchmark") { run() }.primaryButton().disabled(step != nil)
                    if let step { ProgressView().controlSize(.small); Text(verbatim: step).foregroundStyle(Palette.mutedText) }
                }
                Text("Close other apps and keep the Mac on power for steady numbers. It takes about two minutes.")
                    .font(.caption).foregroundStyle(Palette.mutedText)
                if PowerState.shared.isLowPowerModeEnabled {
                    Label("Low Power Mode is on: the numbers will be lower than this Mac can do.", systemImage: "battery.25percent")
                        .foregroundStyle(Palette.warning)
                }
            } header: { Text("Benchmark") }
            if !latest.isEmpty {
                Section("Last Results") {
                    let mac = latest.first { $0.runtime == "Mac" && $0.bench == "7-Zip multi-thread" }?.value
                    ForEach(latest) { result in
                        LabeledContent {
                            HStack {
                                Text(verbatim: "\(Int(result.value)) \(result.unit)").monospacedDigit().foregroundStyle(Palette.mutedText)
                                if let base = latest.first(where: { $0.runtime == "Mac" && $0.bench == result.bench })?.value, base > 0 {
                                    Meter(fraction: result.value / base, isAccent: result.runtime != "Mac")
                                    Text(verbatim: "\(Int((result.value / base * 100).rounded()))%").foregroundStyle(Palette.mutedText).frame(width: 52, alignment: .trailing)
                                }
                            }
                        } label: {
                            Text(verbatim: "\(result.runtime) · \(result.bench)")
                        }
                    }
                    if mac != nil {
                        Text("Percent of the Mac build. Higher is better.").font(.caption).foregroundStyle(Palette.mutedText)
                    }
                }
            }
            Section("Start-up") {
                let rows = library.programs.compactMap { program -> (String, Int)? in
                    let times = ((try? library.database?.launches(of: program.id)) ?? []).compactMap(\.firstWindowMs).sorted()
                    return times.isEmpty ? nil : (program.name, times[times.count / 2])
                }
                if rows.isEmpty { Text("Run a program to see how long it takes to show its window.").foregroundStyle(Palette.mutedText) }
                let longest = Double(rows.map(\.1).max() ?? 1)
                ForEach(rows, id: \.0) { row in
                    LabeledContent(row.0) {
                        HStack {
                            Text("\(Double(row.1) / 1000, format: .number.precision(.fractionLength(2))) s to the first window").monospacedDigit().foregroundStyle(Palette.mutedText)
                            Meter(fraction: Double(row.1) / longest, isAccent: true)
                        }
                    }
                }
            }
        }
        .pageForm()
        .navigationTitle(Text(verbatim: String(localized: "Performance", bundle: AppLocale.bundle)))
        .onAppear { results = (try? library.database?.benchResults()) ?? [] }
    }

    /// The most recent result of each bench and runtime.
    private var latest: [BenchResultRecord] {
        var seen = Set<String>()
        return results.filter { seen.insert($0.bench + "|" + $0.runtime).inserted }
            .sorted { ($0.bench, $0.runtime) < ($1.bench, $1.runtime) }
    }

    private func run() {
        guard let store = library.store else { return }
        step = String(localized: "Preparing…", bundle: AppLocale.bundle)
        Task {
            do {
                let output = try await BenchRunner.run(storage: library.storage, store: store) { progress in
                    Task { @MainActor in
                        switch progress {
                        case .preparing(let f): step = String(localized: "Preparing… \(Int(f * 100))%", bundle: AppLocale.bundle)
                        case .running(let name): step = String(localized: "Running \(name)…", bundle: AppLocale.bundle)
                        }
                    }
                }
                for r in output {
                    try? library.database?.insert(BenchResultRecord(bench: "7-Zip multi-thread", runtime: r.runtime, value: r.multiThread, unit: "MIPS"))
                    try? library.database?.insert(BenchResultRecord(bench: "7-Zip single-thread", runtime: r.runtime, value: r.singleThread, unit: "MIPS"))
                }
                results = (try? library.database?.benchResults()) ?? []
            } catch {
                library.errorMessage = ErrorText.describe(error)
            }
            step = nil
        }
    }
}

/// A share of the longest or of the Mac's own number, which is written beside it.
private struct Meter: View {
    let fraction: Double
    let isAccent: Bool

    var body: some View {
        Capsule().fill(Palette.field).frame(width: 140, height: 6)
            .overlay(alignment: .leading) {
                Capsule().fill(isAccent ? Palette.accent : Palette.bar).frame(width: 140 * min(1, max(0.03, fraction)), height: 6)
            }
            .accessibilityHidden(true)
    }
}

/// The engine: what it is, where it came from, under which licences.
struct EngineView: View {
    private var library = Library.shared
    @State private var check: String?

    var body: some View {
        let d = library.descriptor
        Form {
            Section("Engine") {
                LabeledContent("Name") { Text(verbatim: "Mach9 \(d.version) (Wine \(d.wineVersion), FEX, DXMT, vkd3d-proton\(d.hasMullion ? ", Mullion" : ""), mtld3d)").foregroundStyle(Palette.mutedText) }
                LabeledContent("Signed by") { Text(verbatim: "Developer ID, team \(d.teamID)").foregroundStyle(Palette.mutedText) }
                LabeledContent("Download") { Link(d.url.lastPathComponent, destination: d.url).foregroundStyle(Palette.accentText) }
                LabeledContent("SHA-256") { Text(verbatim: d.sha256).foregroundStyle(Palette.mutedText).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                if let root = library.engine?.root {
                    LabeledContent("Folder") {
                        Button(root.path) { NSWorkspace.shared.activateFileViewerSelecting([root]) }.buttonStyle(.link).foregroundStyle(Palette.accentText)
                    }
                }
                HStack {
                    Button("Check Signature") {
                        guard let layout = library.engine else { return }
                        do {
                            try EngineInstaller.verifySignature(of: layout.loaderApp, teamID: d.teamID)
                            check = String(localized: "The signature is valid.", bundle: AppLocale.bundle)
                        } catch {
                            check = ErrorText.describe(error)
                        }
                    }
                    if let check { Text(verbatim: check).foregroundStyle(Palette.mutedText) }
                }
            }
            Section("Licences") {
                Text("The engine is free software from its own project. Wine and parts of the graphics stack are under the GNU LGPL; their sources are listed by the engine project.")
                    .foregroundStyle(Palette.mutedText)
                Group {
                    Link("Licences and sources of the engine", destination: d.sourcesURL)
                    Link("Mach9 project", destination: URL(string: "https://github.com/athei/mach9")!)
                    Link("Wine", destination: URL(string: "https://www.winehq.org")!)
                }
                .foregroundStyle(Palette.accentText)
            }
        }
        .pageForm()
        .navigationTitle(Text(verbatim: String(localized: "Engine", bundle: AppLocale.bundle)))
    }
}

struct SettingsView: View {
    @AppStorage("languagePreference") private var language = AppLocale.systemDefault.rawValue
    @AppStorage(ThemePreference.key) private var theme = ThemePreference.system.rawValue
    @AppStorage(AppSettings.keepServerKey) private var keepServer = 60
    @AppStorage(AppSettings.commandIsControlKey) private var commandIsControl = true
    @AppStorage(AppSettings.sharesUserFoldersKey) private var sharesFolders = true
    @State private var autoUpdate = AppUpdater.automaticallyChecksForUpdates
    @State private var defaultAppMessage: String?
    @State private var backupFolder = AppSettings.saveBackupFolder

    var body: some View {
        Form {
            Section("General") {
                LabeledContent("Language") {
                    Picker("Language", selection: $language) {
                        Text(verbatim: "English").tag(AppLocale.en.rawValue)
                        Text(verbatim: "Tiếng Việt").tag(AppLocale.vi.rawValue)
                    }
                    .rowMenu()
                }
                LabeledContent("Appearance") {
                    Picker("Appearance", selection: $theme) {
                        ForEach(ThemePreference.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .rowMenu()
                }
                .onChange(of: theme) { _, _ in ThemePreference.apply() }
                Toggle("Check for updates automatically", isOn: $autoUpdate)
                    .onChange(of: autoUpdate) { _, v in AppUpdater.automaticallyChecksForUpdates = v }
            }
            Section("Windows Programs") {
                LabeledContent("Keep an environment up after its last program") {
                    Picker("Keep an environment up after its last program", selection: $keepServer) {
                        Text("No").tag(0)
                        Text("30 seconds").tag(30)
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                    }
                    .rowMenu()
                }
                Text("A program starts about twice as fast while its environment is still up.")
                    .font(.caption).foregroundStyle(Palette.mutedText)
                Toggle("New environments: ⌘ works as Ctrl", isOn: $commandIsControl)
                Toggle("New environments: use my Documents, Downloads, Music, Pictures and Movies", isOn: $sharesFolders)
                HStack {
                    Button("Open .exe Files with ExeHarbor") { makeDefault() }
                    if let defaultAppMessage { Text(verbatim: defaultAppMessage).foregroundStyle(Palette.mutedText) }
                }
            }
            Section("Saves of Games") {
                LabeledContent("Backups go into") {
                    HStack {
                        Text(verbatim: (backupFolder.path as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(Palette.mutedText).lineLimit(1).truncationMode(.middle)
                        Button("Change…", action: chooseBackupFolder)
                    }
                }
                Text("A synced folder or another disk keeps them when this Mac is lost. Backups made before a change stay where they are.")
                    .font(.caption).foregroundStyle(Palette.mutedText)
            }
            Section("Privacy") {
                Text("No account, no telemetry. ExeHarbor connects only to download the engine and components you ask for, from their publishers, and to check for its own updates.")
                    .foregroundStyle(Palette.mutedText)
            }
        }
        .pageForm()
        .navigationTitle(Text(verbatim: String(localized: "Settings", bundle: AppLocale.bundle)))
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = backupFolder.deletingLastPathComponent()
        panel.message = String(localized: "Choose a folder for the backups of saves", bundle: AppLocale.bundle)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: AppSettings.saveBackupFolderKey)
        backupFolder = url
    }

    private func makeDefault() {
        Task {
            do {
                for type in SupportedFiles.types {
                    try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type)
                }
                defaultAppMessage = String(localized: "Done.", bundle: AppLocale.bundle)
            } catch {
                defaultAppMessage = ErrorText.describe(error)
            }
        }
    }
}
