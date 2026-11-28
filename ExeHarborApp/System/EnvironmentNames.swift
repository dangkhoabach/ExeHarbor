import ExeHarborCore
import Foundation

extension EnvironmentRecord {
    /// The Default environment is named in the app's language whatever the
    /// language was when it was made; the others keep the name they were given.
    var displayName: String {
        isDefault ? String(localized: "Default", bundle: AppLocale.bundle) : name
    }
}
