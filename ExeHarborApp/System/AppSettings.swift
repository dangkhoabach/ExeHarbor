import ExeHarborCore
import Foundation

/// Settings kept in UserDefaults, read where they are used; the Settings
/// page writes them through `@AppStorage` with the same keys.
enum AppSettings {
    static let keepServerKey = "keepServerSeconds"
    static let commandIsControlKey = "newEnvironmentCommandIsControl"
    static let sharesUserFoldersKey = "newEnvironmentSharesUserFolders"

    /// How long an environment's wineserver stays after its last program
    /// exits. 60 s by default: the next start is about twice as fast.
    static var keepServerSeconds: Int {
        UserDefaults.standard.object(forKey: keepServerKey) as? Int ?? 60
    }

    /// Retina stays off: on, windows of programs that ignore DPI come out at half size.
    static func newEnvironmentOptions() -> EnvironmentOptions {
        let defaults = UserDefaults.standard
        return EnvironmentOptions(
            commandIsControl: defaults.object(forKey: commandIsControlKey) as? Bool ?? true,
            retina: false,
            sharesUserFolders: defaults.object(forKey: sharesUserFoldersKey) as? Bool ?? true)
    }
}
