import ExeHarborCore
import Foundation
import Testing
@testable import ExeHarbor

@Suite("App")
@MainActor
struct AppTests {
    @Test func aboutReadsVersionAndReleaseDate() {
        let info = AboutInfo(info: ["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "1.0.0", "AppReleaseDate": "2026-11-28"])
        #expect(info.versionText == "1.0.0")
        #expect(info.releaseDate?.year == 2026)
        #expect(AboutInfo(info: ["CFBundleShortVersionString": "1.0", "CFBundleVersion": "7"]).versionText == "1.0 (7)")
    }

    @Test func errorsReadInVietnamese() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "languagePreference")
        defer { defaults.set(saved, forKey: "languagePreference") }
        defaults.set("vi", forKey: "languagePreference")
        #expect(ErrorText.describe(EngineInstaller.Failure.notAppleSilicon) == "Engine chỉ chạy trên máy Mac dùng Apple silicon.")
        let space = ErrorText.describe(EngineInstaller.Failure.notEnoughSpace(needed: 2_000_000_000, available: 1_000_000_000))
        #expect(space.hasPrefix("Engine và môi trường Windows đầu tiên cần 2"))
        #expect(ErrorText.describe(ComponentInstaller.Failure.installerFailed("VC++", 5)) == "VC++ không cài được (mã 5).")
        #expect(ErrorText.describe(URLError(.notConnectedToInternet)).hasPrefix("Máy Mac chưa kết nối internet"))
        defaults.set("en", forKey: "languagePreference")
        #expect(ErrorText.describe(Downloader.Failure.http(404)) == "The server answered 404.")
    }

    @Test func acceptsWindowsFilesOnly() {
        #expect(SupportedFiles.accepts(URL(fileURLWithPath: "/x/Setup.EXE")))
        #expect(SupportedFiles.accepts(URL(fileURLWithPath: "/x/tool.msi")))
        #expect(!SupportedFiles.accepts(URL(fileURLWithPath: "/x/readme.txt")))
    }

    @Test func theBundleCarriesItsResources() throws {
        let rules = try #require(Bundle.main.url(forResource: "compat-rules", withExtension: "json"))
        #expect(try !CompatDatabase(json: Data(contentsOf: rules)).rules.isEmpty)
        let launcher = try #require(Bundle.main.url(forResource: "ExeHarborLauncher", withExtension: nil))
        #expect(FileManager.default.isExecutableFile(atPath: launcher.path))
    }

    @Test func newEnvironmentDefaults() {
        let options = AppSettings.newEnvironmentOptions()
        #expect(options.commandIsControl)
        #expect(!options.retina)
    }

    @Test func everyStringHasAVietnameseTranslation() throws {
        let catalog = try #require(Bundle.main.path(forResource: "vi", ofType: "lproj").flatMap(Bundle.init(path:)))
        for key in ["Programs", "Run", "Download the Engine", "Environments", "Open Windows Program…"] {
            #expect(catalog.localizedString(forKey: key, value: "MISSING", table: nil) != "MISSING", "\(key)")
        }
    }
}
