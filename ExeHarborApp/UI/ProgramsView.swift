import ExeHarborCore
import SwiftUI

/// The library: every program as a tile with its own icon. Drop a .exe or
/// .msi anywhere on it to add one. As in Finder, a click selects a tile and a
/// double click runs it; its page opens from its menu, Return or ⌘I.
struct ProgramsView: View {
    private var library = Library.shared
    @State private var selected: ProgramRecord.ID?
    @State private var path: [ProgramRecord.ID] = []
    @State private var isTargeted = false
    @State private var search = ""
    @State private var removing: ProgramRecord?
    @FocusState private var gridFocused: Bool

    private var shown: [ProgramRecord] {
        search.isEmpty ? library.programs : library.programs.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if library.programs.isEmpty {
                    ContentUnavailableView {
                        Label("No programs yet", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Drop a Windows program or installer here, open one from Finder, or choose File › Open Windows Program….")
                    } actions: {
                        Button("Open Windows Program…") { OpenPanel.choose() }
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 18)], spacing: 22) {
                            ForEach(shown) { program in
                                ProgramTile(program: program, isSelected: selected == program.id)
                                    .onTapGesture(count: 2) { library.launch(program) }
                                    .simultaneousGesture(TapGesture().onEnded {
                                        selected = program.id
                                        gridFocused = true
                                    })
                                    .contextMenu {
                                        ProgramMenu(program: program, removing: $removing) { path.append(program.id) }
                                    }
                            }
                        }
                        .padding(22)
                        .frame(maxWidth: .infinity, minHeight: 0, alignment: .top)
                    }
                    // A click beside the tiles clears the selection, as in Finder.
                    .contentShape(Rectangle())
                    .onTapGesture { selected = nil }
                    .focusable()
                    .focused($gridFocused)
                    .focusEffectDisabled()
                    .onKeyPress(.return) { openSelected() }
                    .onKeyPress("i", phases: .down) { press in
                        press.modifiers == .command ? openSelected() : .ignored
                    }
                    .searchable(text: $search, placement: .toolbar)
                    .confirmsRemoval(of: $removing)
                }
            }
            .navigationDestination(for: ProgramRecord.ID.self) { id in
                if let program = library.programs.first(where: { $0.id == id }) {
                    ProgramDetailView(program: program)
                }
            }
            .navigationTitle(Text(verbatim: String(localized: "Programs", bundle: AppLocale.bundle)))
            .toolbar {
                ToolbarItem {
                    Button { OpenPanel.choose() } label: { Label("Open Windows Program…", systemImage: "plus") }
                }
            }
        }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).padding(6)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(SupportedFiles.accepts)
            files.forEach(library.open)
            return !files.isEmpty
        } isTargeted: { isTargeted = $0 }
    }

    private func openSelected() -> KeyPress.Result {
        guard let selected, shown.contains(where: { $0.id == selected }) else { return .ignored }
        path.append(selected)
        return .handled
    }
}

struct ProgramIcon: View {
    let png: Data?
    var size: CGFloat = 64

    var body: some View {
        if let png, let image = NSImage(data: png) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "macwindow").resizable().scaledToFit().foregroundStyle(.secondary)
                .frame(width: size * 0.8, height: size * 0.8).frame(width: size, height: size)
        }
    }
}

extension ProgramIcon {
    /// The name next to it says the same; VoiceOver reads it once.
    func decorative() -> some View { accessibilityHidden(true) }
}

/// A program's icon and name; the caller decides what a click does. Selected,
/// it looks like a selected icon in Finder; started and still without a
/// window, it shows a spinner over a dimmed icon and says so.
struct ProgramTile: View {
    let program: ProgramRecord
    let isSelected: Bool
    let iconSize: CGFloat
    let width: CGFloat
    private var library = Library.shared

    init(program: ProgramRecord, isSelected: Bool = false, iconSize: CGFloat = 64, width: CGFloat = 120) {
        self.program = program
        self.isSelected = isSelected
        self.iconSize = iconSize
        self.width = width
    }

    private var isStarting: Bool { library.starting.contains(program.id) }
    private var isRunning: Bool { library.isRunning(program: program) }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                ProgramIcon(png: program.iconPNG, size: iconSize)
                    .opacity(isStarting ? 0.45 : 1)
                    .overlay { if isStarting { ProgressView().controlSize(.small) } }
                    .padding(6)
                    .background(isSelected ? Color.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                if isRunning, !isStarting {
                    Circle().fill(.green).frame(width: 12, height: 12).overlay(Circle().stroke(.background, lineWidth: 2))
                        .padding(4)
                }
            }
            Text(verbatim: program.name).font(.callout).multilineTextAlignment(.center).lineLimit(2)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(isSelected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
            if isStarting {
                Text("Starting…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
        // One element for VoiceOver: the name, whether it runs, and Run as its action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: program.name))
        .accessibilityValue(isStarting ? Text("Starting…") : isRunning ? Text("Running") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: Text("Run")) { library.launch(program) }
    }
}

struct ProgramMenu: View {
    let program: ProgramRecord
    @Binding var removing: ProgramRecord?
    /// Opens the program's page, where there is one to open.
    var openSettings: (() -> Void)?

    var body: some View {
        Button("Run") { Library.shared.launch(program) }
        if let openSettings {
            Button("Settings…", action: openSettings)
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([program.executable]) }
        if let shortcut = program.shortcutPath {
            Button("Show Mac Shortcut") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: shortcut)]) }
        }
        Divider()
        Button("Remove from Library…", role: .destructive) { removing = program }
    }
}

extension View {
    /// Asks before a program leaves the library, and says what that removes and what it leaves.
    func confirmsRemoval(of removing: Binding<ProgramRecord?>) -> some View {
        confirmationDialog(Text("Remove this program from the library?"),
                           isPresented: Binding(get: { removing.wrappedValue != nil }, set: { if !$0 { removing.wrappedValue = nil } }),
                           presenting: removing.wrappedValue) { program in
            Button("Remove \(program.name) from Library", role: .destructive) { Library.shared.remove(program) }
        } message: { program in
            if program.steamAppID != nil {
                Text("Its Mac shortcut and compiled shaders are removed. The game stays installed in Steam, and comes back here only if Steam installs it again.")
            } else {
                Text("Its Mac shortcut and compiled shaders are removed. The program stays installed in its environment, with its files on drive C:; deleting the environment in Environments removes those.")
            }
        }
    }
}

/// One program: run it, tune it, see how it went.
struct ProgramDetailView: View {
    let program: ProgramRecord
    private var library = Library.shared
    @State private var log = ""
    @State private var name = ""
    @State private var argumentsText = ""
    @State private var shaderBytes: Int64 = 0
    @State private var removing: ProgramRecord?
    @AppStorage(AppExtension.performanceOverlay.key) private var overlayAdded = false

    init(program: ProgramRecord) { self.program = program }

    private var environment: EnvironmentRecord? { library.environments.first { $0.id == program.environmentID } }
    private var launches: [LaunchRecord] { (try? library.database?.launches(of: program.id)) ?? [] }
    private var findings: [LogFinding] { LogExplainer.findings(in: log) }
    private var isSteamGame: Bool { program.steamAppID != nil }
    /// Run by the engine's translator, where no-execute applies (UserOverrides.noExecute).
    private var is32Bit: Bool { program.architecture == "x86" && !isSteamGame }
    /// A 3D program, or Steam, which starts games.
    private var drawsGames: Bool {
        !program.graphicsAPIs.isDisjoint(with: Library.threeD)
            || program.executable.lastPathComponent.lowercased() == "steam.exe" && program.company?.hasPrefix("Valve") == true
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    ProgramIcon(png: program.iconPNG, size: 72).decorative()
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("Name", text: $name)
                            .textFieldStyle(.plain).font(.title2.bold())
                            .labelsHidden()   // in a grouped Form the title would become a label beside the name
                            .onSubmit { if !name.isEmpty, name != program.name { library.rename(program, to: name) } }
                        Text(verbatim: [program.company, program.version, program.architecture].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                        if let environment {
                            Text("Environment: \(environment.displayName)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Run") { library.launch(program) }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
            Section("Performance") {
                if PowerState.shared.isLowPowerModeEnabled {
                    Label("Low Power Mode is on: the Mac slows its processor and graphics, and games run slower.", systemImage: "battery.25percent")
                        .foregroundStyle(.orange)
                }
                if drawsGames, let display = DisplayState.shared.demanding.first {
                    Label("An external display is driven at \(display.pixelWidth)×\(display.pixelHeight) pixels at \(Int(display.refreshRate.rounded())) Hz. With a game running, macOS has restarted (kernel panic) at such loads: turn HiDPI off for it or lower its resolution, or play on the built-in display. In the game, Windowed Borderless keeps the display's mode as it is.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                // Steam starts its games with its own command: only what reaches a game through Steam's rules file.
                if !isSteamGame {
                    Picker("Direct3D", selection: overrideBinding(\.graphics, default: .automatic)) {
                        Text("Automatic (Metal)").tag(GraphicsBackend.automatic)
                        Text("Direct3D 11 (DXMT, fastest)").tag(GraphicsBackend.direct3D11)
                        Text("Direct3D 12 (vkd3d-proton)").tag(GraphicsBackend.direct3D12)
                        Text("wined3d (most compatible, slower)").tag(GraphicsBackend.wined3d)
                    }
                    Toggle("Fast synchronization (msync)", isOn: overrideBinding(\.msync, default: true))
                    if is32Bit {
                        Toggle("No-execute protection (faster for 32-bit programs)", isOn: overrideBinding(\.noExecute, default: true))
                    }
                    Picker("Processor cores reported", selection: overrideBinding(\.cpuCount, default: nil)) {
                        Text("All").tag(Int?.none)
                        ForEach([1, 2, 4, 6, 8], id: \.self) { Text(verbatim: "\($0)").tag(Int?.some($0)) }
                    }
                }
                Picker("Frame rate limit", selection: overrideBinding(\.maxFrameRate, default: nil)) {
                    Text("Off").tag(Int?.none)
                    ForEach([30, 40, 60, 85, 120], id: \.self) { Text(verbatim: "\($0) fps").tag(Int?.some($0)) }
                }
                if overlayAdded {
                    Toggle("Show the Performance Overlay (frame rate, CPU, GPU, temperature)", isOn: overrideBinding(\.metalHUD, default: false))
                }
                if !isSteamGame {
                    TextField("Arguments", text: $argumentsText)
                        .onSubmit {
                            var overrides = program.overrides
                            let parts = argumentsText.split(separator: " ").map(String.init)
                            overrides.arguments = parts.isEmpty ? nil : parts
                            library.setOverrides(overrides, for: program)
                        }
                }
                if !program.graphics.isEmpty {
                    LabeledContent("Detected graphics") {
                        Text(verbatim: GraphicsNames.list(program.graphicsAPIs))
                    }
                }
                Text("The frame rate limit applies to Direct3D 10 and 11 and should divide the display's refresh rate: 60 or 40 at 120 Hz, 85 at 170 Hz. For Steam it applies to the games Steam starts.")
                    .font(.caption).foregroundStyle(.secondary)
                if isSteamGame {
                    Text("Steam starts this game, with the settings of Steam's page. The frame rate limit and the overlay here are this game's own, and win over Steam's. Its arguments are its launch options in Steam.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Settings apply the next time it starts. msync and the core count apply when its environment starts anew.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if is32Bit {
                    Text("Some older launchers crash with no-execute protection, because they run code from memory they did not make executable. ExeHarbor turns it off for a program that crashed so and then showed a window without it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                // Set by ExeHarbor after the engine's Direct3D 9 failed to start (Library.retriesWithWined3d).
                let wined3dNames = (program.overrides.wined3dExecutables ?? [:]).filter { $0.value == library.descriptor.folderName }.keys.sorted()
                if !wined3dNames.isEmpty {
                    LabeledContent("Direct3D 9 through wined3d") { Text(verbatim: wined3dNames.joined(separator: ", ")) }
                    Text("The engine's own Direct3D 9 failed to start in these programs, so ExeHarbor gave them wined3d, which is slower. A new engine tries its own again.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Try the Engine's Direct3D 9 Again") {
                        var overrides = program.overrides
                        overrides.wined3dExecutables = nil
                        library.setOverrides(overrides, for: program)
                    }
                }
            }
            if shaderBytes > 0 {
                Section("Shader Cache") {
                    LabeledContent("Compiled shaders") {
                        HStack {
                            Text(ByteCountFormatter.string(fromByteCount: shaderBytes, countStyle: .file))
                            Button("Clear") {
                                ShaderCache.standard?.clear(library.shaderFolders(of: program))
                                measureShaders()
                            }
                            .disabled(library.isRunning(program: program))
                        }
                    }
                    Text("Kept so the next start draws its first frames without compiling them again. Clear it after a graphics problem or to free space.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("History") {
                if launches.isEmpty {
                    Text("Not run yet.").foregroundStyle(.secondary)
                }
                ForEach(launches) { launch in
                    HStack {
                        Text(launch.startedAt, format: .dateTime.day().month().hour().minute())
                        Spacer()
                        if let ms = launch.firstWindowMs {
                            Text("Window in \(Double(ms) / 1000, format: .number.precision(.fractionLength(2))) s").foregroundStyle(.secondary)
                        }
                        if let ended = launch.endedAt {
                            Text(Duration.seconds(ended.timeIntervalSince(launch.startedAt)), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Troubleshooting") {
                ForEach(findings, id: \.self) { FindingRow(finding: $0, environmentID: program.environmentID) }
                HStack {
                    if !isSteamGame {
                        Button("Run with Diagnostics") { library.launch(program, diagnostic: true) }
                    }
                    Button("Copy Report") {
                        // A Steam game runs with Steam's command, and writes to Steam's log.
                        let planned = isSteamGame ? library.steamClient(in: program.environmentID) ?? program : program
                        let report = DiagnosticReport.make(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                                                           engine: library.descriptor, plan: library.plan(for: planned), log: log)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                    }
                    Button("Reload Log") { log = library.log(of: program) }
                }
                if !log.isEmpty {
                    ScrollView {
                        Text(verbatim: String(log.suffix(6000)))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 180)
                }
            }
            Section {
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([program.executable]) }
                    if let shortcut = program.shortcutPath {
                        Button("Show Mac Shortcut") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: shortcut)]) }
                    }
                    Spacer()
                    Button("Remove from Library…", role: .destructive) { removing = program }
                }
            }
        }
        .formStyle(.grouped)
        .confirmsRemoval(of: $removing)
        .navigationTitle(Text(verbatim: program.name))
        // A run with diagnostics shows what it found as soon as the program stops.
        .onChange(of: library.running) { _, _ in
            log = library.log(of: program)
            measureShaders()
        }
        .onAppear {
            log = library.log(of: program)
            measureShaders()
            name = program.name
            argumentsText = (program.overrides.arguments ?? program.arguments).joined(separator: " ")
        }
    }

    private func measureShaders() {
        let folders = library.shaderFolders(of: program)
        Task.detached {
            let bytes = ShaderCache.standard?.size(of: folders) ?? 0
            await MainActor.run { shaderBytes = bytes }
        }
    }

    private func overrideBinding<T: Equatable>(_ key: WritableKeyPath<UserOverrides, T?>, default value: T) -> Binding<T> {
        Binding(get: { program.overrides[keyPath: key] ?? value }, set: { newValue in
            var overrides = program.overrides
            overrides[keyPath: key] = newValue == value ? nil : newValue
            library.setOverrides(overrides, for: program)
        })
    }

    private func overrideBinding(_ key: WritableKeyPath<UserOverrides, Int?>, default value: Int?) -> Binding<Int?> {
        Binding(get: { program.overrides[keyPath: key] }, set: { newValue in
            var overrides = program.overrides
            overrides[keyPath: key] = newValue
            library.setOverrides(overrides, for: program)
        })
    }
}

/// One thing the log says went wrong, with the fix when there is one.
struct FindingRow: View {
    let finding: LogFinding
    let environmentID: UUID

    var body: some View {
        HStack {
            Label { text } icon: { Image(systemName: "stethoscope").foregroundStyle(.orange) }
            Spacer()
            if let fix = finding.fix {
                Button("Install \(fix.displayName)") { Library.shared.install(fix, in: environmentID) }
            }
        }
    }

    private var text: Text {
        switch finding {
        case .missingDLL(let dll): Text("\(dll) is missing.")
        case .needsWineMono: Text("It needs .NET Framework (Wine Mono).")
        case .needsGecko: Text("It needs Wine Gecko to show web pages.")
        case .usesPowerShell: Text("It calls PowerShell, which Wine only imitates; an installer may stop because of it.")
        case .crashed(let what): Text("It crashed: \(what)")
        case .blankChromium: Text("Its window stays empty (Chromium).")
        }
    }
}
