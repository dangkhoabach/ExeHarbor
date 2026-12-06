import ExeHarborCore
import SwiftUI

/// What runs now, by program, and the environments whose Windows is up.
struct RunningView: View {
    private var library = Library.shared

    var body: some View {
        Form {
            Section("Programs") {
                if library.running.isEmpty {
                    Text("Nothing is running.").foregroundStyle(.secondary)
                }
                ForEach(library.running) { item in
                    HStack {
                        Text(verbatim: item.name)
                        Text(item.startedAt, style: .relative).foregroundStyle(.secondary)
                        Spacer()
                        Button("Quit") { library.quit(item) }
                    }
                }
            }
            Section("Environments") {
                ForEach(library.environments) { env in
                    HStack {
                        Circle().fill(library.isRunning(env.id) ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                        Text(verbatim: env.displayName)
                        Spacer()
                        if library.isRunning(env.id) {
                            Button("Stop Everything in It") { library.stop(env.id) }
                        }
                    }
                }
                Text("An environment stays up for a while after its last program quits, so the next start is faster (Settings).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: String(localized: "Running", bundle: AppLocale.bundle)))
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
                    TextField("Name", text: $newName)
                    Button("Create") {
                        let name = newName
                        newName = ""
                        Task { await library.createEnvironment(name: name, isDefault: false, options: AppSettings.newEnvironmentOptions()) }
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Every environment is a separate Windows. A new one takes under a second and almost no disk: it shares the template's files until it changes them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: String(localized: "Environments", bundle: AppLocale.bundle)))
        .confirmsRemoval(of: $removing)
        .confirmationDialog(Text("Delete this environment?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { env in
            Button("Delete \(env.displayName) and Its Programs", role: .destructive) { library.delete(environment: env) }
        } message: { _ in
            Text("Everything installed in it and its files on drive C: are removed. Files the programs saved in your Mac folders stay.")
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
                Text("No programs in it yet.").foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 110), spacing: 10)], alignment: .leading, spacing: 14) {
                    ForEach(programs) { program in
                        ProgramTile(program: program, iconSize: 44, width: 92)
                            .onTapGesture(count: 2) { library.launch(program) }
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
                .fixedSize()
                Spacer()
            }
            HStack {
                Text("Changing a setting stops what runs in this environment.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if isRunning {
                    Button { library.stop(environment.id) } label: { Label("Stop", systemImage: "stop.fill") }
                }
                Button("Delete…", role: .destructive) { deleting = environment }
            }
        } header: {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox").foregroundStyle(.secondary)
                Text(verbatim: environment.displayName)
                Spacer()
                Circle().fill(isRunning ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                Text(isRunning ? "Running" : "Stopped").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { options = EnvironmentStore.options(of: prefix) }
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
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Run Benchmark") { run() }.disabled(step != nil)
                    if let step { ProgressView().controlSize(.small); Text(verbatim: step).foregroundStyle(.secondary) }
                }
                Text("Close other apps and keep the Mac on power for steady numbers. It takes about two minutes.")
                    .font(.caption).foregroundStyle(.secondary)
                if PowerState.shared.isLowPowerModeEnabled {
                    Label("Low Power Mode is on: the numbers will be lower than this Mac can do.", systemImage: "battery.25percent")
                        .foregroundStyle(.orange)
                }
            } header: { Text("Benchmark") }
            if !latest.isEmpty {
                Section("Last Results") {
                    let mac = latest.first { $0.runtime == "Mac" && $0.bench == "7-Zip multi-thread" }?.value
                    ForEach(latest) { result in
                        LabeledContent {
                            HStack {
                                Text(verbatim: "\(Int(result.value)) \(result.unit)")
                                if let base = latest.first(where: { $0.runtime == "Mac" && $0.bench == result.bench })?.value, base > 0 {
                                    Text(verbatim: "\(Int((result.value / base * 100).rounded()))%").foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                                }
                            }
                        } label: {
                            Text(verbatim: "\(result.runtime) · \(result.bench)")
                        }
                    }
                    if mac != nil {
                        Text("Percent of the Mac build. Higher is better.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Start-up") {
                let rows = library.programs.compactMap { program -> (String, Int)? in
                    let times = ((try? library.database?.launches(of: program.id)) ?? []).compactMap(\.firstWindowMs).sorted()
                    return times.isEmpty ? nil : (program.name, times[times.count / 2])
                }
                if rows.isEmpty { Text("Run a program to see how long it takes to show its window.").foregroundStyle(.secondary) }
                ForEach(rows, id: \.0) { row in
                    LabeledContent(row.0) {
                        Text("\(Double(row.1) / 1000, format: .number.precision(.fractionLength(2))) s to the first window")
                    }
                }
            }
        }
        .formStyle(.grouped)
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

/// The engine: what it is, where it came from, under which licences.
struct EngineView: View {
    private var library = Library.shared
    @State private var check: String?

    var body: some View {
        let d = library.descriptor
        Form {
            Section("Engine") {
                LabeledContent("Name") { Text(verbatim: "Mach9 \(d.version) (Wine \(d.wineVersion), FEX, DXMT, vkd3d-proton, mtld3d)") }
                LabeledContent("Signed by") { Text(verbatim: "Developer ID, team \(d.teamID)") }
                LabeledContent("Download") { Link(d.url.lastPathComponent, destination: d.url) }
                LabeledContent("SHA-256") { Text(verbatim: d.sha256).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                if let root = library.engine?.root {
                    LabeledContent("Folder") {
                        Button(root.path) { NSWorkspace.shared.activateFileViewerSelecting([root]) }.buttonStyle(.link)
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
                    if let check { Text(verbatim: check).foregroundStyle(.secondary) }
                }
            }
            Section("Licences") {
                Text("The engine is free software from its own project. Wine and parts of the graphics stack are under the GNU LGPL; their sources are listed by the engine project.")
                    .foregroundStyle(.secondary)
                Link("Licences and sources of the engine", destination: d.sourcesURL)
                Link("Mach9 project", destination: URL(string: "https://github.com/athei/mach9")!)
                Link("Wine", destination: URL(string: "https://www.winehq.org")!)
            }
        }
        .formStyle(.grouped)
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

    var body: some View {
        Form {
            Section("General") {
                Picker("Language", selection: $language) {
                    Text(verbatim: "English").tag(AppLocale.en.rawValue)
                    Text(verbatim: "Tiếng Việt").tag(AppLocale.vi.rawValue)
                }
                Picker("Appearance", selection: $theme) {
                    ForEach(ThemePreference.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .onChange(of: theme) { _, _ in ThemePreference.apply() }
                Toggle("Check for updates automatically", isOn: $autoUpdate)
                    .onChange(of: autoUpdate) { _, v in AppUpdater.automaticallyChecksForUpdates = v }
            }
            Section("Windows Programs") {
                Picker("Keep an environment up after its last program", selection: $keepServer) {
                    Text("No").tag(0)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                }
                Text("A program starts about twice as fast while its environment is still up.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("New environments: ⌘ works as Ctrl", isOn: $commandIsControl)
                Toggle("New environments: use my Documents, Downloads, Music, Pictures and Movies", isOn: $sharesFolders)
                HStack {
                    Button("Open .exe Files with ExeHarbor") { makeDefault() }
                    if let defaultAppMessage { Text(verbatim: defaultAppMessage).foregroundStyle(.secondary) }
                }
            }
            Section("Privacy") {
                Text("No account, no telemetry. ExeHarbor connects only to download the engine and components you ask for, from their publishers, and to check for its own updates.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: String(localized: "Settings", bundle: AppLocale.bundle)))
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
