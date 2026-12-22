import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct FrameLogTests {
    // As Heaven wrote them through Wine, shortened.
    let log = """
    2026-11-30 02:57:28.412 wine[25778:1238909] metal-HUD: 2051,835.67,1727.51,25.00,26.15,25.00,26.72,30.00,25.50
    0024:fixme:d3d:something
    2026-11-30 02:57:29.430 wine[30001:1] metal-HUD: 10,1.00,2.00,8.33,1.00,8.33,1.00
    2026-11-30 02:57:29.431 wine[25778:1238909] metal-HUD: 2088,835.67,1727.51,27.00,26.15,27.00,26.72,27.00,25.50

    """

    @Test func frameRateIsFramesOverTheirIntervals() {
        // Three frames of 27 ms: 37 frames a second, from the last line of that process.
        #expect(FrameLog.frameRate(in: log, pid: 25778).map { ($0 * 10).rounded() / 10 } == 37)
        #expect(FrameLog.frameRate(in: log, pid: 30001).map { $0.rounded() } == 120)
        #expect(FrameLog.frameRate(in: log, pid: 999) == nil)
    }

    @Test func aLineCutShortStillCounts() {
        // The writer may be in the middle of a line when it is read.
        #expect(FrameLog.frameRate(in: "x wine[7:1] metal-HUD: 1,2,3,20.00,1.0,20.0", pid: 7) == 50)
        #expect(FrameLog.frameRate(in: "x wine[7:1] metal-HUD: 1,2,", pid: 7) == nil)
    }

    @Test func theReaderFollowsNewLinesAndForgetsAnOldRate() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("frames-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: file) }
        func write(_ text: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        }
        // What was there before it started is another moment's.
        try "x wine[7:1] metal-HUD: 1,2,3,10.00,1.0\n".write(to: file, atomically: true, encoding: .utf8)
        var reader = FrameRateReader(log: file, pid: 7)
        let start = Date()
        reader.read(at: start)
        #expect(reader.fps == nil)
        try write("x wine[7:1] metal-HUD: 1,2,3,20.00,1.0,20.00,1.0\nx wine[7:1] metal-HUD: 1,2,3,40")
        reader.read(at: start)
        #expect(reader.fps == 50)   // the line still being written waits
        try write(".00,1.0\n")
        reader.read(at: start.addingTimeInterval(1))
        #expect(reader.fps == 25)
        // Another process of the program keeps writing: this one's rate still ends.
        try write("x wine[8:1] metal-HUD: 1,2,3,10.00,1.0\n")
        reader.read(at: start.addingTimeInterval(3))
        #expect(reader.fps == 25)
        reader.read(at: start.addingTimeInterval(5))
        #expect(reader.fps == nil)
        // The program ran again and emptied its log.
        try FileHandle(forWritingTo: file).truncate(atOffset: 0)
        try write("x wine[7:1] metal-HUD: 1,2,3,10.00,1.0\n")
        reader.read(at: start.addingTimeInterval(6))
        #expect(reader.fps == 100)
    }
}
