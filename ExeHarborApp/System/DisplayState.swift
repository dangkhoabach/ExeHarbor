import AppKit
import CoreGraphics
import ExeHarborCore
import Observation

/// The external displays macOS drives harder than what was seen safe during a
/// game (DisplayLoad), kept current as displays are connected or their mode changes.
@MainActor @Observable
final class DisplayState {
    static let shared = DisplayState()

    private(set) var demanding: [DisplayMode] = DisplayState.read()

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DisplayState.shared.demanding = DisplayState.read() }
        }
    }

    private static func read() -> [DisplayMode] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return DisplayLoad.demanding(ids.prefix(Int(count)).compactMap { id in
            CGDisplayCopyDisplayMode(id).map {
                DisplayMode(pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, refreshRate: $0.refreshRate,
                            isBuiltIn: CGDisplayIsBuiltin(id) != 0)
            }
        })
    }
}
