import CoreGraphics
import Foundation

/// When a process shows its first window, for the launch history. Owner and
/// size of other apps' windows need no Screen Recording permission.
enum WindowWatcher {
    /// Milliseconds from `start` to the first window of `pid`, or nil after
    /// `timeout` seconds (a console program, or one that crashed).
    static func firstWindow(of pid: pid_t, since start: Date, timeout: TimeInterval = 180) async -> Int? {
        while Date().timeIntervalSince(start) < timeout {
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let found = windows.contains { window in
                guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                      window[kCGWindowLayer as String] as? Int == 0,
                      let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return false }
                return (bounds["Width"] ?? 0) >= 40 && (bounds["Height"] ?? 0) >= 40
            }
            if found { return Int(Date().timeIntervalSince(start) * 1000) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }
}
