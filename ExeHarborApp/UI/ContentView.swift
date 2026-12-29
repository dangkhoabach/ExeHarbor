import ExeHarborCore
import SwiftUI

/// Sidebar + page, in the app's colours. Until the engine is ready
/// every page is the first-run screen.
struct ContentView: View {
    @Bindable private var navigation = AppNavigationState.shared
    @Bindable private var library = Library.shared
    @Bindable private var whisky = WhiskyImport.shared
    // A sheet on macOS does not get the window's `\.locale` override: passed on by hand.
    @Environment(\.locale) private var locale

    private var selection: SidebarSection { navigation.sidebarSelection ?? .programs }

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 216)
        } detail: {
            Group {
                if library.engineState != .ready && selection != .settings {
                    OnboardingView()
                } else {
                    page
                }
            }
            .id(selection)
            // The whole column, not the page's own size: a page in a
            // NavigationStack is only as tall as its content, which put the
            // banner (then a safe-area inset) in the middle of the window.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { ActivityBanner() }
        }
        .frame(minWidth: 820, minHeight: 540)
        .toggleStyle(AccentSwitch())
        .sheet(item: $library.inspection) { InspectionSheet(inspection: $0).environment(\.locale, locale) }
        .sheet(isPresented: $whisky.isPresented) { ImportView(model: whisky).environment(\.locale, locale) }
        .alert("Something went wrong", isPresented: Binding(get: { library.errorMessage != nil },
                                                            set: { if !$0 { library.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: library.errorMessage ?? "")
        }
        .alert("This game's anti-cheat cannot work on a Mac", isPresented: Binding(get: { library.antiCheatWarning != nil },
                                                                                  set: { if !$0 { library.antiCheatWarning = nil } }),
               presenting: library.antiCheatWarning) { warning in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Run Anyway") { library.launch(library.acceptAntiCheat(of: warning.program)) }
        } message: { warning in
            Text("\(warning.program.name) uses \(warning.antiCheat), anti-cheat with a Windows driver that cannot run on macOS. The game may not start, or may remove you from online matches. Before you play with your account, ask the game's publisher whether they allow it on a Mac.")
        }
    }

    @ViewBuilder
    private var page: some View {
        switch selection {
        case .programs: ProgramsView()
        case .running: RunningView()
        case .environments: EnvironmentsView()
        case .performance: PerformanceView()
        case .extensions: ExtensionsView()
        case .engine: EngineView()
        case .settings: SettingsView()
        }
    }
}

/// Long work in progress, floating at the bottom of the page.
struct ActivityBanner: View {
    private var library = Library.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Animated here only: on the page, it would animate the toolbar too.
        VStack {
            if let activity = library.activity { banner(activity) }
        }
        .animation(.snappy, value: library.activity)
    }

    private func banner(_ activity: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(verbatim: activity).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }
}

/// The first run: say what will be downloaded, then do it.
struct OnboardingView: View {
    private var library = Library.shared

    /// With an earlier engine on this Mac the screen asks for the update instead.
    private var title: LocalizedStringKey { library.replacesEarlierEngine ? "An Engine Update" : "Welcome to ExeHarbor" }
    private var introduction: LocalizedStringKey {
        library.replacesEarlierEngine
            ? "This version of ExeHarbor runs with a newer engine: it starts programs the earlier one could not, and some run faster. It is downloaded once from its own project and checked before it is used. Your programs and environments are kept. Windows programs that are still running close when it is ready."
            : "ExeHarbor runs Windows programs with an engine built for Apple silicon: Wine with FEX, no Rosetta. It is downloaded once from its own project and checked before it is used."
    }
    private var download: LocalizedStringKey { library.replacesEarlierEngine ? "Update the Engine" : "Download the Engine" }
    private var preparing: LocalizedStringKey {
        library.replacesEarlierEngine
            ? "Preparing Windows for the new engine (about 30 seconds, once)…"
            : "Preparing the first Windows environment (about 30 seconds, once)…"
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text(title).font(.title.bold()).foregroundStyle(Palette.text)
            Text(introduction)
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: 520)
            state
            Text("A Windows program runs with your user's rights on this Mac. Run only programs you trust.")
                .font(.callout)
                .foregroundStyle(Palette.mutedText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
                .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }

    @ViewBuilder
    private var state: some View {
        switch library.engineState {
        case .checking:
            ProgressView()
        case .missing:
            VStack(spacing: 8) {
                Button(download) { library.installEngine() }
                    .primaryButton()
                    .controlSize(.large)
                Text("Mach9 \(library.descriptor.version) · \(ByteCountFormatter.string(fromByteCount: library.descriptor.byteCount, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(Palette.mutedText)
            }
        case .installing(let step):
            VStack(spacing: 8) {
                switch step {
                case .downloading(let fraction):
                    ProgressView(value: fraction) { Text("Downloading the engine…") }
                case .verifying:
                    ProgressView { Text("Checking the download…") }
                case .unpacking:
                    ProgressView { Text("Unpacking…") }
                case .checkingSignature:
                    ProgressView { Text("Checking the signature…") }
                }
            }
            .tint(Palette.accent)
            .frame(width: 320)
        case .preparing:
            ProgressView { Text(preparing) }
                .frame(width: 420)
        case .ready:
            EmptyView()
        case .failed(let message):
            VStack(spacing: 8) {
                Text(verbatim: message).foregroundStyle(Palette.danger).multilineTextAlignment(.center)
                Button("Try Again") { library.installEngine() }
            }
            .frame(maxWidth: 520)
        }
    }
}
