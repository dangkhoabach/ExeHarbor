import ExeHarborCore
import SwiftUI

/// The library: what runs, in the harbor, then every program as a card with its
/// own icon and a button that runs it. Drop a .exe or .msi anywhere on it to add
/// one. As in Finder, a click selects a card and a double click runs it; its page
/// opens from the arrow, its menu, Return or ⌘I.
struct ProgramsView: View {
    private var library = Library.shared
    @AppStorage(ProgramOrder.key) private var order = ProgramOrder.recent
    @State private var selected: ProgramRecord.ID?
    @Bindable private var navigation = AppNavigationState.shared
    @State private var isTargeted = false
    @State private var search = ""
    @State private var removing: ProgramRecord?
    @State private var height: CGFloat = 0
    @FocusState private var gridFocused: Bool
    @AppStorage("whisky.hidesInvitation") private var hidesInvitation = false

    private var shown: [ProgramRecord] {
        search.isEmpty ? library.programs : library.programs.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack(path: $navigation.programPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HarborView()
                    if !library.programs.isEmpty { programs } else if !hidesInvitation, WhiskyImport.leftTraces { invitation }
                    DropArea(isTargeted: isTargeted, isLibraryEmpty: library.programs.isEmpty)
                }
                .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 22)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            // A click beside the cards clears the selection, as in Finder.
            .contentShape(Rectangle())
            .onTapGesture { selected = nil }
            .focusable()
            .focused($gridFocused)
            .focusEffectDisabled()
            .onKeyPress(.return) { openSelected() }
            .onKeyPress("i", phases: .down) { press in
                press.modifiers == .command ? openSelected() : .ignored
            }
            .pageBackground()
            .searchable(text: $search, placement: .toolbar, prompt: Text("Search programs"))
            .confirmsRemoval(of: $removing)
            .navigationDestination(for: ProgramPage.self) { page in
                switch page {
                case .program(let id):
                    if let program = library.programs.first(where: { $0.id == id }) { ProgramDetailView(program: program) }
                case .frameSessions(let id):
                    if let program = library.programs.first(where: { $0.id == id }) { FrameSessionsView(program: program) }
                case .saves(let id):
                    if let program = library.programs.first(where: { $0.id == id }) { SavesView(program: program) }
                case .mods(let id):
                    if let program = library.programs.first(where: { $0.id == id }) { ModsView(program: program) }
                }
            }
            .navigationTitle(Text(verbatim: String(localized: "Programs", bundle: AppLocale.bundle)))
            .toolbar {
                ToolbarItem {
                    Button { OpenPanel.choose() } label: {
                        Label("Open .exe", systemImage: "plus").labelStyle(.titleAndIcon)
                    }
                    .primaryButton()
                    .help(Text("Open Windows Program…"))
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(SupportedFiles.accepts)
            files.forEach(library.open)
            return !files.isEmpty
        } isTargeted: { isTargeted = $0 }
    }

    /// For someone who comes from Whisky and has no program here yet.
    private var invitation: some View {
        HStack(spacing: 14) {
            Image(systemName: "shippingbox").font(.system(size: 22)).foregroundStyle(Palette.accentText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Coming from Whisky?").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                Text("Bring your programs and saves with you.").font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Import from Whisky…") { WhiskyImport.shared.present() }.secondaryButton()
            Button { hidesInvitation = true } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Palette.mutedText).help(Text("Hide")).accessibilityLabel(Text("Hide"))
        }
        .padding(.vertical, 13).padding(.leading, 16).padding(.trailing, 10)
        .card()
    }

    @ViewBuilder private var programs: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("All programs").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text(shown.count, format: .number).font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
                Spacer()
                Picker("Sort By", selection: $order) {
                    ForEach(ProgramOrder.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).tint(Palette.segment).labelsHidden().controlSize(.large).fixedSize()
            }
            if shown.isEmpty {
                Text("No program has “\(search)” in its name.").foregroundStyle(Palette.mutedText)
            }
            ForEach(Array(order.groups(shown).enumerated()), id: \.offset) { _, group in
                if let title = group.title {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.mutedText).padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) {
                    ForEach(group.programs) { card($0) }
                }
            }
        }
    }

    private func card(_ program: ProgramRecord) -> some View {
        ProgramCard(program: program, isSelected: selected == program.id) { navigation.programPath.append(.program(program.id)) }
            .onTapGesture(count: 2) { library.runOrShow(program) }
            .simultaneousGesture(TapGesture().onEnded {
                selected = program.id
                gridFocused = true
            })
            .contextMenu {
                ProgramMenu(program: program, removing: $removing) { navigation.programPath.append(.program(program.id)) }
            }
    }

    private func openSelected() -> KeyPress.Result {
        guard let selected, shown.contains(where: { $0.id == selected }) else { return .ignored }
        navigation.programPath.append(.program(selected))
        return .handled
    }
}

/// Where a file can be dropped; the whole page takes it, this says so. It fills what the library leaves free.
private struct DropArea: View {
    let isTargeted: Bool
    let isLibraryEmpty: Bool

    var body: some View {
        VStack(spacing: 12) {
            if isLibraryEmpty {
                Text("No programs yet").font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
            }
            HStack(spacing: 12) {
                Image(systemName: "arrow.down").foregroundStyle(Palette.accentText).accessibilityHidden(true)
                Text("Drop a Windows program or installer here").foregroundStyle(Palette.mutedText)
            }
            if isLibraryEmpty {
                Text("You can also open one from Finder, or choose File › Open Windows Program…")
                    .foregroundStyle(Palette.mutedText).multilineTextAlignment(.center)
                Button("Open Windows Program…") { OpenPanel.choose() }.secondaryButton()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 84, maxHeight: .infinity)
        .background(isTargeted ? Palette.accentSoft : .clear, in: .rect(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(isTargeted ? Palette.accentText : Palette.line, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
        }
    }
}

/// A program of the library: its icon and name, what it is and when it last ran, and a button that
/// runs it. Started and still without a window, it says so over a dimmed icon.
private struct ProgramCard: View {
    let program: ProgramRecord
    let isSelected: Bool
    let open: () -> Void
    private var library = Library.shared
    @Environment(\.locale) private var locale
    @State private var isHovered = false

    init(program: ProgramRecord, isSelected: Bool, open: @escaping () -> Void) {
        self.program = program
        self.isSelected = isSelected
        self.open = open
    }

    private var isStarting: Bool { library.starting.contains(program.id) }
    private var isRunning: Bool { library.isRunning(program: program) }
    private var action: ProgramAction { library.action(for: program) }

    var body: some View {
        HStack(spacing: 13) {
            ProgramIcon(png: program.iconPNG, size: 52)
                .opacity(isStarting ? 0.45 : 1)
                .overlay { if isStarting { ProgressView().controlSize(.small) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: program.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                state.font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if isHovered || isSelected {
                Button(action: open) {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).frame(width: 24, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Palette.mutedText)
                .help(Text("Settings…"))
            }
            Button { library.runOrShow(program) } label: {
                Image(systemName: action.systemImage).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.accentText).frame(width: 18, height: 22)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .disabled(isStarting)
            .help(Text(action.title))
        }
        .padding(12)
        .card()
        .overlay { if isSelected { RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.accentText, lineWidth: 2) } }
        .contentShape(.rect(cornerRadius: 16))
        .onHover { isHovered = $0 }
        // One element for VoiceOver: the name, whether it runs, and what its buttons do as its actions.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: program.name))
        .accessibilityValue(state)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: Text(action.title)) { library.runOrShow(program) }
        .accessibilityAction(named: Text("Settings…"), open)
    }

    private var state: Text {
        if isStarting { return Text("Starting…") }
        return isRunning ? Text("Running") : Text(verbatim: program.summary(locale: locale))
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

/// A program's icon and name in its environment; the caller decides what a click
/// does. Started and still without a window, it shows a spinner over a dimmed
/// icon and says so.
struct ProgramTile: View {
    let program: ProgramRecord
    private var library = Library.shared

    init(program: ProgramRecord) { self.program = program }

    private var isStarting: Bool { library.starting.contains(program.id) }
    private var isRunning: Bool { library.isRunning(program: program) }
    private var action: ProgramAction { library.action(for: program) }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                ProgramIcon(png: program.iconPNG, size: 44)
                    .opacity(isStarting ? 0.45 : 1)
                    .overlay { if isStarting { ProgressView().controlSize(.small) } }
                    .padding(6)
                if isRunning, !isStarting {
                    Circle().fill(Palette.accent).frame(width: 12, height: 12).overlay(Circle().stroke(Palette.card, lineWidth: 2))
                        .padding(4)
                }
            }
            Text(verbatim: program.name).font(.callout).multilineTextAlignment(.center).lineLimit(2)
                .foregroundStyle(Palette.text)
            if isStarting {
                Text("Starting…").font(.caption).foregroundStyle(Palette.mutedText)
            }
        }
        .frame(width: 92)
        .contentShape(Rectangle())
        // One element for VoiceOver: the name, whether it runs, and Run as its action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: program.name))
        .accessibilityValue(isStarting ? Text("Starting…") : isRunning ? Text("Running") : Text(verbatim: ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(action.title)) { library.runOrShow(program) }
    }
}

/// Starts a program that already runs once more; nothing while it does not run.
struct AnotherCopyButton: View {
    let program: ProgramRecord

    var body: some View {
        if program.opensMoreThanOnce, Library.shared.isRunning(program: program) {
            Button("Open Another Copy") { Library.shared.launch(program) }
        }
    }
}

struct ProgramMenu: View {
    let program: ProgramRecord
    @Binding var removing: ProgramRecord?
    /// Opens the program's page, where there is one to open.
    var openSettings: (() -> Void)?

    var body: some View {
        Button(Library.shared.action(for: program).title) { Library.shared.runOrShow(program) }
        AnotherCopyButton(program: program)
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
            if ModKeeper.shared.isDeployed(for: program) { Text("Its mods are taken out of the game first, and deleted.") }
            if program.steamAppID != nil {
                Text("Its Mac shortcut and compiled shaders are removed. The game stays installed in Steam, and comes back here only if Steam installs it again.")
            } else {
                Text("Its Mac shortcut and compiled shaders are removed. The program stays installed in its environment, with its files on drive C:; deleting the environment in Environments removes those.")
            }
        }
    }
}

/// One thing the log says went wrong, with the fix when there is one.
struct FindingRow: View {
    let finding: LogFinding
    let environmentID: UUID

    var body: some View {
        HStack {
            Label { text } icon: { Image(systemName: "stethoscope").foregroundStyle(Palette.warning) }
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
