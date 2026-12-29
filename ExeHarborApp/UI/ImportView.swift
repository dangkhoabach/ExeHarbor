import AppKit
import ExeHarborCore
import SwiftUI

/// The sheet that brings over a bottle of Whisky: look, choose, read the report, import.
struct ImportView: View {
    @Bindable var model: WhiskyImport
    @State private var tab = Tab.over

    private enum Tab { case over, attention, stays }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle { subtitle.font(.system(size: 13)).foregroundStyle(Palette.mutedText).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.top, 2).padding(.bottom, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
            Rectangle().fill(Palette.cardLine).frame(height: 1)
            HStack(spacing: 8) { buttons }
                .secondaryButton().controlSize(.large)
                .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(width: 640, height: height)
        .background(Palette.sidebar)   // a step off the page behind it, whose colour would hide its edge
        .toggleStyle(AccentSwitch())
    }

    private var height: CGFloat {
        switch model.page {
        case .find: 366
        case .pick: min(506, 142 + CGFloat(model.entries.count) * 66 + (model.isWhiskyRunning ? 56 : 0))
        case .report, .done: 506
        case .importing: 350
        case .nothingFound, .denied, .notABottle, .cancelled, .failed: 250
        }
    }

    private var name: String { model.bottle?.name ?? "" }

    private var title: LocalizedStringKey {
        switch model.page {
        case .find, .nothingFound, .denied, .notABottle, .cancelled, .failed: "Bring Over from Whisky"
        case .pick: "Which bottle do you want to bring over?"
        case .report: model.report == nil ? "Reading “\(name)”…" : "What comes over from “\(name)”"
        case .importing: "Bringing over “\(name)”"
        case .done: "“\(model.result?.name ?? "")” is in ExeHarbor"
        }
    }

    private var subtitle: Text? {
        switch model.page {
        case .find:
            return Text("ExeHarbor will read Whisky’s folder to list your bottles. macOS may ask you first. Nothing in that folder is changed.")
        case .report:
            guard let space = model.space else { return nil }
            let needed = size(space.needed), free = size(space.available)
            if !space.isEnough { return Text("\(needed) needed on this disk, \(free) free.").foregroundStyle(Palette.danger) }
            return space.isCopied ? Text("This bottle is on another disk, so its files are copied: \(needed) needed, \(free) free.")
                : Text("Uses almost no extra disk: the files are shared with Whisky until one side changes them.")
        case .done:
            return model.result.map { Text("\(programs(of: $0).count) programs came over in \($0.seconds) seconds.") }
        default: return nil
        }
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    @ViewBuilder private var content: some View {
        switch model.page {
        case .find: promises
        case .nothingFound: message("magnifyingglass", Palette.mutedText, "No Whisky bottles were found on this Mac.", "Is a bottle somewhere else? Choose its folder.")
        case .denied:
            message("lock.fill", Palette.warning, "macOS did not let ExeHarbor read Whisky’s folder",
                    "Choose the bottle’s folder yourself, or allow ExeHarbor in System Settings › Privacy & Security.")
        case .notABottle:
            message("questionmark.folder", Palette.warning, "This folder is not a Whisky bottle", "A bottle’s folder has “drive_c” and “Metadata.plist” in it.")
        case .cancelled: message("xmark.circle", Palette.mutedText, "The import was cancelled.", "Nothing was imported. Your Whisky bottle is as it was.")
        case .failed(let error):
            message("exclamationmark.triangle.fill", Palette.danger, LocalizedStringKey(error), "Nothing was imported. Your Whisky bottle is as it was.")
        case .pick: bottles
        case .report: report
        case .importing: steps
        case .done: outcome
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.page {
        case .find:
            chooseButton
            Spacer()
            cancelButton
            Button("Look for Whisky Bottles") { model.look() }.keyboardShortcut(.defaultAction).primaryButton()
        case .nothingFound, .notABottle:
            Spacer()
            cancelButton
            Button("Choose a Bottle Folder…") { model.choose() }.keyboardShortcut(.defaultAction).primaryButton()
        case .denied:
            Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!) }
            Spacer()
            cancelButton
            Button("Choose a Bottle Folder…") { model.choose() }.keyboardShortcut(.defaultAction).primaryButton()
        case .cancelled, .failed:
            Spacer()
            cancelButton
            Button("Try Again") { model.bottle == nil ? model.present() : model.showReport() }.keyboardShortcut(.defaultAction).primaryButton()
        case .pick:
            chooseButton
            Spacer()
            cancelButton
            Button("Continue") {
                tab = .over
                model.showReport()
            }
            .keyboardShortcut(.defaultAction).primaryButton().disabled(model.bottle == nil || model.isWhiskyRunning)
        case .report:
            Button("Back") { model.back() }
            if model.report != nil {
                Text("\(model.available.filter(model.chosen.contains).count) of \(model.available.count) programs selected")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.mutedText).padding(.leading, 6)
            }
            Spacer()
            cancelButton
            Button("Import") { model.start() }.keyboardShortcut(.defaultAction).primaryButton()
                .disabled(model.report == nil || model.space?.isEnough != true)
        case .importing:
            Button("Cancel") { model.cancel() }.disabled(model.step == .library)
            Spacer()
            Button("Close") { model.isPresented = false }.keyboardShortcut(.cancelAction)
        case .done:
            Button("Copy Report") { model.copyReport() }
            Button("Show in Environments") {
                model.finish()
                WindowPresenter.show(.environments)
            }
            Spacer()
            Button("Done") { model.finish() }.keyboardShortcut(.defaultAction).primaryButton()
        }
    }

    private var cancelButton: some View { Button("Cancel") { model.isPresented = false }.keyboardShortcut(.cancelAction) }
    private var chooseButton: some View { Button("Choose a Bottle Folder…") { model.choose() } }

    // MARK: - Look

    private var promises: some View {
        VStack(spacing: 0) {
            promise("square.on.square", "Copied, never moved", "Your bottles keep working in Whisky.")
            line
            promise("internaldrive", "Almost no extra disk", "On the same disk the files are shared until one side changes them.")
            line
            promise("list.bullet", "You see the list first", "What comes over and what stays behind, before anything is copied.")
        }
        .card()
    }

    private func promise(_ icon: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Palette.accentText).frame(width: 24).accessibilityHidden(true)
            texts(Text(title), Text(detail))
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    private func message(_ icon: String, _ color: Color, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(color).frame(width: 28).accessibilityHidden(true)
            texts(Text(title), Text(detail))
        }
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    private var line: some View { Rectangle().fill(Palette.cardLine).frame(height: 1) }

    private func texts(_ title: Text, _ detail: Text?, color: Color = Palette.mutedText) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title.font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
            detail?.font(.system(size: 12.5)).foregroundStyle(color)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Choose

    private var bottles: some View {
        Group {
            if model.isWhiskyRunning {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning).accessibilityHidden(true)
                    Text("Quit Whisky and its programs first.").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 11).card()
            }
            VStack(spacing: 8) {
                ForEach(Array(model.entries.enumerated()), id: \.offset) { _, entry in
                    switch entry {
                    case .bottle(let bottle): bottleRow(bottle)
                    case .missing(let folder): deadRow(folder, Text("Its folder is not there. Is its disk connected?"))
                    case .unreadable(let folder, let error): deadRow(folder, Text(verbatim: ErrorText.describe(error)))
                    }
                }
            }
        }
        .task { await model.watchWhisky() }
    }

    private func bottleRow(_ bottle: WhiskyBottle) -> some View {
        let isOn = model.bottle?.folder == bottle.folder
        return Button { model.select(bottle) } label: {
            HStack(spacing: 13) {
                Image(systemName: isOn ? "largecircle.fill.circle" : "circle").font(.system(size: 17)).foregroundStyle(isOn ? Palette.accentText : Palette.mutedText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: bottle.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    bottleSummary(bottle).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Palette.mutedText).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let date = model.date(of: bottle) {
                    Tag(Text("Brought over on \(date.formatted(.dateTime.day().month().locale(AppLocale.selected.locale)))"))
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isOn ? Palette.accentSoft : .clear)
        .card(radius: 14)
        .overlay { if isOn { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.accentText, lineWidth: 2) } }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func bottleSummary(_ bottle: WhiskyBottle) -> Text {
        if let report = model.reports[bottle.folder] { return Text("\(Text("\(report.programs.count) programs")) · \(size(Int64(report.files.bytes)))") }
        if let error = model.unreadable[bottle.folder] { return Text(verbatim: error).foregroundStyle(Palette.danger) }
        return Text("Reading…")
    }

    private func deadRow(_ folder: URL, _ text: Text) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "circle.dashed").font(.system(size: 17)).foregroundStyle(Palette.mutedText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: folder.lastPathComponent).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(folder.path)
                text.font(.system(size: 12.5))
            }
            .foregroundStyle(Palette.mutedText)
            Spacer()
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
        .card(radius: 14)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Report

    @ViewBuilder private var report: some View {
        if let report = model.report {
            let attention = ImportRows.attention(report), stays = ImportRows.staysBehind(report), over = ImportRows.comesOver(report)
            Picker("Report", selection: $tab) {
                Text("Comes over  \(model.available.count + over.count)").tag(Tab.over)
                Text("Needs your attention  \(attention.count)").tag(Tab.attention)
                Text("Stays behind  \(stays.count)").tag(Tab.stays)
            }
            .pickerStyle(.segmented).tint(Palette.segment).labelsHidden().controlSize(.large)
            VStack(spacing: 0) {
                switch tab {
                case .over: comesOver(report, over)
                case .attention:
                    if attention.isEmpty { note("Nothing. Everything ExeHarbor knows how to check looks fine.") } else { rows(attention, color: Palette.warning) }
                case .stays:
                    if stays.isEmpty { note("Nothing stays behind.") } else { rows(stays, color: Palette.mutedText) }
                }
            }
            .card()
        } else if let folder = model.bottle?.folder, let error = model.unreadable[folder] {
            message("exclamationmark.triangle.fill", Palette.danger, LocalizedStringKey(error), "Nothing was imported. Your Whisky bottle is as it was.")
        } else {
            SkeletonRows(count: 6, icon: 32, secondLine: true, fills: false).padding(.horizontal, 14).card()
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Palette.mutedText).frame(maxWidth: .infinity, alignment: .leading).padding(16)
    }

    @ViewBuilder private func comesOver(_ report: ImportReport, _ rest: [ImportRow]) -> some View {
        ForEach(model.available, id: \.self) { index in
            let program = report.programs[index], warning = ImportRows.warning(program)
            if index != model.available.first { line }
            tick(Binding(get: { model.chosen.contains(index) }, set: { model.setChosen(index, $0) }), Text(verbatim: program.name)) {
                ImportIcon(file: program.file)
                texts(Text(verbatim: program.name), warning.map { Text(verbatim: $0) } ?? about(program), color: warning == nil ? Palette.mutedText : Palette.warning)
            }
            .disabled(program.place == .staysBehind)
        }
        if !model.available.isEmpty, !rest.isEmpty || !report.files.drives.isEmpty { line }
        rows(rest, color: Palette.accentText)
        ForEach(report.files.drives.filter(\.isThere), id: \.letter) { drive in
            line
            let games = report.programs.filter { model.drive(of: $0) == drive }.count
            let title = Text("Also use drive \(drive.letter): \(drive.target.path)")
            tick(Binding(get: { model.drives.contains(drive.letter) }, set: { model.setDrive(drive.letter, $0) }), title) {
                texts(title, games > 0 ? Text("It has \(games) Steam games. Whisky and ExeHarbor will use the same folder.") : Text("Whisky and ExeHarbor will use the same folder."))
            }
        }
    }

    /// A row with a checkbox, pressed anywhere.
    private func tick(_ isOn: Binding<Bool>, _ label: Text, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            Toggle(isOn: isOn) { label }.toggleStyle(.checkbox).labelsHidden()
            content()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { isOn.wrappedValue.toggle() }
    }

    private func about(_ program: ImportReport.Program) -> Text? {
        if program.file.lastPathComponent.lowercased() == "steam.exe" { return Text("It updates itself at the first start and may ask you to sign in again.") }
        var parts = [program.facts.machine.map(Library.describe), program.facts.graphics.isEmpty ? nil : GraphicsNames.list(program.facts.graphics)].compactMap { $0 }
        if program.place == .elsewhere { parts.append(String(localized: "outside the bottle, used where it is", bundle: AppLocale.bundle)) }
        return parts.isEmpty ? nil : Text(verbatim: parts.joined(separator: " · "))
    }

    private func rows(_ rows: [ImportRow], color: Color) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
            if index > 0 { line }
            HStack(spacing: 12) {
                Image(systemName: row.icon).font(.system(size: 15)).foregroundStyle(color).frame(width: 24).accessibilityHidden(true)
                texts(Text(verbatim: row.title), row.detail.isEmpty ? nil : Text(verbatim: row.detail))
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .contentShape(Rectangle())
            .help(Text(verbatim: row.all))
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Import

    @ViewBuilder private var steps: some View {
        VStack(spacing: 0) {
            step(.environment, "New environment")
            line
            step(.files, "Programs and saves")
            line
            step(.registry, "Registry settings")
            line
            step(.library, "Library and Mac apps")
        }
        .card()
        Text("You can close this window: the import goes on.").font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
    }

    private func step(_ step: WhiskyImport.Step, _ title: LocalizedStringKey) -> some View {
        let isDone = model.step.rawValue > step.rawValue, isNow = model.step == step
        return HStack(alignment: .top, spacing: 13) {
            Group {
                if isNow { ProgressView().controlSize(.small) } else {
                    Image(systemName: isDone ? "checkmark.circle.fill" : "circle").font(.system(size: 17)).foregroundStyle(isDone ? Palette.accentText : Palette.mutedText)
                }
            }
            .frame(width: 22, height: 18)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13.5, weight: isNow ? .semibold : .medium)).foregroundStyle(isDone || isNow ? Palette.text : Palette.mutedText)
                if step == .files, isNow, let progress = model.progress {
                    ProgressView(value: Double(min(progress.bytes, progress.total)), total: Double(max(progress.total, 1))).tint(Palette.accent)
                    Text(verbatim: "\(progress.name) · \(size(Int64(progress.bytes))) / \(size(Int64(progress.total)))")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.mutedText).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isDone ? Text("Done") : isNow ? Text("Under way") : Text(verbatim: ""))
    }

    // MARK: - Done

    /// From the library, where Steam's games arrive a moment after Steam.
    private func programs(of result: WhiskyImport.Result) -> [ProgramRecord] { Library.shared.programs.filter { $0.environmentID == result.environment } }

    @ViewBuilder private var outcome: some View {
        if let result = model.result {
            let programs = programs(of: result)
            if !programs.isEmpty {
                VStack(spacing: 0) {
                    ForEach(programs) { program in
                        if program.id != programs.first?.id { line }
                        HStack(spacing: 12) {
                            ProgramIcon(png: program.iconPNG, size: 30).decorative()
                            Text(verbatim: program.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                            Spacer()
                            Button {
                                model.finish()
                                Library.shared.runOrShow(program)
                            } label: { Label("Run", systemImage: "play.fill") }
                                .accessibilityLabel(Text("Run \(program.name)"))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 7)
                    }
                }
                .secondaryButton().card()
            }
            if !result.notes.isEmpty || !result.skipped.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Next steps").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                    ForEach(result.notes, id: \.self) { bullet(Text(verbatim: $0)) }
                    if !result.skipped.isEmpty {
                        bullet(Text("\(result.skipped.count) files could not be read and stayed behind. Copy Report lists them.")).help(result.skipped.joined(separator: "\n"))
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
            }
            Label {
                Text("Your Whisky bottle is untouched. When everything works here, you can delete it in Whisky.").fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "checkmark").foregroundStyle(Palette.accentText) }
                .font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
        }
    }

    private func bullet(_ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Circle().fill(Palette.accentText).frame(width: 6, height: 6).offset(y: -2).accessibilityHidden(true)
            text.font(.system(size: 12.5)).foregroundStyle(Palette.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The icon of a program that is not in the library yet, read from its file off the main thread.
private struct ImportIcon: View {
    let file: URL
    @State private var png: Data?

    var body: some View {
        ProgramIcon(png: png, size: 32).decorative().task(id: file) {
            // One in Documents, Downloads or on the Desktop is not opened: macOS would ask about the folder.
            guard !ProgramInspector.isSharedUserFolder(file.deletingLastPathComponent()) else { return }
            png = await Task.detached { [file] in (try? PEFile(url: file))?.iconData().flatMap { ShortcutAppBuilder.png(fromICO: $0) } }.value
        }
    }
}
