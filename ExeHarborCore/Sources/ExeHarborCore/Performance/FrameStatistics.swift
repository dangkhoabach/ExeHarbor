import Foundation

/// What a run's frame times say. The lows are percentiles, as MangoHud, PresentMon and
/// CapFrameX's P1 count them: 99% (99.9%) of the frames were faster than the 1% (0.1%) low.
/// `slowestAverage` is the other definition in use, the average of the slowest 1% of the frames.
public struct FrameStatistics: Sendable, Equatable {
    /// Fewer frames than these say too little of the slowest 1% and 0.1%.
    public static let framesForOnePercent = 1000
    public static let framesForTenthPercent = 10000

    public let frameCount: Int
    /// Milliseconds in which the frames were shown, without the gaps.
    public let shownMs: Double
    public let averageFPS: Double
    public let onePercentLow: Double?
    public let tenthPercentLow: Double?
    public let slowestAverage: Double?
    public let medianMs: Double
    /// The part of the frames that took more than twice the median, 0...1.
    public let slowShare: Double

    /// Nil without a frame.
    public init?(intervals: [Float]) {
        let sorted = intervals.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        let count = sorted.count
        // The value that this part of the frames does not pass.
        func percentile(_ part: Double) -> Double { Double(sorted[max(0, Int((part * Double(count)).rounded(.up)) - 1)]) }
        frameCount = count
        shownMs = sorted.reduce(0) { $0 + Double($1) }
        averageFPS = Double(count) * 1000 / shownMs
        medianMs = percentile(0.5)
        onePercentLow = count >= Self.framesForOnePercent ? 1000 / percentile(0.99) : nil
        tenthPercentLow = count >= Self.framesForTenthPercent ? 1000 / percentile(0.999) : nil
        let slowest = sorted.suffix(count / 100)
        slowestAverage = count >= Self.framesForOnePercent ? Double(slowest.count) * 1000 / slowest.reduce(0) { $0 + Double($1) } : nil
        let limit = Float(medianMs * 2)
        slowShare = Double(count - (sorted.firstIndex { $0 > limit } ?? count)) / Double(count)
    }
}
