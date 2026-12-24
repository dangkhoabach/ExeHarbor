import ExeHarborCore
import Observation
import SwiftUI

/// The frame rate of each running program that writes one: with the Performance Overlay
/// extension and the overlay on for it, or for the Steam that started it. `FrameRecorder` reads
/// them; they are published here only while a view that shows them can be seen (`followsFrameRates`).
@MainActor @Observable
final class FrameRates {
    static let shared = FrameRates()

    /// By process. A program without a measured rate is not in it.
    private(set) var byProcess: [pid_t: Double] = [:]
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
        if !byProcess.isEmpty { byProcess = [:] }
    }

    private func read() {
        let rates = FrameRecorder.shared.rates
        if rates != byProcess { byProcess = rates }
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
