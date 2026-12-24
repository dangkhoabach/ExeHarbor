import AppKit

/// AppKit glue SwiftUI scenes don't expose: files opened from Finder or
/// dropped on the Dock icon, the theme, the updater, the menu bar item, and
/// reopening the window from the Dock.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        ThemePreference.apply()
        StatusBarController.shared.start()
        FrameRecorder.shared.start()
        Library.shared.start()
        AppExtension.allCases.forEach { $0.apply() }
        _ = AppUpdater.shared   // starts Sparkle's scheduled check (the controller is lazy)
        DispatchQueue.main.async { WindowPresenter.showMainWindow() }
    }

    /// .exe, .msi, .lnk and .bat files from Finder's Open With, a double-click
    /// when ExeHarbor is their default app, or the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { Library.shared.open(url) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        FrameRecorder.shared.finish()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        WindowPresenter.showMainWindow()
        return false
    }
}

/// File › Open Windows Program…
@MainActor
enum OpenPanel {
    static func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = SupportedFiles.types
        panel.message = String(localized: "Choose a Windows program or installer", bundle: AppLocale.bundle)
        if panel.runModal() == .OK, let url = panel.url {
            Library.shared.open(url)
        }
    }
}
