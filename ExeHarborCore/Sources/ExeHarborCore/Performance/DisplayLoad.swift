import Foundation

/// A display as macOS drives it: the pixels it draws each frame (in HiDPI
/// twice the size it looks like in each direction) and how often.
public struct DisplayMode: Sendable, Equatable {
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// 0 when macOS does not say: taken as 60 Hz.
    public var refreshRate: Double
    public var isBuiltIn: Bool

    public init(pixelWidth: Int, pixelHeight: Int, refreshRate: Double, isBuiltIn: Bool) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.isBuiltIn = isBuiltIn
    }

    public var pixelsPerSecond: Double {
        Double(pixelWidth * pixelHeight) * (refreshRate > 0 ? refreshRate : 60)
    }
}

/// External displays that macOS drives harder than what was seen safe during a game.
/// On an M3 Pro, a 3D game with an external display at 5120×2880 pixels (a 2560×1440
/// display in HiDPI) at 170 Hz, and once at 5K, ended in a kernel panic (AMCC error
/// naming the external display controller), with DXMT and with D3DMetal alike; the same
/// display without HiDPI, 2560×1440 at 180 Hz, or the built-in display, did not.
public enum DisplayLoad {
    public static let safeExternalPixelsPerSecond = 2560.0 * 1440 * 180

    public static func demanding(_ displays: [DisplayMode]) -> [DisplayMode] {
        displays.filter { !$0.isBuiltIn && $0.pixelsPerSecond > safeExternalPixelsPerSecond }
    }
}
