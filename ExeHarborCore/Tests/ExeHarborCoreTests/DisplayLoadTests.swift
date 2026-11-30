import Testing
@testable import ExeHarborCore

@Suite struct DisplayLoadTests {
    func external(_ w: Int, _ h: Int, _ hz: Double) -> DisplayMode {
        DisplayMode(pixelWidth: w, pixelHeight: h, refreshRate: hz, isBuiltIn: false)
    }

    @Test func externalDisplaysAboveWhatWasSeenSafeAreNamed() {
        // A 2560×1440 display in HiDPI at 170 Hz: the setup that ended in a kernel panic.
        let hiDPI = external(5120, 2880, 170)
        #expect(DisplayLoad.demanding([hiDPI]) == [hiDPI])
        #expect(DisplayLoad.demanding([external(5120, 2880, 60)]).count == 1)
        // What was seen safe, and lighter.
        #expect(DisplayLoad.demanding([external(2560, 1440, 180), external(1920, 1080, 120)]).isEmpty)
        // A 4K display at 60 Hz is lighter too; a 5K one at 60 Hz is not.
        #expect(DisplayLoad.demanding([external(3840, 2160, 60)]).isEmpty)
        // An unknown refresh rate counts as 60 Hz.
        #expect(DisplayLoad.demanding([external(5120, 2880, 0)]).count == 1)
    }

    @Test func theBuiltInDisplayIsNeverNamed() {
        // It runs through another display controller and never panicked.
        #expect(DisplayLoad.demanding([DisplayMode(pixelWidth: 3600, pixelHeight: 2338, refreshRate: 120, isBuiltIn: true)]).isEmpty)
    }
}
