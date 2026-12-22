import CoreGraphics
import Darwin
import Foundation

/// When a process shows its first window, for the launch history. Owner and
/// size of other apps' windows need no Screen Recording permission.
enum WindowWatcher {
    /// Milliseconds from `start` to the first window of `pid`, or nil after
    /// `timeout` seconds (a console program, or one that crashed). A window
    /// that a process under `folder` opens after the call counts too: the
    /// engine starts the processes a program starts itself, which may own its
    /// window (Steam's is its web helper's), with no link to `pid` to follow.
    /// Without `folder`, only the windows of `pid`.
    static func firstWindow(of pid: pid_t, orNewWindowUnder folder: String?, since start: Date, timeout: TimeInterval = 180) async -> Int? {
        let earlier = Set(windows().compactMap { $0[kCGWindowNumber as String] as? Int })
        while Date().timeIntervalSince(start) < timeout {
            // Its process gone, a window from then on is another start's: a program quit
            // after a minute without a window took the next start's window as its own.
            guard isAlive(pid) else { return nil }
            let found = windows().contains { window in
                guard let owner = window[kCGWindowOwnerPID as String] as? pid_t,
                      window[kCGWindowLayer as String] as? Int == 0,
                      let bounds = window[kCGWindowBounds as String] as? [String: Double],
                      (bounds["Width"] ?? 0) >= 40 && (bounds["Height"] ?? 0) >= 40 else { return false }
                if owner == pid { return true }
                guard let folder, let number = window[kCGWindowNumber as String] as? Int, !earlier.contains(number) else { return false }
                return executablePath(of: owner)?.hasPrefix(folder) == true
            }
            if found { return Int(Date().timeIntervalSince(start) * 1000) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// The processes with a window a person could use, those on screen now and all others apart.
    static func windowOwners() -> (onScreen: Set<pid_t>, elsewhere: Set<pid_t>) {
        func owners(_ windows: [[String: Any]]) -> Set<pid_t> {
            Set(windows.compactMap { window in
                guard let bounds = window[kCGWindowBounds as String] as? [String: Double],
                      (bounds["Width"] ?? 0) >= 100 && (bounds["Height"] ?? 0) >= 60 else { return nil }
                return window[kCGWindowOwnerPID as String] as? pid_t
            })
        }
        let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let onScreen = owners(windows())
        return (onScreen, owners(all).subtracting(onScreen))
    }

    private static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    private static func windows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
