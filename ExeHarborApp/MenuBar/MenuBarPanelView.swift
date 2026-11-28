import ExeHarborCore
import SwiftUI

/// The menu bar panel: what runs now, the programs used last, and the app's actions.
struct MenuBarPanelView: View {
    static let width: CGFloat = 340

    @AppStorage("languagePreference") private var languageRaw = AppLocale.systemDefault.rawValue

    var body: some View {
        MenuBarPanelContent()
            .environment(\.locale, (AppLocale(rawValue: languageRaw) ?? .systemDefault).locale)
            .frame(width: Self.width)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                StatusBarController.shared.fitPanel(height: height)
            }
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct MenuBarPanelContent: View {
    private var library = Library.shared

    private var recent: [ProgramRecord] {
        library.programs.filter { $0.lastLaunchedAt != nil }.sorted { ($0.lastLaunchedAt ?? .distantPast) > ($1.lastLaunchedAt ?? .distantPast) }
            .prefix(5).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "ExeHarbor").font(.headline).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                header("Running")
                if library.running.isEmpty {
                    Text("Nothing is running.").foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 4)
                }
                ForEach(library.running) { item in
                    HStack {
                        Text(verbatim: item.name).lineLimit(1)
                        Spacer()
                        Button("Quit") { library.quit(item) }.controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                }
                header("Recent")
                if recent.isEmpty {
                    Text("Programs you run show up here.").foregroundStyle(.secondary).padding(.horizontal, 14)
                }
                ForEach(recent) { program in
                    Button {
                        StatusBarController.shared.closePanel()
                        library.launch(program)
                    } label: {
                        HStack(spacing: 8) {
                            ProgramIcon(png: program.iconPNG, size: 20).decorative()
                            Text(verbatim: program.name).lineLimit(1)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 2)
                }
            }
            .padding(.bottom, 8)
            Divider()
            HStack(spacing: 2) {
                footerButton("Show ExeHarbor", systemImage: "macwindow") { WindowPresenter.showMainWindow() }
                footerButton("Open Windows Program…", systemImage: "plus") { WindowPresenter.showMainWindow(); OpenPanel.choose() }
                footerButton("Settings…", systemImage: "gearshape") { WindowPresenter.showSettings() }
                footerButton("Check for Updates…", systemImage: "arrow.triangle.2.circlepath") { AppUpdater.checkForUpdates() }
                Spacer()
                footerButton("Quit ExeHarbor", systemImage: "power") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 8)
    }

    private func footerButton(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 13)).frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(title)
        .accessibilityLabel(title)
    }
}
