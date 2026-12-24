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
        for line in lines(in: Data(text.utf8), pid: pid).reversed() {
            guard let sample = Sample(line: line) else { continue }
            let total = sample.intervals.reduce(0) { $0 + Double($1) }
            if total > 0 { return Double(sample.intervals.count) * 1000 / total }
        }
        return nil
    }

    /// Every frame of one process, line by line, oldest first; of all of them without `pid`.
    public static func frames(in data: Data, pid: pid_t? = nil) -> [Sample] {
        lines(in: data, pid: pid).compactMap(Sample.init)
    }

    /// The lines of the HUD in `data`, without their line breaks: those of `pid`, or all.
    static func lines(in data: Data, pid: pid_t? = nil) -> [Data] {
        let tag = pid.map { Data("[\($0):".utf8) }
        var found: [Data] = []
        var from = data.startIndex
        while let hit = data.range(of: markerBytes, in: from..<data.endIndex) {
            let start = data[from..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? from
            let end = data[hit.upperBound...].firstIndex(of: newline) ?? data.endIndex
            if tag.map({ data.range(of: $0, in: start..<hit.lowerBound) != nil }) ?? true { found.append(data[start..<end]) }
            from = end
        }
        return found
    }

    private static let markerBytes = Data(marker.utf8)
    static let newline = UInt8(ascii: "\n")

    /// One line: the frames shown since the one before.
    public struct Sample: Sendable, Equatable {
        /// Seconds since midnight at which it was written; nil when the line does not start with a time.
        public var time: Double?
        /// The HUD's count of the first frame. Frames of a game that has several in flight are
        /// counted before they are shown, so the next line's may be a few off either way: a
        /// missing line shows in `time`, not here.
        public var firstFrame: Int
        public var metalMB: Double
        public var processMB: Double
        /// Milliseconds since the frame before, and the graphics chip's time, for each frame.
        public var intervals: [Float]
        public var gpu: [Float]

        /// Read byte by byte: an hour of a game has several hundred thousand numbers.
        init?(line: Data) {
            guard let marker = line.range(of: markerBytes) else { return nil }
            var values: [Float] = []
            var number = 0.0, scale = 0.0, digits = 0
            func close() {
                if digits > 0 { values.append(Float(scale > 0 ? number / scale : number)) }
                (number, scale, digits) = (0, 0, 0)
            }
            for byte in line[marker.upperBound...] {
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"):
                    number = number * 10 + Double(byte - UInt8(ascii: "0"))
                    scale *= 10
                    digits += 1
                case UInt8(ascii: "."): scale = 1
                case UInt8(ascii: ","): close()
                default: break
                }
            }
            close()
            guard values.count > 3 else { return nil }
            time = Self.time(line)
            firstFrame = Int(values[0])
            metalMB = Double(values[1])
            processMB = Double(values[2])
            // After three values, each frame is its interval then its GPU time.
            intervals = stride(from: 3, to: values.count, by: 2).map { values[$0] }
            gpu = stride(from: 3, to: values.count, by: 2).map { $0 + 1 < values.count ? values[$0 + 1] : 0 }
        }

        /// `2026-11-30 02:57:28.412` at the start of the line.
        private static func time(_ line: Data) -> Double? {
            let text = String(decoding: line.prefix(23), as: UTF8.self)
            let parts = text.split(separator: " ")
            guard parts.count == 2, parts[0].count == 10 else { return nil }
            let clock = parts[1].split(separator: ":").compactMap { Double($0) }
            return clock.count == 3 ? clock[0] * 3600 + clock[1] * 60 + clock[2] : nil
        }
    }
}
