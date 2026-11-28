import Foundation
import Observation

/// Low Power Mode, kept current: macOS posts a notification when it changes,
/// so a page that shows the warning updates without being opened again.
@MainActor @Observable
final class PowerState {
    static let shared = PowerState()

    private(set) var isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled

    private init() {
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                PowerState.shared.isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }
}
