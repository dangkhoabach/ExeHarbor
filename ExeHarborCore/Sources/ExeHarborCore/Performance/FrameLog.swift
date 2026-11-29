import Foundation

/// A game's frame rate, from the lines the Metal HUD writes once a second to
/// the program's stderr (`MTL_HUD_LOG_ENABLED`, `MTL_LOG_TO_STDERR`), which
/// its Mac app sends to its log:
///
///     <date> <name>[<pid>:<thread>] metal-HUD: <first frame>,<Metal MB>,<process MB>,<interval ms>,<GPU ms>,…
///
/// macOS gives no other way to a game's frame rate from outside it (checked
/// on 27.3: the system log gets none of these lines, and Core Animation's
/// per-frame signposts are dropped).
public enum FrameLog {
    /// The HUD, invisible, writing those lines.
    public static let environment = ["MTL_HUD_ENABLED": "1", "MTL_HUD_OPACITY": "0", "MTL_HUD_LOG_ENABLED": "1",
                                     "MTL_LOG_TO_STDERR": "1", "MTL_HUD_DISABLE_MENU_BAR": "1"]
    public static let marker = "metal-HUD: "

    /// The frame rate of the last line of `pid` in `text`, or nil when it has none.
    public static func frameRate(in text: String, pid: pid_t) -> Double? {
        let tag = "[\(pid):"
        for line in text.split(separator: "\n").reversed() where line.contains(tag) {
            if let rate = frameRate(ofLine: line) { return rate }
        }
        return nil
    }

    static func frameRate(ofLine line: Substring) -> Double? {
        guard let start = line.range(of: marker)?.upperBound else { return nil }
        let values = line[start...].split(separator: ",").compactMap { Double($0) }
        // After three values, each frame is its interval then its GPU time.
        let intervals = values.dropFirst(3).enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element)
        let total = intervals.reduce(0, +)
        return total > 0 ? Double(intervals.count) * 1000 / total : nil
    }
}
