import ExeHarborCore
import SwiftUI

/// One program: run it, choose its graphics, tune it, see how it went.
struct ProgramDetailView: View {
    let program: ProgramRecord
    private var library = Library.shared
    /// nil until it is first read; while it is read again, the one read before stays.
    @State private var log: Library.ProgramLog?
    @State private var logReading: Task<Void, Never>?
    @State private var name = ""
    @State private var argumentsText = ""
    @State private var shaderBytes: Int64 = 0
    @State private var removing: ProgramRecord?
    @State private var isWide = true
    @FocusState private var isFocused: Bool
    @AppStorage(AppExtension.performanceOverlay.key) private var overlayAdded = false
    @AppStorage(AppExtension.modManager.key) private var modsAdded = false

    init(program: ProgramRecord) { self.program = program }

    private var environment: EnvironmentRecord? { library.environments.first { $0.id == program.environmentID } }
    private var launches: [LaunchRecord] { (try? library.database?.launches(of: program.id)) ?? [] }
    private var launchCount: Int { (try? library.database?.launchCount(of: program.id)) ?? 0 }
    private var timedLaunches: [LaunchRecord] { (try? library.database?.timedLaunches(of: program.id)) ?? [] }
    private var isSteamGame: Bool { program.steamAppID != nil }
    /// Run by the engine's translator, where no-execute applies (UserOverrides.noExecute).
    private var is32Bit: Bool { program.architecture == "x86" && !isSteamGame }
    /// A 64-bit program that can draw with Direct3D 12, on an engine with two drivers for it. One
    /// opened here draws with Direct3D 11 or Vulkan when it has them (LaunchPlan.hidesD3D12),
    /// unless Direct3D 12 is chosen; a Steam game picks for itself.
    private var choosesDirect3D12Driver: Bool {
        let apis = program.graphicsAPIs
        guard library.descriptor.hasMullion, program.architecture != "x86", apis.contains(.direct3D12) else { return false }
        return switch program.overrides.graphics ?? .automatic {
        case _ where isSteamGame, .direct3D12: true
        case .automatic: apis.isDisjoint(with: [.direct3D10, .direct3D11, .vulkan])
        case .direct3D11, .wined3d: false
        }
    }
    private var automaticDriver: Direct3D12Driver {
        program.steamAppID.flatMap(library.compat.direct3D12Driver(steamAppID:)) ?? .vkd3d
    }
    /// A 3D program, or Steam, which starts games.
    private var drawsGames: Bool {
        !program.graphicsAPIs.isDisjoint(with: Library.threeD)
            || program.executable.lastPathComponent.lowercased() == "steam.exe" && program.company?.hasPrefix("Valve") == true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                notices
                if isWide {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 16) { settings }
                        VStack(alignment: .leading, spacing: 16) { side }.frame(width: 320)
                    }
                } else {
                    settings
                    side
                }
                troubleshooting
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 22)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 800 } action: { isWide = $0 }
        // The page itself, or the window gives the keyboard to the first field and a stray key renames the program.
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .pageBackground()
        .confirmsRemoval(of: $removing)
        .navigationTitle(Text(verbatim: program.name))
        .toolbar {
            ToolbarItemGroup {
                Button { showInFinder(program.executable) } label: { Label("Show in Finder", systemImage: "folder") }
                Menu {
                    AnotherCopyButton(program: program)
                    if let shortcut = program.shortcutPath {
                        Button("Show Mac Shortcut") { showInFinder(URL(fileURLWithPath: shortcut)) }
                    }
                    Button("Copy Report", action: copyReport).disabled(log == nil)
                    Divider()
                    Button("Remove from Library…", role: .destructive) { removing = program }
                } label: { Label("More", systemImage: "ellipsis") }
                .menuIndicator(.hidden)
            }
        }
        // A run with diagnostics shows what it found as soon as the program stops.
        .onChange(of: library.running) { _, _ in
            readLog()
            measureShaders()
        }
        .onAppear {
            isFocused = true
            readLog()
            measureShaders()
            name = program.name
            argumentsText = (program.overrides.arguments ?? program.arguments).joined(separator: " ")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 22) {
            ProgramIcon(png: program.iconPNG, size: 104).decorative()
            VStack(alignment: .leading, spacing: 6) {
                TextField("Name", text: $name)
                    .textFieldStyle(.plain).font(.system(size: 26, weight: .bold)).foregroundStyle(Palette.text)
                    .accessibilityLabel(Text("Name"))
                    .onSubmit { if !name.isEmpty, name != program.name { library.rename(program, to: name) } }
                Text(verbatim: [program.company, program.version,
                                environment.map { String(localized: "Environment: \($0.displayName)", bundle: AppLocale.bundle) }]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(Palette.mutedText).lineLimit(2)
                HStack(spacing: 7) {
                    if let architecture = program.architecture { Tag(Text(verbatim: architecture), isAccent: true) }
                    if launchCount > 0 { Tag(Text("Opened \(launchCount) times")) } else { Tag(Text("Not run yet.")) }
                    if let ms = timedLaunches.last?.firstWindowMs { Tag(Text("Window in \(seconds(ms)) s")) }
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
            let action = library.action(for: program)
            Button { library.runOrShow(program) } label: {
                Label(library.starting.contains(program.id) ? "Starting…" : action.title, systemImage: action.systemImage)
                    .font(.system(size: 15.5, weight: .semibold)).padding(.horizontal, 8).frame(height: 32)
            }
            .primaryButton().controlSize(.large)
            .disabled(library.starting.contains(program.id))
        }
        .padding(20)
        .card()
    }

    // MARK: - Notices

    @ViewBuilder private var notices: some View {
        if let name = library.compat.antiCheat(of: program) {
            notice("It uses \(name), anti-cheat with a Windows driver that cannot run on macOS. The game may not start, or may remove you from online matches.", systemImage: "exclamationmark.shield")
        }
        if PowerState.shared.isLowPowerModeEnabled {
            notice("Low Power Mode is on: the Mac slows its processor and graphics, and games run slower.", systemImage: "battery.25percent")
        }
        if drawsGames, let display = DisplayState.shared.demanding.first {
            notice("An external display is driven at \(display.pixelWidth)×\(display.pixelHeight) pixels at \(Int(display.refreshRate.rounded())) Hz. With a game running, macOS has restarted (kernel panic) at such loads: turn HiDPI off for it or lower its resolution, or play on the built-in display. In the game, Windowed Borderless keeps the display's mode as it is.", systemImage: "exclamationmark.triangle")
        }
    }

    private func notice(_ text: LocalizedStringKey, systemImage: String) -> some View {
        Label { Text(text).foregroundStyle(Palette.text) } icon: { Image(systemName: systemImage).foregroundStyle(Palette.warning) }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
    }

    // MARK: - Settings

    @ViewBuilder private var settings: some View {
        // Steam starts its games with its own command: only what reaches a game through Steam's rules file.
        if !isSteamGame { graphics }
        VStack(spacing: 0) {
            if !isSteamGame {
                SettingRow("Fast synchronization", note: "msync, smoother in most games") {
                    Toggle("Fast synchronization", isOn: overrideBinding(\.msync, default: true))
                }
                if is32Bit {
                    SettingRow("No-execute protection", note: "Faster for 32-bit programs. Some older launchers crash with it, because they run code from memory they did not make executable; ExeHarbor turns it off for a program that crashed so and then showed a window without it.") {
                        Toggle("No-execute protection", isOn: overrideBinding(\.noExecute, default: true))
                    }
                }
            }
            if choosesDirect3D12Driver {
                SettingRow("Direct3D 12 driver", note: "Mullion is new: try it when a game flickers, freezes or uses a lot of memory.") {
                    Picker("Direct3D 12 driver", selection: overrideBinding(\.direct3D12Driver)) {
                        Text("Automatic: \(automaticDriver.displayName)").tag(Direct3D12Driver?.none)
                        ForEach(Direct3D12Driver.allCases, id: \.self) { Text(verbatim: $0.displayName).tag(Direct3D12Driver?.some($0)) }
                    }
                }
            }
            SettingRow("Frame rate limit", note: "For Direct3D 10 and 11. Best when it divides the display's refresh rate: 60 or 40 at 120 Hz, 85 at 170 Hz. For Steam it applies to the games Steam starts.") {
                Picker("Frame rate limit", selection: overrideBinding(\.maxFrameRate)) {
                    Text("Off").tag(Int?.none)
                    ForEach([30, 40, 60, 85, 120], id: \.self) { Text(verbatim: "\($0) fps").tag(Int?.some($0)) }
                }
            }
            if overlayAdded {
                SettingRow("Performance Overlay", note: "Frame rate, CPU, GPU, temperature") {
                    Toggle("Performance Overlay", isOn: overrideBinding(\.metalHUD, default: false))
                }
            }
            if !isSteamGame {
                SettingRow("Processor cores", note: "How many the program is told this Mac has") {
                    Picker("Processor cores", selection: overrideBinding(\.cpuCount)) {
                        Text("All \(ProcessInfo.processInfo.processorCount)").tag(Int?.none)
                        ForEach([1, 2, 4, 6, 8], id: \.self) { Text(verbatim: "\($0)").tag(Int?.some($0)) }
                    }
                }
                SettingRow("Arguments") {
                    TextField("Arguments", text: $argumentsText, prompt: Text("none"))
                        .textFieldStyle(.roundedBorder).frame(width: 190)
                        .accessibilityLabel(Text("Arguments"))
                        .onSubmit {
                            var overrides = program.overrides
                            let parts = argumentsText.split(separator: " ").map(String.init)
                            overrides.arguments = parts.isEmpty ? nil : parts
                            library.setOverrides(overrides, for: program)
                        }
                }
            }
            Text(isSteamGame
                 ? "Steam starts this game, with the settings of Steam's page. The settings above are this game's own, and win over Steam's. Its arguments are its launch options in Steam."
                 : "Settings apply the next time it starts. msync and the core count apply when its environment starts anew.")
                .font(.system(size: 12)).foregroundStyle(Palette.mutedText)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
        }
        .padding(.horizontal, 18).padding(.top, 4)
        .card()
    }

    private var graphics: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                cardTitle("Graphics")
                Spacer()
                if !program.graphics.isEmpty {
                    Text("Found in it: \(GraphicsNames.list(program.graphicsAPIs))")
                        .font(.system(size: 12.5)).foregroundStyle(Palette.mutedText).multilineTextAlignment(.trailing)
                }
            }
            let choice = overrideBinding(\.graphics, default: .automatic)
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    GraphicsChoice(title: "Automatic", detail: "Picks for you, through Metal", value: .automatic, selection: choice)
                    GraphicsChoice(title: "Direct3D 11", detail: "DXMT, the fastest", value: .direct3D11, selection: choice)
                }
                GridRow {
                    GraphicsChoice(title: "Direct3D 12", detail: "\((program.overrides.direct3D12Driver ?? automaticDriver).displayName)", value: .direct3D12, selection: choice)
                    GraphicsChoice(title: "Most compatible", detail: "wined3d, slower", value: .wined3d, selection: choice)
                }
            }
            // Set by ExeHarbor after the engine's Direct3D 9 failed to start (Library.retriesWithWined3d).
            let wined3dNames = (program.overrides.wined3dExecutables ?? [:]).filter { $0.value == library.descriptor.folderName }.keys.sorted()
            if !wined3dNames.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Direct3D 9 through wined3d: \(wined3dNames.joined(separator: ", "))")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Text("The engine's own Direct3D 9 failed to start in these programs, so ExeHarbor gave them wined3d, which is slower. A new engine tries its own again.")
                        .font(.system(size: 12)).foregroundStyle(Palette.mutedText)
                    Button("Try the Engine's Direct3D 9 Again") {
                        var overrides = program.overrides
                        overrides.wined3dExecutables = nil
                        library.setOverrides(overrides, for: program)
                    }
                    .secondaryButton()
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .card()
    }

    // MARK: - Side

    @ViewBuilder private var side: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardTitle("How long it takes to open")
            if timedLaunches.isEmpty {
                Text("Run a program to see how long it takes to show its window.").font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
            } else {
                StartTimesChart(launches: timedLaunches, startsAtFirst: launchCount <= timedLaunches.count)
            }
            if !launches.isEmpty {
                DisclosureGroup("History") { history.padding(.top, 6) }
                    .font(.system(size: 12.5)).foregroundStyle(Palette.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .card()
        if program.isGame {
            FrameRateCard(program: program)
            SavesCard(program: program)
            if modsAdded { ModsCard(program: program) }
        }
        VStack(spacing: 0) {
            if shaderBytes > 0 {
                SettingRow("Shader Cache", note: "\(ByteCountFormatter.string(fromByteCount: shaderBytes, countStyle: .file)), makes starts faster") {
                    Button("Clear") {
                        ShaderCache.standard?.clear(library.shaderFolders(of: program))
                        measureShaders()
                    }
                    .disabled(library.isRunning(program: program))
                    .help(Text("Kept so the next start draws its first frames without compiling them again. Clear it after a graphics problem or to free space."))
                }
            }
            if let shortcut = program.shortcutPath {
                SettingRow("Mac shortcut", note: "In your Applications folder", isLast: isSteamGame) {
                    Button("Show in Finder") { showInFinder(URL(fileURLWithPath: shortcut)) }.accessibilityLabel(Text("Show Mac Shortcut"))
                }
            }
            if !isSteamGame {
                SettingRow("Something wrong?", note: "Start once with a detailed log", isLast: true) {
                    Button("Diagnose") { library.launch(program, diagnostic: true) }.accessibilityLabel(Text("Run with Diagnostics"))
                }
            }
        }
        .secondaryButton()
        .padding(.leading, 18).padding(.trailing, 14).padding(.vertical, 4)
        .card()
        Button("Remove from Library…", role: .destructive) { removing = program }
            .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.danger)
            .padding(.leading, 4)
    }

    private var history: some View {
        VStack(spacing: 6) {
            ForEach(launches) { launch in
                HStack {
                    Text(launch.startedAt, format: .dateTime.day().month().hour().minute())
                    Spacer()
                    if let ms = launch.firstWindowMs { Text("\(seconds(ms)) s") }
                    if let ended = launch.endedAt {
                        Text(Duration.seconds(ended.timeIntervalSince(launch.startedAt)), format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow))
                            .frame(minWidth: 70, alignment: .trailing)
                    }
                }
                .monospacedDigit().foregroundStyle(Palette.mutedText)
            }
        }
    }

    // MARK: - Troubleshooting

    private var troubleshooting: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                cardTitle("Troubleshooting")
                Spacer()
                Button("Copy Report", action: copyReport).disabled(log == nil)
                Button("Reload Log", action: readLog)
            }
            .secondaryButton()
            if let log {
                ForEach(log.findings, id: \.self) { FindingRow(finding: $0, environmentID: program.environmentID) }
                if log.text.isEmpty {
                    Text("The log of its last run is empty.").font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
                } else {
                    ScrollView {
                        Text(verbatim: String(log.text.suffix(6000)))
                            .font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.secondaryText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                    .frame(height: 180)
                    .background(Palette.field, in: .rect(cornerRadius: 10))
                }
            } else {
                // Nine lines fill the log's own box; the gutter stands for the thread number Wine starts a line with.
                SkeletonCode(lines: 9)
                    .frame(height: 180)
                    .background(Palette.field, in: .rect(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .card()
    }

    // MARK: - Parts

    private func cardTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
    }

    private func seconds(_ ms: Int) -> String {
        (Double(ms) / 1000).formatted(.number.precision(.fractionLength(1)).locale(AppLocale.selected.locale))
    }

    private func showInFinder(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    private func copyReport() {
        // A Steam game runs with Steam's command, and writes to Steam's log.
        let planned = isSteamGame ? library.steamClient(in: program.environmentID) ?? program : program
        let report = DiagnosticReport.make(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                                           engine: library.descriptor, plan: library.plan(for: planned), log: log?.text ?? "")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    private func readLog() {
        logReading?.cancel()
        logReading = Task {
            let read = await library.log(of: program)
            // Another read may have begun meanwhile; its log is newer.
            if !Task.isCancelled { log = read }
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

    /// For a setting whose own first choice is "not set".
    private func overrideBinding<T>(_ key: WritableKeyPath<UserOverrides, T?>) -> Binding<T?> {
        Binding(get: { program.overrides[keyPath: key] }, set: { newValue in
            var overrides = program.overrides
            overrides[keyPath: key] = newValue
            library.setOverrides(overrides, for: program)
        })
    }
}

/// A setting on a card: its name, what it does, and its control at the end of the line.
private struct SettingRow<Control: View>: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey?
    let isLast: Bool
    let control: Control

    init(_ title: LocalizedStringKey, note: LocalizedStringKey? = nil, isLast: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.note = note
        self.isLast = isLast
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                if let note { Text(note).font(.system(size: 12)).foregroundStyle(Palette.mutedText).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            // The control names itself for VoiceOver; its label is the title beside it.
            control.labelsHidden().fixedSize().buttonBorderShape(.capsule)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) { if !isLast { Rectangle().fill(Palette.cardLine).frame(height: 1) } }
    }
}

/// One way to draw, in plain words, with the part of the engine that does it below.
private struct GraphicsChoice: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let value: GraphicsBackend
    @Binding var selection: GraphicsBackend

    private var isSelected: Bool { selection == value }

    var body: some View {
        Button { selection = value } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Palette.accentText : Palette.mutedText)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(detail).font(.system(size: 12)).foregroundStyle(Palette.mutedText)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(isSelected ? Palette.accentSoft : Palette.field, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(isSelected ? Palette.accentText : Palette.cardLine, lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Seconds to the first window of the latest starts, oldest first; the last one stands out.
private struct StartTimesChart: View {
    let launches: [LaunchRecord]
    /// The first bar is the program's first start of all.
    let startsAtFirst: Bool
    @Environment(\.locale) private var locale

    private var longest: Int { max(1, launches.compactMap(\.firstWindowMs).max() ?? 1) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 9) {
                ForEach(Array(launches.enumerated()), id: \.offset) { index, launch in
                    let ms = launch.firstWindowMs ?? 0, isLast = index == launches.count - 1
                    VStack(spacing: 5) {
                        if isLast || index == 0 {
                            Text(verbatim: "\(seconds(ms)) s").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(isLast ? Palette.accentText : Palette.mutedText).fixedSize()
                        }
                        RoundedRectangle(cornerRadius: 7).fill(isLast ? Palette.accent : Palette.bar)
                            .frame(maxWidth: 40).frame(height: max(6, 92 * CGFloat(ms) / CGFloat(longest)))
                    }
                    .frame(maxWidth: .infinity)
                    .help(Text(verbatim: "\(launch.startedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))): \(seconds(ms)) s"))
                }
            }
            .frame(height: 120, alignment: .bottom)
            HStack {
                if launches.count > 1, let first = launches.first {
                    if startsAtFirst { Text("first start") } else { Text(verbatim: LastRun.text(first.startedAt, locale: locale)) }
                }
                Spacer()
                if let last = launches.last { Text(verbatim: LastRun.text(last.startedAt, locale: locale)) }
            }
            .font(.system(size: 12)).foregroundStyle(Palette.mutedText)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Seconds to the window in the latest starts, oldest first"))
        .accessibilityValue(Text(verbatim: launches.compactMap(\.firstWindowMs).map(seconds).joined(separator: ", ")))
    }

    private func seconds(_ ms: Int) -> String {
        (Double(ms) / 1000).formatted(.number.precision(.fractionLength(1)).locale(locale))
    }
}
