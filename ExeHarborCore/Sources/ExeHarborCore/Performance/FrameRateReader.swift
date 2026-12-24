import Foundation

/// Follows the frame times of one process in a program's log (`FrameLog`), from the lines written
/// after it was made. No new line for three seconds is no frame rate, never the last one again.
public struct FrameRateReader: Sendable {
    /// A log is cut back to nothing past this: the frame times add about 1.5 KB a second.
    public static let logLimit: UInt64 = 16 << 20

    public private(set) var fps: Double?
    public let log: URL
    public let pid: pid_t
    private var offset: UInt64
    private var lastLine = Date.distantPast

    public init(log: URL, pid: pid_t) {
        self.log = log
        self.pid = pid
        offset = Self.size(of: log)
    }

    /// The new whole lines of the process since the last call.
    @discardableResult
    public mutating func read(at now: Date = Date()) -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return [] }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        if end < offset { offset = 0 }   // removed or cut since
        try? handle.seek(toOffset: end - offset > Self.logLimit ? end - Self.logLimit : offset)
        let data = (try? handle.read(upToCount: Int(Self.logLimit))) ?? Data()
        var lines: [Data] = []
        if let lastNewline = data.lastIndex(of: FrameLog.newline) {
            offset = ((try? handle.offset()) ?? end) - UInt64(data.endIndex - (lastNewline + 1))
            lines = FrameLog.lines(in: data[...lastNewline], pid: pid)
        }
        if let sample = lines.last.flatMap(FrameLog.Sample.init) {
            let total = sample.intervals.reduce(0) { $0 + Double($1) }
            if total > 0 {
                fps = Double(sample.intervals.count) * 1000 / total
                lastLine = now
            }
        }
        if now.timeIntervalSince(lastLine) > 3 { fps = nil }
        return lines
    }

    /// Empties a log past the limit, once everyone who follows it has read it.
    /// Safe while the program writes: its Mac app opened the log with O_APPEND.
    public static func cutBack(_ log: URL) {
        guard size(of: log) > logLimit else { return }
        try? FileHandle(forWritingTo: log).truncate(atOffset: 0)
    }

    private static func size(of log: URL) -> UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? UInt64) ?? 0
    }
}
