import AppKit
import ExeHarborCore
import SwiftUI

/// A corner of the game for the overlay.
enum OverlayPosition: String, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    var isTop: Bool { self == .topLeft || self == .topRight }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }

    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }
}

/// The Performance Overlay extension: one panel in a corner of the game in
/// front, with its frame rate and the Mac's processor, graphics, memory,
/// temperature and fans.
///
/// It shows when the app in front is a process of the engine whose program
/// file is in the folder of a program with the overlay on, as the processes
/// that program starts inherit it (a Steam game is in Steam's folder). Wine
/// writes the Windows path of the program over the process's arguments and
/// environment, so the path is what can be read. The engine's built-in rules
/// take the HUD off Steam's and Rockstar's web helpers; the panel leaves them
/// out the same way. The frame rate comes from the invisible Metal HUD's
/// lines in that program's log (`FrameLog`). The panel takes no clicks and
/// no focus, and hides as soon as another app is in front.
@MainActor
final class PerformanceOverlay {
    static let shared = PerformanceOverlay()

    private static let withoutHUD: Set<String> = ["steamwebhelper.exe", "socialclubhelper.exe"]
    private static let margin: CGFloat = 12
    private static let titleBar: CGFloat = 28
    /// A log is cut back to nothing past this: the frame times add about 1.5 KB a second.
    private static let logLimit: UInt64 = 16 << 20

    private let model = OverlayModel()
    private var sensors: SystemSensors?
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var gamePID: pid_t?
    private var log: URL?
    private var logOffset: UInt64 = 0
    private var lastFrameLine = Date.distantPast
    private lazy var panel = makePanel()

    func setRunning(_ on: Bool) {
        if on, observer == nil {
            sensors = SystemSensors()
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.frontmostChanged() }
            }
            frontmostChanged()
        } else if !on, let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
            sensors = nil
            stop()
        }
    }

    private func frontmostChanged() {
        guard let app = NSWorkspace.shared.frontmostApplication, isEngineProcess(app),
              let image = ProcessArguments.of(app.processIdentifier)?.first,
              let program = overlayProgram(for: image) else { return stop() }
        guard gamePID != app.processIdentifier else { return }
        gamePID = app.processIdentifier
        log = Library.shared.storage.logs.appendingPathComponent("\(program.id.uuidString).log")
        logOffset = log.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? UInt64 } ?? 0
        model.fps = nil
        _ = sensors?.sample()   // the processor's share is counted from here
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        gamePID = nil
        panel.orderOut(nil)
    }

    private func tick() {
        guard let gamePID, let sensors, let found = Self.largestWindow(of: gamePID) else { return panel.orderOut(nil) }
        let (window, layer) = found
        model.sample = sensors.sample()
        readFrameRate(of: gamePID)
        model.isRow = AppSettings.overlayIsRow
        model.opacity = AppSettings.overlayOpacity
        guard let content = panel.contentView else { return }
        let fillsScreen = NSScreen.screens.contains { $0.frame.size == window.size }
        // Above the game: a full-screen game that captures the display sits above the shield macOS
        // puts over it (2147483630 over 2147483628 for GTA V), one under the highest level there is.
        panel.level = NSWindow.Level(rawValue: min(max(layer, Int(CGShieldingWindowLevel())) + 1,
                                                   Int(CGWindowLevelForKey(.maximumWindow))))
        panel.setFrame(Self.frame(of: content.fittingSize, at: AppSettings.overlayPosition, in: window,
                                  titleBar: fillsScreen ? 0 : Self.titleBar, mainHeight: NSScreen.screens.first?.frame.height ?? 0),
                       display: true)
        panel.orderFrontRegardless()
    }

    /// The new whole lines of the log since the last second; none for three seconds is no frame rate.
    private func readFrameRate(of pid: pid_t) {
        guard let log, let handle = try? FileHandle(forUpdating: log) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        if end > Self.logLimit {
            // Safe while the program writes: its Mac app opened the log with O_APPEND.
            try? handle.truncate(atOffset: 0)
            logOffset = 0
            return
        }
        if end < logOffset { logOffset = 0 }   // removed or cut since
        try? handle.seek(toOffset: max(logOffset, end > 256 << 10 ? end - (256 << 10) : 0))
        let data = (try? handle.readToEnd()) ?? Data()
        guard let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else { return }
        logOffset = end - UInt64(data.endIndex - (lastNewline + 1))
        if let fps = FrameLog.frameRate(in: String(decoding: data[...lastNewline], as: UTF8.self), pid: pid) {
            model.fps = fps
            lastFrameLine = Date()
        } else if Date().timeIntervalSince(lastFrameLine) > 3 {
            model.fps = nil
        }
    }

    /// Where the panel goes in a window whose bounds are in the top-left based space of the main
    /// display, as AppKit's bottom-left based frame.
    static func frame(of size: CGSize, at position: OverlayPosition, in window: CGRect, titleBar: CGFloat, mainHeight: CGFloat) -> NSRect {
        let x = position.isLeft ? window.minX + margin : window.maxX - margin - size.width
        let top = position.isTop ? window.minY + titleBar + margin : window.maxY - margin - size.height
        return NSRect(x: x, y: mainHeight - top - size.height, width: size.width, height: size.height)
    }

    /// The engine's loader and wine, or a program's Mac shortcut.
    private func isEngineProcess(_ app: NSRunningApplication) -> Bool {
        let engines = Library.shared.storage.engines.path + "/"
        return app.executableURL?.path.hasPrefix(engines) == true
            || app.bundleIdentifier?.hasPrefix("com.dangkhoabach.exeharbor.program.") == true
    }

    /// The program with the overlay on whose folder holds `image`, a Windows path.
    private func overlayProgram(for image: String) -> ProgramRecord? {
        let library = Library.shared
        return library.programs.first { program in
            guard program.overrides.metalHUD == true else { return false }
            let folder = Mach9Adapter.windowsPath(program.executable.deletingLastPathComponent(), prefix: library.prefix(of: program.environmentID))
            return Self.isInFolder(image: image, folder: folder)
        }
    }

    /// Whether a process whose program is `image` gets the overlay of the program in `folder`.
    static func isInFolder(image: String, folder: String) -> Bool {
        let image = image.lowercased()
        let name = image.split(separator: "\\").last.map(String.init) ?? image
        return !withoutHUD.contains(name) && image.hasPrefix(folder.lowercased() + "\\")
    }

    /// The process's largest window on screen and its level, at any level: a full-screen game that
    /// captures the display is far above the normal one. Owner, level and bounds of other apps'
    /// windows need no Screen Recording permission.
    private static func largestWindow(of pid: pid_t) -> (CGRect, Int)? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window -> (CGRect, Int)? in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid, let layer = window[kCGWindowLayer as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width >= 200, rect.height >= 150 else { return nil }
            return (rect, layer)
        }
        .max { $0.0.width * $0.0.height < $1.0.width * $1.0.height }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: OverlayView(model: model)
            .environment(\.locale, AppLocale.selected.locale))
        return panel
    }
}

@MainActor @Observable
final class OverlayModel {
    var sample: SystemSample?
    var fps: Double?
    var isRow = true
    var opacity = 0.5
}

/// White and monospaced on a dark background as dim as the user chose.
struct OverlayView: View {
    let model: OverlayModel

    var body: some View {
        if let sample = model.sample {
            Group {
                if model.isRow {
                    HStack(spacing: 14) {
                        ForEach(items(sample), id: \.0) { item in
                            HStack(spacing: 5) { label(item.0); item.1 }
                        }
                    }
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                        ForEach(items(sample), id: \.0) { item in
                            GridRow { label(item.0); item.1.gridColumnAlignment(.trailing) }
                        }
                    }
                }
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(model.opacity), in: .rect(cornerRadius: 8))
            .fixedSize()
        }
    }

    private func label(_ key: String) -> some View {
        Text(LocalizedStringKey(key)).foregroundStyle(.white.opacity(0.7))
    }

    private func items(_ sample: SystemSample) -> [(String, Text)] {
        var items: [(String, Text)] = [("FPS", Text(verbatim: model.fps.map { "\(Int($0.rounded()))" } ?? "–"))]
        items.append(("CPU", Text(sample.cpu, format: .percent.precision(.fractionLength(0)))))
        if let gpu = sample.gpu { items.append(("GPU", Text(gpu, format: .percent.precision(.fractionLength(0))))) }
        items.append(("RAM", Text(verbatim: String(format: "%.1f / %.0f GB", Double(sample.memoryUsed) / 0x4000_0000, Double(sample.memoryTotal) / 0x4000_0000))))
        if let celsius = sample.chipTemperature { items.append(("Chip", Text(verbatim: "\(Int(celsius.rounded())) °C"))) }
        if sample.fans.contains(where: { $0 >= 1 }) {
            items.append(("Fans", Text(verbatim: sample.fans.map { "\(Int($0.rounded()))" }.joined(separator: " · ") + " rpm")))
        } else if !sample.fans.isEmpty {
            items.append(("Fans", Text("off")))   // a cool Mac stops them
        }
        return items
    }
}
