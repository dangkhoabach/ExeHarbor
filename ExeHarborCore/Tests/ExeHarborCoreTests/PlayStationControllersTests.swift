import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct PlayStationControllersTests {
    @Test func sonyControllersTakeTheSDLPathUnlessAnEnvironmentAsksForRaw() {
        let key = "[HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Services\\WineBus\\Devices\\054C]"
        #expect(PlayStationControllers.registry(raw: false).contains(key))
        #expect(PlayStationControllers.registry(raw: false).contains("\"Hidraw\"=dword:00000000"))
        #expect(PlayStationControllers.registry(raw: true).contains("\"Hidraw\"=dword:00000001"))
        #expect(EnvironmentOptions().playStationControllersRaw == false)
    }

    @Test func optionsSavedBeforeTheSettingKeepTheirValues() throws {
        let old = Data(#"{"commandIsControl":false,"retina":true,"sharesUserFolders":false}"#.utf8)
        let options = try JSONDecoder().decode(EnvironmentOptions.self, from: old)
        #expect(options == EnvironmentOptions(commandIsControl: false, retina: true, sharesUserFolders: false, playStationControllersRaw: false))
    }

    @Test func everyWineProcessLetsSDLReadControllersInTheBackground() {
        let env = EnvironmentStore.baseEnvironment(prefix: URL(fileURLWithPath: "/tmp/prefix"))
        #expect(env["SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS"] == "1")
    }

    @Test func anEnvironmentWithoutItIsBroughtUpToTheBaseline() throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: prefix) }
        #expect(EnvironmentStore.missingBaseline(in: prefix).contains(.playStationControllers))
        PlayStationControllers.markApplied(in: prefix)
        #expect(!EnvironmentStore.missingBaseline(in: prefix).contains(.playStationControllers))
    }
}
