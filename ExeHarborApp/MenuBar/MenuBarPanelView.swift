import ExeHarborCore
import SwiftUI

/// The menu bar panel: what runs now, the programs used last, and the app's actions.
struct MenuBarPanelView: View {
    static let width: CGFloat = 360

    @AppStorage("languagePreference") private var languageRaw = AppLocale.systemDefault.rawValue

    var body: some View {
        MenuBarPanelContent()
            .environment(\.locale, (AppLocale(rawValue: languageRaw) ?? .systemDefault).locale)
            .frame(width: Self.width)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                StatusBarController.shared.fitPanel(height: height)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Palette.sidebar)
    }
}

private struct MenuBarPanelContent: View {
    private var library = Library.shared

    /// The programs used last that are not in the harbor above.
    private var recent: [ProgramRecord] {
        library.programs.filter { $0.lastLaunchedAt != nil && !library.isRunning(program: $0) }
            .sorted { $0.lastUsedAt > $1.lastUsedAt }.prefix(4).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: "ExeHarbor").font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.text)
                Spacer()
                if !library.running.isEmpty { Tag(Text("\(library.running.count) running"), isAccent: true) }
            }
            .padding(.horizontal, 18).padding(.top, 15).padding(.bottom, 12)
            harbor.padding(.horizontal, 15)
            Text("Open again").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.mutedText)
                .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            if recent.isEmpty {
                Text("Programs you run show up here.").foregroundStyle(Palette.mutedText).padding(.horizontal, 18)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), alignment: .leading) {
                    ForEach(recent) { again($0) }
                }
                .padding(.horizontal, 12)
            }
            Rectangle().fill(Palette.cardLine).frame(height: 1).padding(.top, 14)
            HStack(spacing: 2) {
                footerButton("Show ExeHarbor", systemImage: "macwindow") { WindowPresenter.showMainWindow() }
                footerButton("Open Windows Program…", systemImage: "plus") { WindowPresenter.showMainWindow(); OpenPanel.choose() }
                footerButton("Settings…", systemImage: "gearshape") { WindowPresenter.showSettings() }
                footerButton("Check for Updates…", systemImage: "arrow.triangle.2.circlepath") { AppUpdater.checkForUpdates() }
                Spacer()
                footerButton("Quit ExeHarbor", systemImage: "power") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var harbor: some View {
        VStack(alignment: .leading, spacing: 0) {
            if library.running.isEmpty {
                Text("Nothing is running.").foregroundStyle(Palette.mutedText).padding(.horizontal, 12).padding(.top, 14)
            }
            VStack(spacing: 14) {
                ForEach(library.running) { item in
                    HStack(spacing: 12) {
                        ProgramIcon(png: library.programs.first { $0.id == item.programID }?.iconPNG, size: 42).decorative()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                            TimelineView(.everyMinute) { _ in
                                subtitle(of: item).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Palette.mutedText)
                            }
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Quit") { library.quit(item) }.secondaryButton()
                            .accessibilityLabel(Text("Quit \(item.name)"))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        StatusBarController.shared.closePanel()
                        library.show(item)
                    }
                    .accessibilityAction(named: Text("Show")) { library.show(item) }
                }
            }
            .padding(.horizontal, 12).padding(.top, library.running.isEmpty ? 0 : 11)
            Water().frame(height: Water.height)
        }
        .card(radius: 14)
        .followsFrameRates()
    }

    private func subtitle(of item: Library.Running) -> Text {
        if let id = item.programID, library.starting.contains(id) { return Text("Starting…") }
        let duration = RunningTime.duration(since: item.startedAt)
        let time = duration == .zero ? Text("Started just now") : Text(duration, format: RunningTime.format)
        guard let fps = FrameRates.shared.byProcess[item.id] else { return time }
        return Text("\(Text(verbatim: "\(Int(fps.rounded())) fps")) · \(time)")
    }

    private func again(_ program: ProgramRecord) -> some View {
        Button {
            StatusBarController.shared.closePanel()
            library.launch(program)
        } label: {
            VStack(spacing: 6) {
                ProgramIcon(png: program.iconPNG, size: 50).decorative()
                Text(verbatim: program.name).font(.system(size: 12)).foregroundStyle(Palette.text).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: program.name))
    }

    private func footerButton(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 13)).frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.secondaryText)
        .help(title)
        .accessibilityLabel(title)
    }
}
