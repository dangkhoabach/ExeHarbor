import ExeHarborCore
import Foundation

/// One line of the report on a bottle, in the app's language.
struct ImportRow: Equatable {
    var icon: String
    var title: String
    var detail = ""
    /// More than fits on the line, shown with the pointer on it and written into the copied report.
    var all = ""
}

/// Puts what `ImportReport` found into words. Nothing it found is left out: what has no line of its own is counted in one.
@MainActor
enum ImportRows {
    private static func say(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: AppLocale.bundle) }
    private static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
    private static func list(_ names: [String]) -> String { names.formatted(.list(type: .and, width: .narrow).locale(AppLocale.selected.locale)) }

    // MARK: - Comes over

    static func comesOver(_ report: ImportReport) -> [ImportRow] {
        var rows: [ImportRow] = []
        let user = report.files.items.filter { $0.path.lowercased().hasPrefix("drive_c/users/") }
        let fonts = report.files.items.filter { $0.path.lowercased().hasPrefix("drive_c/windows/fonts/") }
        let programs = report.files.items.filter { !user.contains($0) && !fonts.contains($0) }
        func sum(_ items: [PrefixSurvey.Item]) -> String { size(items.reduce(0) { $0 + $1.bytes }) }
        func paths(_ items: [PrefixSurvey.Item]) -> String { items.map(\.path).joined(separator: "\n") }
        if !programs.isEmpty {
            rows.append(ImportRow(icon: "folder", title: say("Files of programs"), detail: say("\(programs.count) folders and files") + " · " + sum(programs), all: paths(programs)))
        }
        if !user.isEmpty || report.registryKeys > 0 {
            rows.append(ImportRow(icon: "internaldrive", title: say("Saves and settings"),
                                  detail: say("AppData, Saved Games and \(report.registryKeys) registry keys") + " · " + sum(user), all: paths(user)))
        }
        if !fonts.isEmpty { rows.append(ImportRow(icon: "textformat", title: say("Fonts you added"), detail: list(fonts.map { ($0.path as NSString).lastPathComponent }))) }
        if report.retina { rows.append(ImportRow(icon: "sparkles.rectangle.stack", title: say("Retina"), detail: say("It is on for the bottle, and for the new environment."))) }
        return rows
    }

    // MARK: - Needs attention

    /// What is known to keep a program from running well, or nil.
    static func warning(_ program: ImportReport.Program) -> String? {
        if program.place == .staysBehind { return say("It is in a part of Windows that stays behind. Run its installer again in the new environment.") }
        for risk in program.facts.risks(on: .current) {
            switch risk {
            case .kernelAntiCheat(let name): return say("Uses \(name), which cannot run on macOS.")
            case .kernelDriver(let file): return say("It comes with a Windows driver (\(file)). Drivers do not run here; the parts that need it will fail.")
            case .missingDLLs(let dlls) where !dlls.allSatisfy(Component.isVCRedistDLL):
                return say("It needs \(dlls.joined(separator: ", ")), which the engine does not have. It may not start.")
            case .missingDLLs, .webView2, .needsWineMono, .needsDotNetRuntime: continue
            }
        }
        return program.facts.graphics == [.direct3D12] ? say("It draws with Direct3D 12 only. Some of these games do not start here.") : nil
    }

    static func attention(_ report: ImportReport) -> [ImportRow] {
        var rows = report.programs.compactMap { program in
            warning(program).map { ImportRow(icon: "exclamationmark.triangle.fill", title: program.name, detail: $0) }
        }
        if hasSteam(report.programs) { rows.append(ImportRow(icon: "person.crop.circle", title: "Steam", detail: say("It updates itself at the first start and may ask you to sign in again."))) }
        for drive in report.files.drives where !drive.isThere {
            rows.append(ImportRow(icon: "externaldrive.badge.xmark", title: say("Drive \(drive.letter):"), detail: say("Its disk is not connected: \(drive.target.path)")))
        }
        func more(_ icon: String, _ title: String, _ detail: String, _ names: [String]) {
            if !names.isEmpty { rows.append(ImportRow(icon: icon, title: title, detail: detail, all: names.joined(separator: "\n"))) }
        }
        more("questionmark.folder", list(report.gonePrograms), say("Pinned in Whisky, but the file is gone."), report.gonePrograms)
        more("lock.fill", say("\(report.files.unreadable.count) folders that cannot be read"), say("They stay behind."), report.files.unreadable)
        more("lock.fill", say("\(report.unreadableSettings.count) files with settings of programs that cannot be read"), list(report.unreadableSettings), report.unreadableSettings)
        more("arrowshape.turn.up.right", say("\(report.files.links.count) links to other folders"), say("What they lead to is not copied, and stays where it is."),
             report.files.links.map { "\($0.path) → \($0.target)" })
        if report.unmovedValues > 0 {
            rows.append(ImportRow(icon: "gearshape", title: say("\(report.unmovedValues) settings that name the old bottle"),
                                  detail: say("They are in a form ExeHarbor does not change. A program may ask again where its files are.")))
        }
        return rows
    }

    // MARK: - Stays behind

    static func staysBehind(_ report: ImportReport) -> [ImportRow] {
        var rows: [ImportRow] = []
        var own: [String] = []
        for setting in report.settings {
            switch setting {
            case .dxvk: own.append("DXVK")
            case .sync: own.append(say("Sync mode"))
            case .metalHUD: own.append("Metal HUD")
            case .metalTrace: own.append("Metal Trace")
            case .rayTracing: own.append("DXR")
            case .avx: own.append("AVX")
            case .windowsVersion(let version):
                rows.append(ImportRow(icon: "macwindow", title: windows(version), detail: say("An environment is always Windows 11.")))
            }
        }
        if !own.isEmpty { rows.insert(ImportRow(icon: "gearshape", title: list(own), detail: say("ExeHarbor chooses these itself.")), at: 0) }
        if !report.files.foreignFiles.isEmpty {
            rows.append(ImportRow(icon: "doc", title: say("\(report.files.foreignFiles.count) files an installer put in Windows’ own folders"),
                                  detail: say("A program that needs them asks for its installer again."), all: report.files.foreignFiles.joined(separator: "\n")))
        }
        if !report.registrations.isEmpty {
            rows.append(ImportRow(icon: "puzzlepiece", title: say("\(report.registrations.count) file types and shared parts registered with Windows"),
                                  detail: say("A program that needs them asks for its installer again."), all: report.registrations.joined(separator: "\n")))
        }
        if !report.services.isEmpty { rows.append(ImportRow(icon: "gearshape.2", title: say("Windows services of programs"), detail: list(report.services))) }
        for item in report.programSettings {
            switch item.kind {
            case .environmentVariables(let names):
                rows.append(ImportRow(icon: "terminal", title: say("Environment variables of \(item.program)"), detail: list(names)))
            case .locale(let locale): rows.append(ImportRow(icon: "globe", title: say("The language of \(item.program)"), detail: locale))
            case .arguments(let arguments):
                rows.append(ImportRow(icon: "terminal", title: say("Arguments of \(item.program), which is not in the list"), detail: arguments.joined(separator: " ")))
            }
        }
        let covered = report.components.filter(\.isCovered).map(\.name), missing = report.components.filter { !$0.isCovered }.map(\.name)
        if !missing.isEmpty { rows.append(ImportRow(icon: "square.and.arrow.down", title: list(missing), detail: say("Added with winetricks. ExeHarbor does not add them by itself."))) }
        if !covered.isEmpty { rows.append(ImportRow(icon: "checkmark.circle", title: list(covered), detail: say("Added with winetricks. ExeHarbor has its own."))) }
        func paths(_ reasons: [PrefixSurvey.Reason]) -> String { report.files.left.filter { reasons.contains($0.reason) }.map(\.path).joined(separator: "\n") }
        if !paths([.sharedWithMac]).isEmpty {
            rows.append(ImportRow(icon: "folder.badge.person.crop", title: say("Your Mac’s own folders, such as Documents"),
                                  detail: say("They are not part of the bottle. Saves in them are there for both."), all: paths([.sharedWithMac])))
        }
        if !paths([.otherProfile]).isEmpty { rows.append(ImportRow(icon: "person.2", title: say("Files of another Windows user"), detail: list(paths([.otherProfile]).split(separator: "\n").map { ($0 as NSString).lastPathComponent }))) }
        if !paths([.windows, .alreadyThere, .temporary]).isEmpty {
            rows.append(ImportRow(icon: "macwindow.on.rectangle", title: say("Windows itself and temporary files"), detail: say("The new environment has its own Windows, made for Apple silicon."),
                                  all: paths([.windows, .alreadyThere, .temporary])))
        }
        return rows
    }

    private static func windows(_ version: String) -> String {
        let name = ["win11": "11", "win10": "10", "win81": "8.1", "win8": "8", "win7": "7", "vista": "Vista", "winxp": "XP", "winxp64": "XP"][version]
        return "Windows \(name ?? version)"
    }

    // MARK: - After the import

    private static func hasSteam(_ programs: [ImportReport.Program]) -> Bool { programs.contains { $0.file.lastPathComponent.lowercased() == "steam.exe" } }

    static func nextSteps(_ report: ImportReport, programs: [ImportReport.Program]) -> [String] {
        var steps: [String] = []
        if hasSteam(programs) { steps.append(say("Sign in to Steam when it asks.")) }
        if !report.files.foreignFiles.isEmpty { steps.append(say("If a program asks for a missing file, run its installer in this environment.")) }
        return steps
    }

    /// Everything, with every path.
    static func text(_ report: ImportReport, of name: String, skipped: [String]) -> String {
        var lines = [say("What comes over from “\(name)”"), ""]
        func add(_ title: String, _ rows: [ImportRow]) {
            guard !rows.isEmpty else { return }
            lines += [title]
            for row in rows {
                lines.append("- " + row.title + (row.detail.isEmpty ? "" : ": " + row.detail))
                lines += row.all.split(separator: "\n").map { "    \($0)" }
            }
            lines.append("")
        }
        add(say("Comes over"), report.programs.map { ImportRow(icon: "", title: $0.name, detail: ($0.arguments.isEmpty ? [] : [$0.arguments.joined(separator: " ")]).joined()) }
            + comesOver(report) + report.files.drives.map { ImportRow(icon: "", title: say("Drive \($0.letter):"), detail: $0.target.path) })
        add(say("Needs your attention"), attention(report))
        add(say("Stays behind"), staysBehind(report))
        add(say("Files that could not be read"), skipped.map { ImportRow(icon: "", title: $0) })
        return lines.joined(separator: "\n")
    }
}
