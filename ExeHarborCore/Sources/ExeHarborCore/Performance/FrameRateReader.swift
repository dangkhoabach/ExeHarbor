import Foundation

/// Follows the frame rate of one process in a program's log (`FrameLog`), from the lines written
/// after it was made. No new line for three seconds is no frame rate, never the last one again.
public struct FrameRateReader: Sendable {
    /// A log is cut back to nothing past this: the frame times add about 1.5 KB a second.
    public static let logLimit: UInt64 = 16 << 20

    public private(set) var fps: Double?
    private let log: URL
    private let pid: pid_t
    private var offset: UInt64
    private var lastLine = Date.distantPast

    public init(log: URL, pid: pid_t) {
        self.log = log
        self.pid = pid
        offset = (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? UInt64) ?? 0
    }

    /// The new whole lines of the log since the last call.
    public mutating func read(at now: Date = Date()) {
        guard let handle = try? FileHandle(forUpdating: log) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        if end > Self.logLimit {
            // Safe while the program writes: its Mac app opened the log with O_APPEND.
            try? handle.truncate(atOffset: 0)
            offset = 0
            return
        }
        if end < offset { offset = 0 }   // removed or cut since
        try? handle.seek(toOffset: max(offset, end > 256 << 10 ? end - (256 << 10) : 0))
        let data = (try? handle.readToEnd()) ?? Data()
        if let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) {
            offset = end - UInt64(data.endIndex - (lastNewline + 1))
            if let rate = FrameLog.frameRate(in: String(decoding: data[...lastNewline], as: UTF8.self), pid: pid) {
                fps = rate
                lastLine = now
                return
            }
        }
        if now.timeIntervalSince(lastLine) > 3 { fps = nil }
    }
}
