import Darwin
import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct SystemSensorsTests {
    @Test func cpuUsageIsTheBusyShareOfTicksBetweenReadings() {
        let old = CPUTicks(busy: 100, total: 1000)
        #expect(CPUTicks.usage(from: old, to: CPUTicks(busy: 400, total: 2000)) == 0.3)
        // No time passed, or a counter went back: nothing to say.
        #expect(CPUTicks.usage(from: old, to: old) == 0)
        #expect(CPUTicks.usage(from: old, to: CPUTicks(busy: 50, total: 2000)) == 0)
    }

    @Test func readsThisMac() {
        let sensors = SystemSensors()
        _ = sensors.sample()
        let sample = sensors.sample()
        #expect(sample.memoryTotal > 0)
        #expect(sample.memoryUsed > 0 && sample.memoryUsed < sample.memoryTotal)
        #expect((0...1).contains(sample.cpu))
    }

    @Test func parsesArguments() {
        var bytes: [UInt8] = [2, 0, 0, 0]
        bytes += Array("/path/wine".utf8) + [0, 0, 0]
        for s in ["C:\\Games\\Game.exe", "", "MTL_HUD_ENABLED=1"] { bytes += Array(s.utf8) + [0] }
        #expect(ProcessArguments.parse(bytes) == ["C:\\Games\\Game.exe", ""])
        #expect(ProcessArguments.parse(Array(bytes.prefix(20))) == nil)
    }

    @Test func readsItsOwnProcess() {
        #expect(ProcessArguments.of(getpid())?.first == CommandLine.arguments.first)
    }

    @Test func readsWhenAProcessStarted() throws {
        let before = Date(), process = try Process.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"])
        let started = try #require(ProcessArguments.startDate(of: process.processIdentifier))
        #expect(started > before.addingTimeInterval(-0.1) && started <= Date())
        process.terminate()
        process.waitUntilExit()
        #expect(ProcessArguments.startDate(of: process.processIdentifier) == nil)
    }
}
