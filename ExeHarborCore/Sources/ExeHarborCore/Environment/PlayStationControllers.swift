import Foundation

/// How a PlayStation controller (DualShock 4, DualSense; Sony's vendor id
/// 054C) reaches Windows programs.
///
/// Wine reads these two as raw HID devices. On macOS only an Xbox controller
/// read that way is a gamepad, so programs that read controllers through
/// XInput, most PC games, do not see them. Through SDL they are gamepads, and
/// XInput lists them as Xbox controllers. Measured with a Bluetooth DualShock
/// 4: the raw path gives DirectInput and raw HID but no XInput controller; SDL
/// gives XInput with every button, both sticks and both triggers.
///
/// Every environment takes the SDL path; one can go back to the raw path for
/// Steam Input and games with PlayStation support of their own, which read the
/// touchpad, motion and light bar.
public enum PlayStationControllers {
    static let marker = ".exeharbor-playstation-controllers"

    public static func isApplied(in prefix: URL) -> Bool {
        FileManager.default.fileExists(atPath: prefix.appendingPathComponent(marker).path)
    }

    /// The baseline: the SDL path, in an environment made before there was a choice.
    public static func apply(to prefix: URL, engine: EngineLayout) async throws {
        guard !isApplied(in: prefix) else { return }
        try await EnvironmentStore.importRegistry(
            "Windows Registry Editor Version 5.00\n\n" + registry(raw: false), into: prefix, engine: engine)
        markApplied(in: prefix)
    }

    static func markApplied(in prefix: URL) {
        FileManager.default.createFile(atPath: prefix.appendingPathComponent(marker).path, contents: nil)
    }

    /// The registry section for winebus's per-vendor option, without the file header.
    static func registry(raw: Bool) -> String {
        """
        [HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Services\\WineBus\\Devices\\054C]
        "Hidraw"=dword:\(raw ? "00000001" : "00000000")

        """
    }
}
