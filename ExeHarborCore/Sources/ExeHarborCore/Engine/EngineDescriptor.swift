import Foundation

/// One engine build ExeHarbor knows how to download, check and run. The
/// values are pinned here: a different file, signer or layout is refused.
public struct EngineDescriptor: Sendable, Equatable, Codable {
    public var id: String
    public var version: String
    /// The Wine release it is built from, as shown to the user.
    public var wineVersion: String
    public var url: URL
    public var sha256: String
    public var byteCount: Int64
    /// The Developer ID team that signed the loader app.
    public var teamID: String
    /// The folder the archive unpacks to.
    public var archiveRoot: String
    public var minimumMacOS: OperatingSystemVersion
    /// Where its licences and the source of its GNU-licensed parts are listed.
    public var sourcesURL: URL

    public var folderName: String { "\(id)-\(version)" }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.version == b.version && a.sha256 == b.sha256 }
}

extension OperatingSystemVersion: @retroactive Codable, @retroactive Equatable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        self.init(majorVersion: try c.decode(Int.self), minorVersion: try c.decode(Int.self), patchVersion: try c.decode(Int.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(majorVersion); try c.encode(minorVersion); try c.encode(patchVersion)
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.majorVersion == b.majorVersion && a.minorVersion == b.minorVersion && a.patchVersion == b.patchVersion
    }
}

extension EngineDescriptor {
    /// Mach9 (github.com/athei/mach9): Wine for arm64 with FEX, a pre-signed
    /// loader holding Apple's cross-architecture entitlement. 0.4.0 is the
    /// last build that runs on macOS 26.
    public static let mach9v040 = EngineDescriptor(
        id: "mach9",
        version: "0.4.0",
        wineVersion: "11.21",
        url: URL(string: "https://github.com/athei/mach9/releases/download/v0.4.0/wine-v0.4.0-macos-arm64.tar.xz")!,
        sha256: "3b81aac9b93d5652872673b400769ec525f3bc2f1f7e2ec82c9f851d0a0db05d",
        byteCount: 131_698_496,
        teamID: "WLKUUJD25W",
        archiveRoot: "wine",
        minimumMacOS: OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0),
        sourcesURL: URL(string: "https://github.com/athei/mach9/blob/v0.4.0/docs/internals.md#licences")!)

    /// Needs macOS 27. Its licences are also in the engine's own `share/licenses`.
    public static let mach9v090 = EngineDescriptor(
        id: "mach9",
        version: "0.9.0",
        wineVersion: "12.0-rc3",
        url: URL(string: "https://github.com/athei/mach9/releases/download/v0.9.0/wine-v0.9.0-macos-arm64.tar.xz")!,
        sha256: "043b890206cb43547be4cb31effba7e85bbf3e89f88212583fb3eb6e37724ae9",
        byteCount: 184_440_984,
        teamID: "WLKUUJD25W",
        archiveRoot: "wine",
        minimumMacOS: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0),
        sourcesURL: URL(string: "https://github.com/athei/mach9/blob/v0.9.0/docs/internals.md#licences")!)

    /// Newest first.
    static let known = [mach9v090, mach9v040]

    /// The newest engine that runs on this macOS; the oldest one where none
    /// does, so that the host check names the lowest macOS that works.
    public static func newest(for system: OperatingSystemVersion) -> EngineDescriptor {
        known.first { !system.isOlder(than: $0.minimumMacOS) } ?? mach9v040
    }

    public static let current = newest(for: ProcessInfo.processInfo.operatingSystemVersion)

    /// Whether this engine is version `other` (dotted numbers) or a later one.
    public func isAtLeast(_ other: String) -> Bool {
        version.compare(other, options: .numeric) != .orderedAscending
    }

    /// Before 0.6.0 the translator (FEX) lost track of code that writes into
    /// the pages it runs from, and such programs need rules of their own
    /// (`Mach9Adapter.writableCodeRules`, Mach9 issue 262).
    public var needsWritableCodeRules: Bool { !isAtLeast("0.6.0") }

    /// From 0.8.0 the engine draws into a window of another process (Mach9
    /// issues 247 and 255), so Chromium's GPU process can draw for the
    /// program's window and needs no `--in-process-gpu`.
    public var drawsIntoOtherProcessesWindows: Bool { isAtLeast("0.8.0") }

    /// From 0.9.0 the engine has a second Direct3D 12 driver (`Direct3D12Driver.mullion`). An
    /// earlier one does not know its name, and the game does not start.
    public var hasMullion: Bool { isAtLeast("0.9.0") }

    /// From 0.9.0 the engine turns off the output through DirectComposition that Wine lacks and
    /// WebView2 stops on (Mach9 issue 337). Before that, a WebView2 window stays empty.
    public var drawsWebView2: Bool { isAtLeast("0.9.0") }
}

extension OperatingSystemVersion {
    func isOlder(than other: OperatingSystemVersion) -> Bool {
        (majorVersion, minorVersion, patchVersion) < (other.majorVersion, other.minorVersion, other.patchVersion)
    }
}

/// Paths inside an unpacked engine.
public struct EngineLayout: Sendable, Equatable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public var wine: URL { root.appendingPathComponent("bin/wine") }
    public var wineserver: URL { root.appendingPathComponent("bin/wineserver") }
    /// From Mach9 0.8.0 the loader app holds the whole tree and sits at the
    /// root, where `bin`, `lib` and `share` link into it; before, it sat in
    /// `lib/wine/aarch64-unix`.
    public var loaderApp: URL {
        let atRoot = root.appendingPathComponent("wine.app")
        return FileManager.default.fileExists(atPath: atRoot.path) ? atRoot : root.appendingPathComponent("lib/wine/aarch64-unix/wine.app")
    }
    /// The loader's executable itself: a symlink to it named after a program
    /// makes macOS show that name in the Dock and ⌘Tab.
    public var loaderExecutable: URL { loaderApp.appendingPathComponent("Contents/MacOS/wine") }

    /// Every Windows module the engine ships, lowercased, for the missing-DLL check.
    public func moduleNames() -> Set<String> {
        let fm = FileManager.default
        var names = Set<String>()
        var folders = ["lib/wine/aarch64-windows", "lib/wine/i386-windows"].map { root.appendingPathComponent($0) }
        for tree in ["lib/wine/d3d8", "lib/wine/d3d9", "lib/wine/dxgi"] {
            let base = root.appendingPathComponent(tree)
            for impl in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
                folders.append(base.appendingPathComponent(impl))
                for arch in (try? fm.contentsOfDirectory(atPath: base.appendingPathComponent(impl).path)) ?? [] {
                    folders.append(base.appendingPathComponent(impl).appendingPathComponent(arch))
                }
            }
        }
        for folder in folders {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                names.insert(name.lowercased())
            }
        }
        return names
    }
}

/// Add-ons Wine downloads from WineHQ on demand; the engine does not ship
/// them. Pinned to the versions Wine 11.21 and 12.0-rc1 both ask for.
public struct AddOn: Sendable, Equatable {
    public var name: String
    public var url: URL
    public var sha256: String

    public static let wineMono = AddOn(
        name: "Wine Mono 11.3.0",
        url: URL(string: "https://dl.winehq.org/wine/wine-mono/11.3.0/wine-mono-11.3.0-x86.msi")!,
        sha256: "df2dfc1665c2511882e7cabd56eafd0c0a3d94e5a7e86f969277f6c189d418d3")
    public static let wineGecko64 = AddOn(
        name: "Wine Gecko 2.47.4 (64-bit)",
        url: URL(string: "https://dl.winehq.org/wine/wine-gecko/2.47.4/wine-gecko-2.47.4-x86_64.msi")!,
        sha256: "e590b7d988a32d6aa4cf1d8aa3aa3d33766fdd4cf4c89c2dcc2095ecb28d066f")
    public static let wineGecko32 = AddOn(
        name: "Wine Gecko 2.47.4 (32-bit)",
        url: URL(string: "https://dl.winehq.org/wine/wine-gecko/2.47.4/wine-gecko-2.47.4-x86.msi")!,
        sha256: "26cecc47706b091908f7f814bddb074c61beb8063318e9efc5a7f789857793d6")
}
