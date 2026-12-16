import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The small `.app` that makes a Windows program look like a Mac app in the
/// Dock, ⌘Tab, Spotlight and Launchpad:
///
///     Contents/Info.plist           the program's name, an id of its own, its icon
///     Contents/MacOS/launcher       reads launch.conf, sets the variables, execs `loader`
///     Contents/MacOS/loader         symlink to the engine's signed loader
///     Contents/Resources/launch.conf
///     Contents/Resources/AppIcon.icns
///
/// macOS counts the process as this bundle because the loader is exec'd by
/// a path inside it; the code that runs, and its entitlement, stay the engine's.
public enum ShortcutAppBuilder {
    public struct Spec: Sendable {
        public var programID: UUID
        public var name: String
        public var iconICO: Data?
        public var isGame: Bool
        public var launchConfig: String

        public init(programID: UUID, name: String, iconICO: Data?, isGame: Bool, launchConfig: String) {
            self.programID = programID
            self.name = name
            self.iconICO = iconICO
            self.isGame = isGame
            self.launchConfig = launchConfig
        }
    }

    public static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/ExeHarbor", isDirectory: true)
    }

    public static func bundleID(for programID: UUID) -> String {
        "com.dangkhoabach.exeharbor.program." + programID.uuidString.lowercased()
    }

    /// Writes (or rewrites) the shortcut app and returns where it is.
    @discardableResult
    public static func build(_ spec: Spec, launcher: URL, loader: URL, folder: URL = defaultFolder) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = folder.appendingPathComponent(fileName(for: spec.name, id: spec.programID, in: folder) + ".app", isDirectory: true)
        let staging = folder.appendingPathComponent(".\(spec.programID.uuidString).building")
        try? fm.removeItem(at: staging)
        let contents = staging.appendingPathComponent("Contents")
        let macOS = contents.appendingPathComponent("MacOS"), resources = contents.appendingPathComponent("Resources")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)

        try fm.copyItem(at: launcher, to: macOS.appendingPathComponent("launcher"))
        try fm.createSymbolicLink(at: macOS.appendingPathComponent("loader"), withDestinationURL: loader)
        try spec.launchConfig.write(to: resources.appendingPathComponent("launch.conf"), atomically: true, encoding: .utf8)
        var iconFile: String?
        if let ico = spec.iconICO, let icns = icns(fromICO: ico) {
            try icns.write(to: resources.appendingPathComponent("AppIcon.icns"))
            iconFile = "AppIcon"
        }
        var info: [String: Any] = [
            "CFBundleIdentifier": bundleID(for: spec.programID),
            "CFBundleName": spec.name,
            "CFBundleDisplayName": spec.name,
            "CFBundleExecutable": "launcher",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleInfoDictionaryVersion": "6.0",
            "LSMinimumSystemVersion": "26.4",
            "NSHighResolutionCapable": true,
            // The Windows program may record audio; macOS asks on behalf of this bundle.
            "NSMicrophoneUsageDescription": "A Windows program wants to record audio from the microphone.",
            "ExeHarborProgramID": spec.programID.uuidString,
            // Wine draws and times through its own threads, which App Nap slows
            // to a crawl while the window is hidden (a render, a download, music).
            "LSAppNapIsDisabled": true,
        ]
        if let iconFile { info["CFBundleIconFile"] = iconFile }
        if spec.isGame {
            info["LSApplicationCategoryType"] = "public.app-category.games"
            info["LSSupportsGameMode"] = true
            info["GCSupportsGameMode"] = true
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))

        if fm.fileExists(atPath: app.path) { try fm.removeItem(at: app) }
        try fm.moveItem(at: staging, to: app)
        return app
    }

    /// Rewrites only `launch.conf` of an existing shortcut (settings changed),
    /// its launcher when this version's is another one (the file may ask for
    /// what an earlier launcher does not do), and its link to the loader when
    /// the engine is another one than it was made with.
    public static func updateConfig(_ text: String, launcher: URL, loader: URL, in app: URL) throws {
        let fm = FileManager.default
        let current = app.appendingPathComponent("Contents/MacOS/launcher")
        if !fm.contentsEqual(atPath: current.path, andPath: launcher.path) {
            // Replaced in one step: Launch Services may start the shortcut at any moment.
            let staged = current.deletingLastPathComponent().appendingPathComponent(".launcher.new")
            try? fm.removeItem(at: staged)
            try fm.copyItem(at: launcher, to: staged)
            guard rename(staged.path, current.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        try text.write(to: app.appendingPathComponent("Contents/Resources/launch.conf"), atomically: true, encoding: .utf8)
        let link = app.appendingPathComponent("Contents/MacOS/loader")
        if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != loader.path {
            try? fm.removeItem(at: link)
            try fm.createSymbolicLink(at: link, withDestinationURL: loader)
        }
    }

    /// A file name for the shortcut: the program's name, unless another
    /// program's shortcut already has it.
    static func fileName(for name: String, id: UUID, in folder: URL) -> String {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty ? "Program" : clean
        let candidate = folder.appendingPathComponent(base + ".app")
        if !FileManager.default.fileExists(atPath: candidate.path) || ownerID(of: candidate) == id { return base }
        return base + " (" + id.uuidString.prefix(4) + ")"
    }

    public static func ownerID(of app: URL) -> UUID? {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let text = info["ExeHarborProgramID"] as? String else { return nil }
        return UUID(uuidString: text)
    }

    /// An `.icns` with the usual sizes, drawn from the largest image of an `.ico`.
    public static func icns(fromICO ico: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(ico as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        var best: CGImage?
        for i in 0..<CGImageSourceGetCount(source) {
            if let image = CGImageSourceCreateImageAtIndex(source, i, nil), image.width > best?.width ?? 0 { best = image }
        }
        guard let best else { return nil }
        let output = NSMutableData()
        let sizes = [16, 32, 64, 128, 256, 512]
        guard let destination = CGImageDestinationCreateWithData(output, UTType.icns.identifier as CFString, sizes.count, nil) else { return nil }
        for size in sizes {
            guard let scaled = scale(best, to: size) else { return nil }
            CGImageDestinationAddImage(destination, scaled, nil)
        }
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// PNG of the largest image in an `.ico`, for the library's own views.
    public static func png(fromICO ico: Data, size: Int = 256) -> Data? {
        guard let source = CGImageSourceCreateWithData(ico as CFData, nil), CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let scaled = scale(image, to: size) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, scaled, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    static func scale(_ image: CGImage, to size: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Small Windows icons are pixel art: keep their edges when enlarging them a lot.
        context.interpolationQuality = image.width * 4 <= size ? .none : .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return context.makeImage()
    }
}
