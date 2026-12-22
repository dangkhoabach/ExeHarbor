import ExeHarborCore
import SwiftUI

/// What a program's main button does, the same on its card, its page and its icon in an environment:
/// it runs the program, and shows its window once it runs. A second copy is in the menus.
enum ProgramAction {
    case run, show

    /// Until its first window there is nothing to show.
    init(isRunning: Bool, isStarting: Bool) { self = isRunning && !isStarting ? .show : .run }

    var title: LocalizedStringKey {
        switch self {
        case .run: "Run"
        case .show: "Show"
        }
    }

    var systemImage: String {
        switch self {
        case .run: "play"
        case .show: "macwindow"
        }
    }
}

extension ProgramRecord {
    /// Steam runs once, and so do the games it starts: another start only reaches the running one.
    var opensMoreThanOnce: Bool { steamAppID == nil && !isSteamClient }
}

extension Library {
    func action(for program: ProgramRecord) -> ProgramAction {
        ProgramAction(isRunning: isRunning(program: program), isStarting: starting.contains(program.id))
    }

    /// The main button: the copy started last comes forward, or the program starts.
    func runOrShow(_ program: ProgramRecord) {
        if let item = running.last(where: { $0.programID == program.id }) { show(item) } else { launch(program) }
    }

    enum Opening: Equatable { case show(Running), run(ProgramRecord), inspect }

    /// What opening a file does, by its path on this Mac.
    nonisolated static func opening(_ path: String, programs: [ProgramRecord], running: [Running]) -> Opening {
        guard let program = programs.first(where: { $0.executablePath == path }) else { return .inspect }
        return running.last { $0.programID == program.id }.map(Opening.show) ?? .run(program)
    }
}
