import Foundation

/// Everything ExeHarbor decides before a program first runs, read from the
/// file and the folder it sits in. Nothing here starts Wine.
public struct ProgramFacts: Sendable, Equatable {
    public enum InstallerKind: String, Sendable, Codable {
        case nsis, innoSetup, msi, installShield, other
    }

    /// Something known to stop the program, or to need an extra component.
    public enum Risk: Sendable, Equatable, Hashable {
        /// Kernel-level anti-cheat: its driver cannot run on macOS, so the game does not start or loses its online play.
        case kernelAntiCheat(String)
        /// It installs or loads a Windows driver.
        case kernelDriver(String)
        /// It draws its window with Microsoft Edge WebView2.
        case webView2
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
    /// It draws with Chromium (Electron, CEF, Chrome). Chromium draws in a GPU
    /// process of its own into a child of the program's window, and the
    /// engine's Mac driver shows nothing a child from another process draws:
    /// the window stays empty unless the GPU work runs in the program's process.
    public var drawsWithChromium = false
    /// d3d12.dll is in the import table of the program or of a DLL next to
    /// it, so the program does not start at all without it (Qt 6 imports it).
    public var importsD3D12 = false
    /// An Unreal Engine game that has both a Direct3D 11 and a Direct3D 12
    /// renderer (ProgramInspector.unrealGame): its D3D12 one stays black on
    /// the engine, its D3D11 one draws. Not one that puts another renderer's
    /// flag on its own command line (ProgramInspector.takesDirect3D11).
    public var isUnrealWithD3D11 = false

    /// Whether anything known stops it outright.
    public var isBlocked: Bool {
        risks.contains { if case .kernelAntiCheat = $0 { true } else { false } }
    }

    /// The risks that `engine` has not solved.
    public func risks(on engine: EngineDescriptor) -> [Risk] {
        engine.drawsWebView2 ? risks.filter { $0 != .webView2 } : risks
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
        let graphics = pe.graphicsAPIs.union(namedGraphics(in: url)).union(isOwnFolder ? neighbourGraphics(in: folder, siblings: siblings) : [])
        let unreal = isOwnFolder ? unrealGame(for: url) : nil
        return ProgramFacts(
            name: name,
            company: strings["CompanyName"],
            version: strings["ProductVersion"] ?? strings["FileVersion"],
            machine: pe.machine,
            isGUI: pe.subsystem != .console,
            graphics: graphics,
            installer: installerKind(pe, strings: strings, fileName: url.lastPathComponent),
            risks: risks(pe, siblings: siblings, scanNeighbours: isOwnFolder, antiCheat: antiCheat(for: url), engineModules: engineModules),
            drawsWithChromium: isOwnFolder && isChromium(siblings: siblings),
            importsD3D12: pe.imports.contains("d3d12.dll") || isOwnFolder && neighbourImports(in: folder, siblings: siblings).contains("d3d12.dll"),
            isUnrealWithD3D11: unreal.map { takesDirect3D11($0, graphics: $0 == url ? graphics : namedGraphics(in: $0)) } ?? false)
    }

    /// Whether the Unreal game `game` (whose Direct3D and Vulkan DLLs are
    /// `graphics`) starts with `-dx11`: it has both renderers and does not put
    /// the flag of another one on its own command line. Hogwarts Legacy adds
    /// " -dx12 " itself, and Unreal stops at once when a second flag comes from outside.
    static func takesDirect3D11(_ game: URL, graphics: Set<GraphicsAPI>) -> Bool {
        graphics.isSuperset(of: [.direct3D11, .direct3D12]) && rendererFlagsOfItsOwn(in: game).isSubset(of: [.direct3D11])
    }

    /// The renderers whose command-line flag ("-dx12", "-d3d12", "-dx11", "-d3d11",
    /// "-vulkan", "-opengl") the program holds as a string of its own, spaces
    /// around it allowed, ASCII or UTF-16: text it adds to its command line.
    /// A flag inside a longer text, such as Unreal's message naming all four, does not count.
    static func rendererFlagsOfItsOwn(in url: URL) -> Set<GraphicsAPI> {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        return data.withUnsafeBytes { rendererFlags(in: $0) }
    }

    static func rendererFlags(in bytes: UnsafeRawBufferPointer) -> Set<GraphicsAPI> {
        let flags: [(name: StaticString, api: GraphicsAPI)] = [
            ("dx12", .direct3D12), ("d3d12", .direct3D12), ("dx11", .direct3D11), ("d3d11", .direct3D11),
            ("vulkan", .vulkan), ("opengl", .openGL),
        ]
        var found = Set<GraphicsAPI>()
        let count = bytes.count
        /// The character at `i` (one byte, or two for UTF-16 whose second is 0), or nil.
        func char(_ i: Int, _ stride: Int) -> UInt8? {
            guard i >= 0, i + stride <= count else { return nil }
            if stride == 2, bytes[i + 1] != 0 { return nil }
            return bytes[i]
        }
        func isEnd(_ i: Int, _ stride: Int) -> Bool {
            i < 0 || i + stride > count || (0..<stride).allSatisfy { bytes[i + $0] == 0 }
        }
        for i in 0..<count where bytes[i] == 0x2D {      // -
            for stride in [1, 2] {
                guard char(i, stride) == 0x2D else { continue }
                var start = i - stride
                while char(start, stride) == 0x20 { start -= stride }
                guard isEnd(start, stride) else { continue }
                for flag in flags {
                    let n = flag.name.utf8CodeUnitCount, p = flag.name.utf8Start
                    guard (0..<n).allSatisfy({ k in char(i + (k + 1) * stride, stride).map { $0 | 0x20 } == p[k] }) else { continue }
                    var end = i + (n + 1) * stride
                    while char(end, stride) == 0x20 { end += stride }
                    if isEnd(end, stride) { found.insert(flag.api) }
                }
            }
        }
        return found
    }

    /// The executable of the Unreal Engine game `url` belongs to: `url` itself
    /// when it is `<game>/<Project>/Binaries/Win64/<name>.exe`, or that file
    /// when `url` is the small program at the game's root that starts it under
    /// the same name. Either way the game's root holds Unreal's `Engine` folder.
    static func unrealGame(for url: URL) -> URL? {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        if folder.lastPathComponent == "Win64", folder.deletingLastPathComponent().lastPathComponent == "Binaries" {
            let root = folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return fm.fileExists(atPath: root.appendingPathComponent("Engine").path) ? url : nil
        }
        guard fm.fileExists(atPath: folder.appendingPathComponent("Engine").path) else { return nil }
        return ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).lazy
            .map { folder.appendingPathComponent("\($0)/Binaries/Win64/\(url.lastPathComponent)") }
            .first { fm.fileExists(atPath: $0.path) }
    }

    /// The Unreal games of a Steam library (`steamapps/common`) that start with
    /// `-dx11` (takesDirect3D11): Steam starts them, so ExeHarbor never inspects them on launch.
    public static func unrealGamesWithD3D11(in common: URL) -> [URL] {
        let fm = FileManager.default
        let games = (try? fm.contentsOfDirectory(at: common, includingPropertiesForKeys: nil)) ?? []
        return games.filter { fm.fileExists(atPath: $0.appendingPathComponent("Engine").path) }.flatMap { game in
            ((try? fm.contentsOfDirectory(atPath: game.path)) ?? []).filter { $0 != "Engine" }.flatMap { project in
                let win64 = game.appendingPathComponent("\(project)/Binaries/Win64")
                return ((try? fm.contentsOfDirectory(at: win64, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension.lowercased() == "exe" && takesDirect3D11($0, graphics: namedGraphics(in: $0)) }
            }
        }
    }

    /// The programs under `folder` (down to `depth` levels) whose code writes into the pages it
    /// runs from: each .exe with a section of writable code, and each .exe next to a DLL that has
    /// one, since it loads that DLL. By file name, sorted. Nothing for Downloads, Desktop or
    /// Documents: those folders are not read. At most 4000 .exe and .dll files are read.
    public static func programsWithWritableCode(in folder: URL, depth: Int = 3) -> [String] {
        guard !isSharedUserFolder(folder) else { return [] }
        let fm = FileManager.default
        var names = Set<String>(), budget = 4000
        func walk(_ url: URL, level: Int) {
            guard level < depth, let items = try? fm.contentsOfDirectory(atPath: url.path) else { return }
            var exes: [String] = [], loadsWritableDLL = false
            for name in items where !name.hasPrefix(".") {
                let item = url.appendingPathComponent(name)
                switch item.pathExtension.lowercased() {
                case "exe", "dll":
                    let isExe = item.pathExtension.lowercased() == "exe"
                    if isExe { exes.append(name) }
                    guard budget > 0 else { continue }
                    budget -= 1
                    guard (try? PEFile(url: item))?.hasWritableCode == true else { continue }
                    if isExe { names.insert(name) } else { loadsWritableDLL = true }
                default:
                    var isDirectory: ObjCBool = false
                    if fm.fileExists(atPath: item.path, isDirectory: &isDirectory), isDirectory.boolValue { walk(item, level: level + 1) }
                }
            }
            if loadsWritableDLL { names.formUnion(exes) }
        }
        walk(folder, level: 0)
        return names.sorted()
    }

    /// Game engines often keep the renderer in a DLL next to the program
    /// (Unigine_x86.dll, UnityPlayer.dll) and load Direct3D by name at run
    /// time, so the .exe imports nothing that says so. The DLLs in the
    /// program's own folder are read too: their imports, and the names of the
    /// Direct3D and Vulkan DLLs written in them (ASCII or UTF-16). OpenGL is
    /// left out here: toolkits such as Qt name it without drawing in 3D.
    static func neighbourGraphics(in folder: URL, siblings: [String]) -> Set<GraphicsAPI> {
        var apis = Set<GraphicsAPI>()
        let dlls = siblings.filter { !$0.contains("/") && $0.lowercased().hasSuffix(".dll") }.prefix(64)
        for name in dlls {
            let url = folder.appendingPathComponent(name)
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 32 << 20 else { continue }
            if let pe = try? PEFile(url: url) {
                apis.formUnion(pe.graphicsAPIs.subtracting([.openGL, .directDraw, .direct3D8]))
            }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            data.withUnsafeBytes { apis.formUnion(graphicsDLLNames(in: $0)) }
        }
        return apis
    }

    /// The DLLs that the DLLs next to the program import, delay-loaded ones too.
    static func neighbourImports(in folder: URL, siblings: [String]) -> Set<String> {
        let dlls = siblings.filter { !$0.contains("/") && $0.lowercased().hasSuffix(".dll") }.prefix(64)
        return Set(dlls.flatMap { (try? PEFile(url: folder.appendingPathComponent($0)))?.imports ?? [] })
    }

    /// The Direct3D and Vulkan DLLs the program names in itself, as engines
    /// that load them at run time do (Godot imports none of the three it uses).
    static func namedGraphics(in url: URL) -> Set<GraphicsAPI> {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        return data.withUnsafeBytes { graphicsDLLNames(in: $0) }
    }

    /// One pass over the bytes for "d3d9.dll", "d3d10.dll", "d3d10_1.dll",
    /// "d3d11.dll", "d3d12.dll" and "vulkan-1.dll", any case, ASCII or UTF-16.
    static func graphicsDLLNames(in bytes: UnsafeRawBufferPointer) -> Set<GraphicsAPI> {
        var found = Set<GraphicsAPI>()
        let count = bytes.count
        @inline(__always) func lower(_ i: Int) -> UInt8 { let b = bytes[i]; return b >= 65 && b <= 90 ? b + 32 : b }
        /// Whether `text` (lowercase ASCII) is at `i`, one byte per character or two (UTF-16).
        func matches(_ text: StaticString, at i: Int, stride: Int) -> Bool {
            let n = text.utf8CodeUnitCount
            guard i + n * stride <= count else { return false }
            let p = text.utf8Start
            for k in 0..<n {
                if lower(i + k * stride) != p[k] { return false }
                if stride == 2, bytes[i + k * 2 + 1] != 0 { return false }
            }
            return true
        }
        var i = 0
        while i < count - 8 {
            let b = bytes[i]
            if b == 0x64 || b == 0x44 {             // d or D
                for stride in [1, 2] {
                    guard matches("d3d", at: i, stride: stride) else { continue }
                    let rest = i + 3 * stride
                    if matches("9.dll", at: rest, stride: stride) { found.insert(.direct3D9) }
                    else if matches("10.dll", at: rest, stride: stride) || matches("10_1.dll", at: rest, stride: stride) { found.insert(.direct3D10) }
                    else if matches("11.dll", at: rest, stride: stride) { found.insert(.direct3D11) }
                    else if matches("12.dll", at: rest, stride: stride) { found.insert(.direct3D12) }
                }
            } else if b == 0x76 || b == 0x56 {      // v or V
                if matches("vulkan-1.dll", at: i, stride: 1) || matches("vulkan-1.dll", at: i, stride: 2) { found.insert(.vulkan) }
            }
            i += 1
        }
        return found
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

    /// Files every Chromium build has next to its program or one folder down.
    static func isChromium(siblings: [String]) -> Bool {
        let markers = ["v8_context_snapshot.bin", "chrome_elf.dll", "libcef.dll", "resources/app.asar", "resources/electron.asar"]
        return siblings.contains { file in markers.contains { file.lowercased() == $0 || file.lowercased().hasSuffix("/" + $0) } }
    }

    /// The kernel-level anti-cheat a game comes with, by the folder or file it always has next to
    /// the program, or at the top of a Steam game's folder. Only asks whether each exists, which
    /// macOS allows without a question in Desktop, Documents and Downloads too, where the folder
    /// is not listed (`isSharedUserFolder`).
    public static func antiCheat(for executable: URL) -> String? {
        let places: [(path: String, name: String)] = [
            ("EasyAntiCheat", "Easy Anti-Cheat"), ("BattlEye", "BattlEye"), ("XIGNCODE", "XIGNCODE3"),
            ("GameGuard", "nProtect GameGuard"), ("avital/ApexProgress.xoe", "ApexProtect"),
        ]
        let folders = [executable.deletingLastPathComponent(), SteamLibrary.gameFolder(of: executable)].compactMap { $0 }
        return places.first { place in
            folders.contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent(place.path).path) }
        }?.name
    }

    static func risks(_ pe: PEFile, siblings: [String], scanNeighbours: Bool, antiCheat known: String? = nil,
                      engineModules: Set<String>) -> [ProgramFacts.Risk] {
        var risks: [ProgramFacts.Risk] = []
        let lower = siblings.map { $0.lowercased() }
        let antiCheat: [(marker: String, name: String)] = [
            ("easyanticheat", "Easy Anti-Cheat"), ("battleye", "BattlEye"), ("vgk.sys", "Riot Vanguard"),
            ("vgc.exe", "Riot Vanguard"), ("faceit", "FACEIT"), ("xigncode", "XIGNCODE3"),
            ("nprotect", "nProtect GameGuard"), ("gameguard", "nProtect GameGuard"),
        ]
        let hit = scanNeighbours ? antiCheat.first { item in lower.contains { $0.contains(item.marker) } } : nil
        if let name = known ?? hit?.name { risks.append(.kernelAntiCheat(name)) }
        if scanNeighbours, let driver = lower.first(where: { $0.hasSuffix(".sys") }) {
            risks.append(.kernelDriver((driver as NSString).lastPathComponent))
        }
        if pe.imports.contains("webview2loader.dll") || lower.contains(where: { $0.hasSuffix("webview2loader.dll") }) {
            risks.append(.webView2)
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
    public static func isSharedUserFolder(_ folder: URL) -> Bool {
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
