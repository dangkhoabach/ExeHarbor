import ExeHarborCore
import SwiftUI

/// Sidebar + page, styled like the sibling apps. Until the engine is ready
/// every page is the first-run screen.
struct ContentView: View {
    @Bindable private var navigation = AppNavigationState.shared
    @Bindable private var library = Library.shared
    @FocusState private var sidebarFocused: Bool

    private var selection: SidebarSection { navigation.sidebarSelection ?? .programs }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selection }, set: { if let v = $0 { navigation.sidebarSelection = v } })) {
                Section("Library") {
                    ForEach(SidebarSection.library, id: \.self) { row($0) }
                }
                Section("Tools") {
                    ForEach(SidebarSection.tools, id: \.self) { row($0) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarSettingsRow(isSelected: selection == .settings) { navigation.sidebarSelection = .settings }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .focused($sidebarFocused)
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
        .onAppear { sidebarFocused = true }
        .onChange(of: navigation.sidebarSelection) { _, _ in sidebarFocused = true }
        .sheet(item: $library.inspection) { InspectionSheet(inspection: $0) }
        .alert("Something went wrong", isPresented: Binding(get: { library.errorMessage != nil },
                                                            set: { if !$0 { library.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: library.errorMessage ?? "")
        }
    }

    private func row(_ section: SidebarSection) -> some View {
        Label {
            Text(section.title).lineLimit(1)
        } icon: {
            Image(systemName: section.systemImage)
                .foregroundStyle(section == selection ? Color.primary : Color.secondary)
        }
        .badge(section == .running && !library.running.isEmpty ? library.running.count : 0)
        .tag(section)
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
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }
}

/// The first run: say what will be downloaded, then do it.
struct OnboardingView: View {
    private var library = Library.shared

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Welcome to ExeHarbor").font(.title.bold())
            Text("ExeHarbor runs Windows programs with an engine built for Apple silicon: Wine with FEX, no Rosetta. It is downloaded once from its own project and checked before it is used.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 520)
            state
            Text("A Windows program runs with your user's rights on this Mac. Run only programs you trust.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
                .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var state: some View {
        switch library.engineState {
        case .checking:
            ProgressView()
        case .missing:
            VStack(spacing: 8) {
                Button("Download the Engine") { library.installEngine() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Text("Mach9 \(library.descriptor.version) · \(ByteCountFormatter.string(fromByteCount: library.descriptor.byteCount, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            .frame(width: 320)
        case .preparing:
            ProgressView { Text("Preparing the first Windows environment (about 30 seconds, once)…") }
                .frame(width: 420)
        case .ready:
            EmptyView()
        case .failed(let message):
            VStack(spacing: 8) {
                Text(verbatim: message).foregroundStyle(.red).multilineTextAlignment(.center)
                Button("Try Again") { library.installEngine() }
            }
            .frame(maxWidth: 520)
        }
    }
}
