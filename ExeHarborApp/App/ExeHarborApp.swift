import SwiftUI

struct ExeHarborApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @AppStorage("languagePreference") private var languageRaw = AppLocale.systemDefault.rawValue
    private let windowDelegate = HideInsteadOfCloseDelegate()

    private var appLocale: AppLocale {
        AppLocale(rawValue: languageRaw) ?? .systemDefault
    }

    var body: some Scene {
        Window(Text(verbatim: "ExeHarbor"), id: WindowPresenter.mainWindowID) {
            ContentView()
                .background(WindowAccessor(delegate: windowDelegate))
                .environment(\.locale, appLocale.locale)
        }
        // The menu is outside the window's `\.locale`: its titles come from
        // the in-app language's table, read again when the language changes.
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(menuTitle("About ExeHarbor")) { AboutWindow.show() }
            }
            CommandGroup(after: .appInfo) {
                Button(menuTitle("Check for Updates…")) { AppUpdater.checkForUpdates() }
            }
            CommandGroup(replacing: .appSettings) {
                Button(menuTitle("Settings…")) {
                    DispatchQueue.main.async { WindowPresenter.showSettings() }
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                Button(menuTitle("Open Windows Program…")) { OpenPanel.choose() }
                    .keyboardShortcut("o", modifiers: .command)
                Button(menuTitle("Import from Whisky…")) {
                    WindowPresenter.showMainWindow()
                    WhiskyImport.shared.present()
                }
                .disabled(Library.shared.engineState != .ready)
            }
        }
    }

    private func menuTitle(_ key: String.LocalizationValue) -> String {
        _ = languageRaw
        return String(localized: key, bundle: AppLocale.bundle)
    }
}
