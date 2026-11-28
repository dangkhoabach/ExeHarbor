import AppKit
import SwiftUI

/// The status item: a left click opens the panel, a right click a short menu.
/// AppKit rather than `MenuBarExtra`, as in the sibling apps.
@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    /// A click on the icon while the panel is open first takes the focus,
    /// which closes the panel, and only then reaches `statusItemClicked`.
    private var lastClosedAt = Date.distantPast
    private var pendingHeight: CGFloat?

    var isPanelOpen: Bool { panel?.isVisible == true }

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "ExeHarbor")
        item.button?.setAccessibilityTitle("ExeHarbor")
        item.button?.addSubview(NSHostingView(rootView: OpenWindowKeeper()))
        statusItem = item
    }

    func togglePanel() { isPanelOpen ? closePanel() : openPanel() }

    func openPanel() {
        guard !isPanelOpen, Date().timeIntervalSince(lastClosedAt) > 0.3,
              let button = statusItem?.button, let buttonWindow = button.window else { return }
        let panel = self.panel ?? makePanel()
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        let size = panel.frame.size
        let x = min(max(anchor.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: anchor.minY - size.height - 6))
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
    }

    func closePanel() {
        guard isPanelOpen else { return }
        panel?.orderOut(nil)
        statusItem?.button?.highlight(false)
        lastClosedAt = Date()
    }

    /// The panel as tall as its content, growing and shrinking from its top edge.
    func fitPanel(height: CGFloat) {
        guard let panel else { return pendingHeight = height }
        guard height > 0, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    private func makePanel() -> MenuBarPanel {
        let panel = MenuBarPanel(size: CGSize(width: MenuBarPanelView.width, height: 200), rootView: MenuBarPanelView())
        panel.delegate = self
        panel.onClose = { [weak self] in self?.closePanel() }
        self.panel = panel
        if let pendingHeight {
            fitPanel(height: pendingHeight)
            self.pendingHeight = nil
        }
        return panel
    }

    func windowDidResignKey(_ notification: Notification) { closePanel() }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            closePanel()
            showQuickMenu()
        } else {
            togglePanel()
        }
    }

    private func showQuickMenu() {
        let menu = NSMenu()
        func add(_ key: String, _ action: Selector, _ keyEquivalent: String = "") {
            let item = NSMenuItem(title: String(localized: String.LocalizationValue(key), bundle: AppLocale.bundle),
                                  action: action, keyEquivalent: keyEquivalent)
            item.target = self
            menu.addItem(item)
        }
        add("Show ExeHarbor", #selector(showMainWindow))
        add("Open Windows Program…", #selector(openProgram))
        add("Settings…", #selector(showSettings), ",")
        add("Check for Updates…", #selector(checkForUpdates))
        add("About ExeHarbor", #selector(showAbout))
        menu.addItem(.separator())
        add("Quit ExeHarbor", #selector(quit), "q")
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func showMainWindow() { WindowPresenter.showMainWindow() }
    @objc private func openProgram() { WindowPresenter.showMainWindow(); OpenPanel.choose() }
    @objc private func showSettings() { WindowPresenter.showSettings() }
    @objc private func checkForUpdates() { AppUpdater.checkForUpdates() }
    @objc private func showAbout() { AboutWindow.show() }
    @objc private func quit() { NSApp.terminate(nil) }
}
