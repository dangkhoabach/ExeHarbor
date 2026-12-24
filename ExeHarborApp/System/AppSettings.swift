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

    static let saveBackupFolderKey = "saves.backupFolder"

    /// In plain sight in the home folder by default: it needs no permission and stays when the app goes.
    static var saveBackupFolder: URL {
        UserDefaults.standard.string(forKey: saveBackupFolderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ExeHarbor Backups", isDirectory: true)
    }

    // The Performance Overlay.
    static let overlayPositionKey = "overlay.position"
    static let overlayIsRowKey = "overlay.isRow"
    static let overlayOpacityKey = "overlay.opacity"

    static var overlayPosition: OverlayPosition {
        UserDefaults.standard.string(forKey: overlayPositionKey).flatMap(OverlayPosition.init) ?? .topLeft
    }

    /// One row across by default: it covers less of the game than a column.
    static var overlayIsRow: Bool { UserDefaults.standard.object(forKey: overlayIsRowKey) as? Bool ?? true }

    /// Of the background; the numbers stay white.
    static var overlayOpacity: Double { UserDefaults.standard.object(forKey: overlayOpacityKey) as? Double ?? 0.5 }

    /// Steam games removed from the library, as `<environment id>:<app id>`, which the
    /// next look at Steam's library leaves out until Steam uninstalls them.
    static let hiddenSteamGamesKey = "steam.hiddenGames"

    static var hiddenSteamGames: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: hiddenSteamGamesKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: hiddenSteamGamesKey) }
    }

    static func steamGameKey(_ appID: Int, in environmentID: UUID) -> String { "\(environmentID.uuidString):\(appID)" }

    /// Retina stays off: on, windows of programs that ignore DPI come out at half size.
    static func newEnvironmentOptions() -> EnvironmentOptions {
        let defaults = UserDefaults.standard
        return EnvironmentOptions(
            commandIsControl: defaults.object(forKey: commandIsControlKey) as? Bool ?? true,
            retina: false,
            sharesUserFolders: defaults.object(forKey: sharesUserFoldersKey) as? Bool ?? true)
    }
}
