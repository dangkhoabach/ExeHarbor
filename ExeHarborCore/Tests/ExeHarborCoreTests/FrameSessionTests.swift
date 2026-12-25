import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct FrameSessionTests {
    /// A line as the HUD writes it: `frames` are pairs of milliseconds, interval and GPU.
    static func line(_ time: String, pid: Int = 7, first: Int = 1, _ frames: [(Double, Double)]) -> String {
        "2026-12-24 \(time) wine[\(pid):99] metal-HUD: \(first),100.00,900.50," + frames.map { "\($0.0),\($0.1)," }.joined() + "\n"
    }

    static func line(pid: Int = 7, _ frames: [(Double, Double)]) -> String { line("10:00:00.000", pid: pid, frames) }

    @Test func everyFrameOfAProcessIsReadOnce() {
        let text = Self.line("10:00:00.500", first: 1, [(16.67, 3.5), (33.33, 4)]) + "0024:fixme:d3d:x\n"
            + Self.line("10:00:01.500", first: 3, [(8.33, 1)])
        let samples = FrameLog.frames(in: Data(text.utf8), pid: 7)
        #expect(samples.map(\.firstFrame) == [1, 3])
        #expect(samples.flatMap(\.intervals) == [16.67, 33.33, 8.33])
        #expect(samples.flatMap(\.gpu) == [3.5, 4, 1])
        #expect(samples[0].time == 36000.5)
        #expect(samples[0].metalMB == 100 && samples[0].processMB == 900.5)
    }

    @Test func linesOfOtherProcessesAreLeftOut() {
        let text = Self.line(pid: 7, [(10, 1)]) + Self.line(pid: 77, [(20, 1)]) + Self.line(pid: 8, [(30, 1)])
        #expect(FrameLog.frames(in: Data(text.utf8), pid: 7).flatMap(\.intervals) == [10])
        #expect(FrameLog.frames(in: Data(text.utf8)).flatMap(\.intervals) == [10, 20, 30])
        // A name with a pid of its own in it, or the marker in another program's words, is no line of frames.
        #expect(FrameLog.frames(in: Data("x[7:1] says metal-HUD: nothing\n".utf8), pid: 7).isEmpty)
    }

    private func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("frames-\(UUID().uuidString)") }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    @Test func aLineCutShortIsKeptForTheNextRead() throws {
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file) }
        try "before\n".write(to: file, atomically: true, encoding: .utf8)
        var reader = FrameRateReader(log: file, pid: 7)
        let whole = Self.line([(10, 1), (20, 2)])
        try append(Self.line([(5, 1)]) + whole.prefix(60), to: file)
        #expect(FrameLog.frames(in: reader.read()[0]).flatMap(\.intervals) == [5])
        #expect(reader.read().isEmpty)
        try append(String(whole.dropFirst(60)), to: file)
        let lines = reader.read()
        #expect(lines.count == 1)
        #expect(FrameLog.frames(in: lines[0]).flatMap(\.intervals) == [10, 20])
    }

    @Test func aLogIsCutBackOnlyPastItsLimit() throws {
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 65, count: Int(FrameRateReader.logLimit)).write(to: file)
        var reader = FrameRateReader(log: file, pid: 7)
        FrameRateReader.cutBack(file)
        #expect(FileManager.default.contents(atPath: file.path)?.count == Int(FrameRateReader.logLimit))
        try append("\n" + Self.line([(10, 1)]), to: file)
        // What was written up to now is read first; what comes after the cut is read from its start.
        #expect(reader.read().count == 1)
        FrameRateReader.cutBack(file)
        #expect(FileManager.default.contents(atPath: file.path)?.isEmpty == true)
        try append(Self.line([(20, 1)]), to: file)
        #expect(reader.read().count == 1)
    }

    @Test func onePercentLowIsTheNinetyNinthPercentileOfFrameTimes() throws {
        // 1000 frames: 985 of 10 ms, 10 of 20 ms, 5 of 50 ms. 99% take 20 ms or less.
        let intervals = [Float](repeating: 50, count: 5) + [Float](repeating: 10, count: 985) + [Float](repeating: 20, count: 10)
        let s = try #require(FrameStatistics(intervals: intervals))
        #expect(s.frameCount == 1000)
        #expect(s.shownMs == 10_300)                               // 985 × 10 + 10 × 20 + 5 × 50
        #expect(abs(s.averageFPS - 97.087) < 0.001)                // 1,000,000 / 10,300
        #expect(s.medianMs == 10)
        #expect(s.onePercentLow == 50)                             // 1000 / 20
        // The ten slowest: 5 of 50 ms and 5 of 20 ms, 35 ms on average.
        let slowest = try #require(s.slowestAverage)
        #expect(abs(slowest - 28.5714) < 0.001)                    // 1000 / 35
        #expect(s.tenthPercentLow == nil)
        #expect(s.slowShare == 0.005)                              // more than twice the median: the 50s
    }

    @Test func tooFewFramesGiveNoLows() throws {
        let few = try #require(FrameStatistics(intervals: [Float](repeating: 10, count: 999)))
        #expect(few.averageFPS == 100 && few.onePercentLow == nil && few.slowestAverage == nil)
        let many = try #require(FrameStatistics(intervals: [Float](repeating: 10, count: 10_000)))
        #expect(many.onePercentLow == 100 && many.tenthPercentLow == 100)
        #expect(FrameStatistics(intervals: []) == nil)
    }

    @Test func aSessionFileReadsBackWhatWasWritten() throws {
        let storage = StorageLayout(root: temporary())
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let program = UUID(), file = FrameSessionFile(session: UUID(), program: program, storage: storage)
        #expect(try file.finish() == nil)
        let lines = [Self.line("10:00:00.000", [(500, 1), (500, 2)]), Self.line("10:00:01.000", first: 3, [(1000, 3)])]
        for line in lines { try file.append([Data(line.dropLast().utf8)]) }
        let finished = try #require(try file.finish())
        #expect(finished.intervals == [500, 500, 1000] && finished.gpu == [1, 2, 3])
        #expect(try file.read() == finished)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.frameSessions(of: program).path).count == 1)
        // One that ExeHarbor did not get to finish goes at the next start; the finished ones stay.
        let cut = FrameSessionFile(session: UUID(), program: program, storage: storage)
        try cut.append([Data(lines[0].utf8)])
        FrameSessionFile.removeUnfinished(in: storage)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.frameSessions(of: program).path) == [file.url.lastPathComponent])
        file.remove()
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
    }

    @Test func aMissingSecondShowsAsAGap() {
        func timeline(_ lines: String...) -> FrameTimeline { FrameTimeline(FrameLog.frames(in: Data(lines.joined().utf8))) }
        // A line's frames end about when it is written, give or take a few hundredths.
        let steady = timeline(Self.line("10:00:01.000", [(500, 1), (500, 1)]), Self.line("10:00:02.040", first: 5, [(500, 1), (500, 1)]))
        #expect(steady.gaps.isEmpty && steady.durationMs == 2000)
        // Two lines are missing before the last one.
        let broken = timeline(Self.line("10:00:01.000", [(1000, 1)]), Self.line("10:00:04.000", [(500, 1), (500, 1)]))
        #expect(broken.gaps == [1: 2000] && broken.durationMs == 4000)
        #expect(broken.columns(4) == [.init(fastest: 1000, slowest: 1000, average: 1000), nil, nil,
                                      .init(fastest: 500, slowest: 500, average: 500)])
        // Midnight is no gap of a day.
        #expect(timeline(Self.line("23:59:59.900", [(1000, 1)]), Self.line("00:00:00.900", [(1000, 1)])).gaps.isEmpty)
        // One long frame is a frame, not a gap.
        #expect(timeline(Self.line("10:00:01.000", [(1000, 1)]), Self.line("10:00:05.000", [(4000, 1)])).gaps.isEmpty)
    }

    @Test func csvHasOneRowPerFrame() {
        let timeline = FrameTimeline(FrameLog.frames(in: Data(Self.line([(16.67, 3.5), (8.05, 0)]).utf8)))
        #expect(timeline.csv(note: "Game\n60 fps") == """
        # Game 60 fps
        frame,elapsed_ms,frametime_ms,gpu_ms
        1,16.67,16.67,3.50
        2,24.72,8.05,0.00

        """)
    }

    @Test func sessionsLeaveWithTheirProgram() throws {
        let database = try AppDatabase()
        let environment = EnvironmentRecord(name: "Default", engine: "e", isDefault: true)
        try database.save(environment)
        let program = ProgramRecord(environmentID: environment.id, name: "Game", executablePath: "/x/Game.exe")
        try database.save(program)
        let launch = try database.insert(LaunchRecord(programID: program.id))
        let statistics = try #require(FrameStatistics(intervals: [10, 10]))
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        var sessions = (0..<4).map { index in
            FrameSessionRecord(programID: program.id, launchID: launch.id, startedAt: start.addingTimeInterval(Double(index) * 60),
                               endedAt: start.addingTimeInterval(Double(index) * 60 + 30), statistics: statistics, engine: "e", graphics: "automatic")
        }
        sessions[0].isPinned = true
        for session in sessions { try database.save(session) }
        #expect(try database.frameSessions(of: program.id) == sessions.reversed())
        // The oldest is pinned: the next one goes.
        #expect(try database.trimFrameSessions(of: program.id, keeping: 2) == [sessions[1].id])
        #expect(try database.frameSessions(of: program.id).map(\.id) == [sessions[3].id, sessions[2].id, sessions[0].id])
        try database.deleteProgram(program.id)
        #expect(try database.frameSessions(of: program.id).isEmpty)
    }
}
