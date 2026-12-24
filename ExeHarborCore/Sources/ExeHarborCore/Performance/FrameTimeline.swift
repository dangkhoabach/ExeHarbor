import Foundation

/// The frames of one run in order, with the stretches in which none was written.
public struct FrameTimeline: Sendable, Equatable {
    public private(set) var intervals: [Float] = []
    public private(set) var gpu: [Float] = []
    /// Milliseconds with no line from the HUD before the frame of that index: the game drew
    /// nothing, or its process gave way to another.
    public private(set) var gaps: [Int: Double] = [:]
    public private(set) var durationMs = 0.0

    /// Lines are a second apart, and their frame times fill it to within a few hundredths: more than this is a gap.
    static let gapMs = 1000.0

    public init(_ samples: [FrameLog.Sample]) {
        var last: Double?
        for sample in samples {
            let shown = sample.intervals.reduce(0) { $0 + Double($1) }
            if let time = sample.time, let last {
                let passed = (time < last ? time + 86400 : time) - last   // past midnight
                let missing = passed * 1000 - shown
                if missing > Self.gapMs {
                    gaps[intervals.count] = missing
                    durationMs += missing
                }
            }
            last = sample.time ?? last
            durationMs += shown
            intervals += sample.intervals
            gpu += sample.gpu
        }
    }

    /// A part of the run as wide as one column of a chart.
    public struct Column: Sendable, Equatable {
        public var fastest: Float
        public var slowest: Float
        public var average: Float

        public init(fastest: Float, slowest: Float, average: Float) {
            self.fastest = fastest
            self.slowest = slowest
            self.average = average
        }
    }

    /// The run cut into `count` equal parts of time, each with the frames that were on their way in it; nil in a gap.
    public func columns(_ count: Int) -> [Column?] {
        guard count > 0, durationMs > 0 else { return [] }
        var columns = [Column?](repeating: nil, count: count)
        var frames = [Int](repeating: 0, count: count)
        let scale = Double(count) / durationMs
        var elapsed = 0.0
        for (index, interval) in intervals.enumerated() {
            if !gaps.isEmpty, let gap = gaps[index] { elapsed += gap }
            let first = min(count - 1, Int(elapsed * scale))
            elapsed += Double(interval)
            let last = min(count - 1, max(first, Int((elapsed * scale).rounded(.up)) - 1))
            for column in first...last {
                if let present = columns[column] {
                    columns[column] = Column(fastest: min(present.fastest, interval), slowest: max(present.slowest, interval),
                                             average: present.average + interval)
                } else {
                    columns[column] = Column(fastest: interval, slowest: interval, average: interval)
                }
                frames[column] += 1
            }
        }
        for index in columns.indices where frames[index] > 0 { columns[index]!.average /= Float(frames[index]) }
        return columns
    }

    /// One row a frame, with `note` in the first line behind a `#`.
    public func csv(note: String) -> String {
        var text = "# \(note.replacingOccurrences(of: "\n", with: " "))\nframe,elapsed_ms,frametime_ms,gpu_ms\n"
        text.reserveCapacity(intervals.count * 32)
        var elapsed = 0.0
        for index in intervals.indices {
            elapsed += (gaps[index] ?? 0) + Double(intervals[index])
            text += "\(index + 1),\(Self.decimal(elapsed)),\(Self.decimal(Double(intervals[index]))),\(Self.decimal(Double(gpu[index])))\n"
        }
        return text
    }

    /// Two places and a point in every language: the HUD writes two.
    private static func decimal(_ value: Double) -> String {
        let hundredths = Int((value * 100).rounded())
        let rest = hundredths % 100
        return "\(hundredths / 100).\(rest < 10 ? "0" : "")\(rest)"
    }
}
