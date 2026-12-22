import ExeHarborCore
import Observation
import SwiftUI

/// The frame rate of each running program that writes one: with the Performance Overlay
/// extension and the overlay on for it, or for the Steam that started it. Read once a second,
/// only while a view that shows it can be seen (`followsFrameRates`).
@MainActor @Observable
final class FrameRates {
    static let shared = FrameRates()

    /// By process. A program without a measured rate is not in it.
    private(set) var byProcess: [pid_t: Double] = [:]
    @ObservationIgnored private var readers: [pid_t: FrameRateReader] = [:]
    /// Views that show the rates now: the main window and the menu bar panel.
    @ObservationIgnored private var followers = 0

    fileprivate func follow() async {
        followers += 1
        while !Task.isCancelled {
            read()
            try? await Task.sleep(for: .seconds(1))
        }
        followers -= 1
        // Out of sight, a rate read before is no longer the present one.
        guard followers == 0 else { return }
        readers = [:]
        if !byProcess.isEmpty { byProcess = [:] }
    }

    private func read() {
        let library = Library.shared
        var next: [pid_t: FrameRateReader] = [:]
        if AppExtension.performanceOverlay.isAdded {
            for item in library.running {
                guard let program = library.programs.first(where: { $0.id == item.programID }),
                      writesFrameRate(program) else { continue }
                var reader = readers[item.id] ?? FrameRateReader(log: library.logFile(of: program), pid: item.id)
                reader.read()
                next[item.id] = reader
            }
        }
        readers = next
        let rates = next.compactMapValues(\.fps)
        if rates != byProcess { byProcess = rates }
    }

    private func writesFrameRate(_ program: ProgramRecord) -> Bool {
        program.overrides.metalHUD == true
            || program.steamAppID != nil && Library.shared.steamClient(in: program.environmentID)?.overrides.metalHUD == true
    }
}

private struct FollowsFrameRates: ViewModifier {
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .background(WindowVisibility(isVisible: $isVisible))
            .task(id: isVisible) {
                if isVisible { await FrameRates.shared.follow() }
            }
    }
}

extension View {
    /// Keeps `FrameRates` current while this view can be seen.
    func followsFrameRates() -> some View { modifier(FollowsFrameRates()) }
}
