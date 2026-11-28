import Foundation

/// Everything ExeHarbor decides before a program first runs, read from the
/// file and the folder it sits in. Nothing here starts Wine.
public struct ProgramFacts: Sendable, Equatable {
    public enum InstallerKind: String, Sendable, Codable {
        case nsis, innoSetup, msi, installShield, other
    }

    /// Something known to stop the program, or to need an extra component.
    public enum Risk: Sendable, Equatable, Hashable {
        /// Kernel-level anti-cheat: it cannot run on macOS at all.
        case kernelAntiCheat(String)
        /// It installs or loads a Windows driver.
        case kernelDriver(String)
        /// It draws its window with Microsoft Edge WebView2.
        case webView2
        /// An Electron app; their windows can stay blank.
        case electron
        /// It needs .NET Framework, which Wine Mono provides.
        case needsWineMono
        /// It needs the .NET Desktop Runtime (it is framework-dependent).
        case needsDotNetRuntime
        /// DLLs it imports that neither the engine nor its own folder has.
        case missingDLLs([String])
    }

    public var name: String
    public var company: String?
    public var version: String?
    public var machine: PEFile.Machine?
    public var isGUI: Bool
    public var graphics: Set<GraphicsAPI>
    public var installer: InstallerKind?
    public var risks: [Risk]

    /// Whether anything known stops it outright.
    public var isBlocked: Bool {
        risks.contains { if case .kernelAntiCheat = $0 { true } else { false } }
    }
}

public enum ProgramInspector {
    /// - Parameter engineModules: every module name the engine provides,
    ///   lowercased (`EngineLayout.moduleNames`); empty skips the missing-DLL check.
    public static func inspect(_ url: URL, engineModules: Set<String> = []) -> ProgramFacts {
        let fileName = readableName(fromFileName: url.deletingPathExtension().lastPathComponent)
        if url.pathExtension.lowercased() == "msi" {
            return ProgramFacts(name: fileName, isGUI: true, graphics: [], installer: .msi, risks: [])
        }
        guard let pe = try? PEFile(url: url) else {
            return ProgramFacts(name: fileName, isGUI: true, graphics: [], installer: nil, risks: [])
        }
        let strings = pe.versionStrings
        let name = [strings["ProductName"], strings["FileDescription"]].compactMap { $0 }
            .first { !$0.isEmpty && !$0.lowercased().contains("setup") && !$0.lowercased().contains("installer") }
            ?? strings["ProductName"] ?? fileName
        let folder = url.deletingLastPathComponent()
        // A loose .exe in Downloads or on the Desktop: its neighbours are not its
        // files, and listing those folders needs the user's permission. Not read.
        let isOwnFolder = !isSharedUserFolder(folder)
        let siblings = isOwnFolder ? listing(of: folder, depth: 2) : []
        return ProgramFacts(
            name: name,
            company: strings["CompanyName"],
            version: strings["ProductVersion"] ?? strings["FileVersion"],
            machine: pe.machine,
            isGUI: pe.subsystem != .console,
            graphics: pe.graphicsAPIs,
            installer: installerKind(pe, strings: strings, fileName: fileName),
            risks: risks(pe, siblings: siblings, scanNeighbours: isOwnFolder, engineModules: engineModules))
    }

    /// A file name without versions, architectures and installer words:
    /// "vlc-3.0.24-win64" → "vlc", "Yaak_2026.9.1_x64-setup" → "Yaak".
    static func readableName(fromFileName name: String) -> String {
        let noise: Set<String> = ["win32", "win64", "x64", "x86", "amd64", "arm64", "setup", "installer", "install", "portable", "full"]
        let words = name.split(whereSeparator: { "-_ .".contains($0) }).map(String.init).filter { word in
            !noise.contains(word.lowercased()) && !word.allSatisfy({ $0.isNumber })
                && !(word.lowercased().hasPrefix("v") && word.dropFirst().allSatisfy({ $0.isNumber }) && word.count > 1)
        }
        return words.isEmpty ? name : words.joined(separator: " ")
    }

    // MARK: - Installers

    static func installerKind(_ pe: PEFile, strings: [String: String], fileName: String) -> ProgramFacts.InstallerKind? {
        let text = strings.values.joined(separator: " ").lowercased()
        if text.contains("inno setup") { return .innoSetup }
        if text.contains("installshield") { return .installShield }
        // NSIS keeps "NullsoftInst" in the header at the start of its payload.
        if pe.overlayOffset < pe.fileSize,
           let head = pe.source.read(pe.overlayOffset, min(1 << 20, pe.fileSize - pe.overlayOffset)),
           head.range(of: Data("NullsoftInst".utf8)) != nil {
            return .nsis
        }
        let words = (fileName + " " + (strings["FileDescription"] ?? "") + " " + (strings["OriginalFilename"] ?? "")).lowercased()
        if words.contains("setup") || words.contains("install") { return .other }
        return nil
    }

    // MARK: - Risks

    static func risks(_ pe: PEFile, siblings: [String], scanNeighbours: Bool, engineModules: Set<String>) -> [ProgramFacts.Risk] {
        var risks: [ProgramFacts.Risk] = []
        let lower = siblings.map { $0.lowercased() }
        let antiCheat: [(marker: String, name: String)] = [
            ("easyanticheat", "Easy Anti-Cheat"), ("battleye", "BattlEye"), ("vgk.sys", "Riot Vanguard"),
            ("vgc.exe", "Riot Vanguard"), ("faceit", "FACEIT"), ("xigncode", "XIGNCODE3"),
            ("nprotect", "nProtect GameGuard"), ("gameguard", "nProtect GameGuard"),
        ]
        if scanNeighbours, let hit = antiCheat.first(where: { item in lower.contains { $0.contains(item.marker) } }) {
            risks.append(.kernelAntiCheat(hit.name))
        }
        if scanNeighbours, let driver = lower.first(where: { $0.hasSuffix(".sys") }) {
            risks.append(.kernelDriver((driver as NSString).lastPathComponent))
        }
        if pe.imports.contains("webview2loader.dll") || lower.contains(where: { $0.hasSuffix("webview2loader.dll") }) {
            risks.append(.webView2)
        }
        if lower.contains("resources/app.asar") || lower.contains("resources/electron.asar") {
            risks.append(.electron)
        }
        if pe.isDotNet {
            risks.append(.needsWineMono)
        } else if lower.contains(where: { $0.hasSuffix(".runtimeconfig.json") }), !lower.contains("hostfxr.dll") {
            risks.append(.needsDotNetRuntime)
        }
        if !engineModules.isEmpty {
            let local = Set(lower.filter { !$0.contains("/") })
            let missing = pe.imports.filter { dll in
                !engineModules.contains(dll) && !local.contains(dll) && !dll.hasPrefix("api-ms-win-") && !dll.hasPrefix("ext-ms-")
            }
            if !missing.isEmpty { risks.append(.missingDLLs(missing)) }
        }
        return risks
    }

    /// The home folder itself, temporary folders, and anywhere inside Desktop,
    /// Documents or Downloads, which macOS asks the user about before an app reads them.
    static func isSharedUserFolder(_ folder: URL) -> Bool {
        let fm = FileManager.default
        let path = folder.standardizedFileURL.path
        let protected: [FileManager.SearchPathDirectory] = [.downloadsDirectory, .desktopDirectory, .documentDirectory]
        let roots = protected.compactMap { fm.urls(for: $0, in: .userDomainMask).first?.standardizedFileURL.path }
        let exact = [fm.homeDirectoryForCurrentUser.standardizedFileURL.path, "/tmp", "/private/tmp"]
        return exact.contains(path) || roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Paths under `folder`, relative, down to `depth` levels; a few hundred at most.
    static func listing(of folder: URL, depth: Int) -> [String] {
        var result: [String] = []
        func walk(_ url: URL, prefix: String, level: Int) {
            guard level < depth, result.count < 2000,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return }
            for name in names where !name.hasPrefix(".") {
                let relative = prefix.isEmpty ? name : prefix + "/" + name
                result.append(relative)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &isDir), isDir.boolValue {
                    walk(url.appendingPathComponent(name), prefix: relative, level: level + 1)
                }
            }
        }
        walk(folder, prefix: "", level: 0)
        return result
    }
}
