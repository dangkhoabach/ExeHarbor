import AppKit
import ExeHarborCore
import SwiftUI

/// The saves of a game on its page: the last backup, or how there will be one.
struct SavesCard: View {
    let program: ProgramRecord
    private var keeper = SaveKeeper.shared
    @State private var backups: [SaveBackup]?
    @Environment(\.locale) private var locale

    init(program: ProgramRecord) { self.program = program }

    var body: some View {
        let locations = keeper.locations(of: program)
        VStack(alignment: .leading, spacing: 10) {
            Text("Saves").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            if locations.isEmpty, backups?.isEmpty != false {
                Text("Play once: ExeHarbor then looks where the game wrote its saves, and can back them up.")
                    .font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Back up after each run").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                        if program.overrides.backsUpSaves == nil, !locations.isEmpty {
                            Text("ExeHarbor found where this game keeps its saves.").font(.system(size: 12)).foregroundStyle(Palette.mutedText)
                        }
                    }
                    Spacer(minLength: 0)
                    Toggle("Back up after each run", isOn: automatic).labelsHidden()
                }
                Group {
                    if let backups { Text(verbatim: last(backups)) } else { SkeletonBlock(width: 150).skeleton() }
                }
                .font(.system(size: 12)).foregroundStyle(Palette.mutedText).frame(minHeight: 16)
            }
            HStack {
                if locations.contains(where: \.isOn) { BackUpButton(program: program) }
                Spacer(minLength: 0)
                Button("Folders and Backups") { AppNavigationState.shared.programPath.append(.saves(program.id)) }.secondaryButton()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .card()
        .task(id: keeper.revision) { backups = await keeper.backups(of: program) }
    }

    private var automatic: Binding<Bool> {
        Binding(get: { program.overrides.backsUpSaves == true }, set: {
            var overrides = program.overrides
            overrides.backsUpSaves = $0
            Library.shared.setOverrides(overrides, for: program)
        })
    }

    private func last(_ backups: [SaveBackup]) -> String {
        guard let latest = backups.first else { return String(localized: "No backup yet.", bundle: AppLocale.bundle) }
        return String(localized: "Last backup: \(LastRun.text(latest.info.date, locale: locale))", bundle: AppLocale.bundle)
    }
}

private struct BackUpButton: View {
    let program: ProgramRecord
    private var keeper = SaveKeeper.shared

    init(program: ProgramRecord) { self.program = program }

    var body: some View {
        let isBusy = keeper.busy.contains(program.id)
        Button(isBusy ? "Copying…" : "Back Up Now") {
            Task {
                do {
                    if try await keeper.backUp(program) == nil {
                        Library.shared.errorMessage = String(localized: "There is no file to back up in its folders.", bundle: AppLocale.bundle)
                    }
                } catch {
                    Library.shared.errorMessage = ErrorText.describe(error)
                }
            }
        }
        .secondaryButton()
        .disabled(isBusy)
    }
}

/// The folders a game saves in and the backups of them.
struct SavesView: View {
    let program: ProgramRecord
    private var keeper = SaveKeeper.shared
    @State private var backups: [SaveBackup]?
    @State private var sizes: [UUID: Int] = [:]
    @State private var documents: [URL] = []
    @State private var restoring: SaveBackup?
    @State private var deleting: SaveBackup?
    /// The backup just put back.
    @State private var restored: SaveBackup?
    @Environment(\.locale) private var locale

    init(program: ProgramRecord) { self.program = program }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let restored { notice(restored) }
                folders
                copies
                Text("The latest \(SaveBackupStore.keptAutomatic) backups made after a run are kept, the others until you delete them. A backup is a plain folder, so its files can also be put back by hand. Saves a game keeps in the Windows registry are not in it.")
                    .font(.system(size: 12)).foregroundStyle(Palette.mutedText).padding(.horizontal, 4)
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 22)
        }
        .pageBackground()
        .navigationTitle(Text(verbatim: String(localized: "Saves of \(program.name)", bundle: AppLocale.bundle)))
        .task(id: keeper.revision) {
            documents = keeper.documents(of: program)
            backups = await keeper.backups(of: program)
            sizes = await keeper.sizes(of: program)
        }
        .alert("Restore this backup?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
               presenting: restoring) { backup in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Restore") { restore(backup) }
        } message: { backup in
            Text("The saves of \(program.name) go back to \(date(backup)). What is there now is put into a backup of its own first.")
        }
        .confirmationDialog(Text("Delete this backup?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { backup in
            Button("Delete Backup", role: .destructive) { attempt { try keeper.delete(backup) } }
        } message: { backup in Text("The saves of \(date(backup)) are deleted from the backup folder. The game's own stay.") }
    }

    private func notice(_ backup: SaveBackup) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text("The saves are back to \(date(backup)). What was there before is in the list as Before restore.")
                if program.steamAppID != nil {
                    Text("Steam Cloud may have newer ones: if Steam asks when the game starts, keep the files on this computer.")
                }
            }
            .foregroundStyle(Palette.text)
        } icon: { Image(systemName: "checkmark.circle").foregroundStyle(Palette.accentText) }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: - Folders

    private var folders: some View {
        let locations = keeper.locations(of: program)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                title("Where it saves")
                Spacer()
                Button("Add Folder…", action: addFolder).secondaryButton()
            }
            .padding(.top, 12).padding(.bottom, 8)
            if locations.isEmpty, documents.isEmpty {
                Text("Nothing found yet. ExeHarbor looks each time the game closes, for files written while it ran.")
                    .font(.system(size: 12.5)).foregroundStyle(Palette.mutedText).padding(.bottom, 12)
            }
            ForEach(locations) { location in
                line
                row(name(location.path), note(location)) {
                    if location.isAdded {
                        Button("Remove") { keeper.remove(location) }.secondaryButton()
                    }
                    Toggle("Back up \(name(location.path))", isOn: Binding(get: { location.isOn }, set: {
                        var copy = location
                        copy.isOn = $0
                        keeper.save(copy)
                    }))
                    .labelsHidden()
                }
            }
            ForEach(documents, id: \.self) { folder in
                line
                row(folder.lastPathComponent, String(localized: "There may be saves in this folder of your Documents. ExeHarbor reads it only once you add it.", bundle: AppLocale.bundle)) {
                    Button("Add") { attempt { try keeper.add(folder, root: .documents, to: program) } }.secondaryButton()
                }
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 2)
        .card()
    }

    private func name(_ path: String) -> String { path.split(separator: "\\").last.map(String.init) ?? path }

    /// The folder it is in, its size, and why it is off to begin with.
    private func note(_ location: SaveLocationRecord) -> String {
        let bytes = sizes[location.id]
        var parts = [location.path]
        if let bytes { parts.append(size(bytes)) }
        if !location.isOn {
            if location.root == .game { parts.append(String(localized: "in the game's own folder, may be a cache", bundle: AppLocale.bundle)) }
            if let bytes, bytes > SaveKeeper.largest { parts.append(String(localized: "large for saves", bundle: AppLocale.bundle)) }
        }
        return parts.joined(separator: " · ")
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = Library.shared.prefix(of: program.environmentID).appendingPathComponent("drive_c/users")
        panel.message = String(localized: "Choose the folder this game saves in", bundle: AppLocale.bundle)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try keeper.add(url, to: program) }
    }

    // MARK: - Backups

    private var copies: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                title("Backups")
                Spacer()
                if keeper.locations(of: program).contains(where: \.isOn) { BackUpButton(program: program) }
            }
            .padding(.top, 12).padding(.bottom, 8)
            if let backups {
                if backups.isEmpty {
                    Text("No backup yet.").font(.system(size: 12.5)).foregroundStyle(Palette.mutedText).padding(.bottom, 12)
                }
                ForEach(backups) { backup in
                    line
                    row(date(backup), "\(kind(backup)) · \(size(backup.bytes))") {
                        Button("Restore…") { restoring = backup }.disabled(keeper.busy.contains(program.id))
                        Menu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup.folder]) }
                            Divider()
                            Button("Delete…", role: .destructive) { deleting = backup }
                        } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }
                        .menuStyle(.button).buttonStyle(.glass).menuIndicator(.hidden).accessibilityLabel(Text("More"))
                    }
                    .secondaryButton()
                }
            } else {
                SkeletonRows(count: 3, icon: 0, secondLine: true, fills: false).padding(.bottom, 12)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 2)
        .card()
    }

    private func kind(_ backup: SaveBackup) -> String {
        switch backup.info.kind {
        case .manual: String(localized: "Made by you", bundle: AppLocale.bundle)
        case .automatic: String(localized: "After a run", bundle: AppLocale.bundle)
        case .beforeRestore: String(localized: "Before restore", bundle: AppLocale.bundle)
        }
    }

    private func date(_ backup: SaveBackup) -> String { FrameFigure.date(backup.info.date, locale) }
    private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file).locale(locale)) }

    private func restore(_ backup: SaveBackup) {
        Task {
            do {
                try await keeper.restore(backup, of: program)
                restored = backup
            } catch {
                Library.shared.errorMessage = ErrorText.describe(error)
            }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { Library.shared.errorMessage = ErrorText.describe(error) }
    }

    // MARK: - Parts

    private var line: some View { Rectangle().fill(Palette.cardLine).frame(height: 1) }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
    }

    private func row(_ name: String, _ note: String, @ViewBuilder controls: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                Text(verbatim: note).font(.system(size: 12)).foregroundStyle(Palette.mutedText).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) { controls() }.fixedSize()
        }
        .padding(.vertical, 9)
    }
}
