import Foundation

/// The Direct3D implementation a program gets. `automatic` leaves the
/// engine's own choice (mtld3d for D3D9, DXMT for D3D10/11, vkd3d-proton for D3D12),
/// steered by what was measured (LaunchPlanner). `direct3D11` and `direct3D12`
/// pick that path for a program that has both.
public enum GraphicsBackend: String, Sendable, Codable, CaseIterable {
    case automatic, wined3d, direct3D11, direct3D12
}

/// What draws Direct3D 12 in a 64-bit program: vkd3d-proton, the engine's default, through Vulkan,
/// or Mullion, straight on Metal and new in Mach9 0.9.0. Measured in GTA V Enhanced on an M3 Pro:
/// vkd3d-proton flickers and its memory grew to 19.5 GB in ten minutes, Mullion does not flicker,
/// stays at 7.3 GB and draws about a fifth more frames.
public enum Direct3D12Driver: String, Sendable, Codable, CaseIterable {
    case vkd3d, mullion

    public var displayName: String {
        switch self {
        case .vkd3d: "vkd3d-proton"
        case .mullion: "Mullion"
        }
    }

    /// Its setting in the engine's rules.
    var setting: String { "dxgi=dxmt-\(rawValue)" }
}

/// The only thing that goes from "understanding the file" to "running it".
/// Every value that is not the default says where it came from (`reasons`).
public struct LaunchPlan: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable {
        case user, rule, inspection, measured
    }

    public struct Reason: Sendable, Equatable {
        public var setting: String
        public var value: String
        public var source: Source
        public var note: String
    }

    /// Unix path of the .exe (or .msi, run through msiexec).
    public var executable: URL
    public var arguments: [String]
    /// The Windows working directory: the program's folder unless said otherwise.
    public var workingDirectory: URL
    public var graphics: GraphicsBackend
    public var msync: Bool
    /// nil reports every core. Measured on an M3 Pro: reporting only the 6 performance cores made
    /// 7-Zip 23% slower and single-threaded code no faster.
    public var cpuCount: Int?
    public var metalHUD: Bool
    /// Frames per second DXMT paces presentation to (D3D10/11); nil leaves the display's rate.
    public var maxFrameRate: Int?
    public var reasons: [Reason]
    /// It draws with Chromium (ProgramFacts.drawsWithChromium): it runs without
    /// Chromium's sandbox.
    public var drawsWithChromium = false
    /// Chromium's GPU work in the program's own process (`--in-process-gpu`),
    /// so what it draws shows in the window, on an engine that cannot draw
    /// into another process's window.
    public var chromiumGPUInProcess = false
    /// d3d12.dll fails to load, so a program that can draw another way does:
    /// D3D12 is the weakest part of the engine, D3D11 on DXMT its strongest.
    public var hidesD3D12 = false
    /// nil leaves the engine's default.
    public var direct3D12Driver: Direct3D12Driver?
    /// `-dx11` for an Unreal Engine game (ProgramFacts.isUnrealWithD3D11).
    public var unrealD3D11 = false
    /// No-execute in a 32-bit process, which the engine keeps on (UserOverrides.noExecute).
    public var noExecute = true
    /// Each module a process loads is a line in the log, which says whether a mod loader was
    /// (ModStore.wasLoaded).
    public var logsModules = false
    /// A file of compatdb rules the engine reads besides `WINE_COMPATDB`
    /// (`WINE_COMPATDB_FILE`), with rules for the processes the program starts (for Steam, its games).
    public var rulesFile: URL?

    public var isInstallerPackage: Bool { executable.pathExtension.lowercased() == "msi" }
}

/// Per-program choices a user made in the program's page; they win over
/// rules and inspection.
public struct UserOverrides: Sendable, Equatable, Codable {
    public var graphics: GraphicsBackend?
    public var direct3D12Driver: Direct3D12Driver?
    public var msync: Bool?
    public var cpuCount: Int?
    public var metalHUD: Bool?
    public var arguments: [String]?
    public var maxFrameRate: Int?
    /// No-execute in a 32-bit process. The engine keeps it on so that its translator (FEX) does
    /// not translate code again whenever writable memory changes; false gives Wine's behaviour,
    /// off for an executable without the NX_COMPAT flag, as Windows runs it. A program that runs
    /// code from memory it did not make executable (a launcher that patches code) needs that.
    public var noExecute: Bool?
    /// Executables of the program (itself, or one it starts) that draw Direct3D 9 with wined3d,
    /// by file name, each with the engine (EngineDescriptor.folderName) on which the engine's own
    /// Direct3D 9 failed to initialize in it. On another engine they get the engine's own again.
    public var wined3dExecutables: [String: String]?
    /// The user was told about the game's anti-cheat and runs it anyway: not asked again.
    public var antiCheatAccepted: Bool?
    /// Its saves are backed up each time it closes.
    public var backsUpSaves: Bool?

    public init(graphics: GraphicsBackend? = nil, msync: Bool? = nil, cpuCount: Int? = nil,
                metalHUD: Bool? = nil, arguments: [String]? = nil, maxFrameRate: Int? = nil, noExecute: Bool? = nil,
                wined3dExecutables: [String: String]? = nil) {
        self.graphics = graphics
        self.msync = msync
        self.cpuCount = cpuCount
        self.metalHUD = metalHUD
        self.arguments = arguments
        self.maxFrameRate = maxFrameRate
        self.noExecute = noExecute
        self.wined3dExecutables = wined3dExecutables
    }
}

public enum LaunchPlanner {
    /// User choice > the most specific compatibility rule > what the file says.
    public static func plan(for executable: URL, facts: ProgramFacts, rules: [CompatRule],
                            overrides: UserOverrides = UserOverrides(), engine: EngineDescriptor = .current) -> LaunchPlan {
        var reasons: [LaunchPlan.Reason] = []
        let rule = rules.first { $0.set != nil }
        let ruleNote = rule.map { "\($0.id): \($0.note)" } ?? ""

        var graphics = GraphicsBackend.automatic
        if let v = overrides.graphics {
            graphics = v
            reasons.append(.init(setting: "graphics", value: v.rawValue, source: .user, note: ""))
        } else if let v = rule?.set?.graphics {
            graphics = v
            reasons.append(.init(setting: "graphics", value: v.rawValue, source: .rule, note: ruleNote))
        }

        var msync = true
        if let v = overrides.msync {
            msync = v
            reasons.append(.init(setting: "msync", value: "\(v)", source: .user, note: ""))
        } else if let v = rule?.set?.msync {
            msync = v
            reasons.append(.init(setting: "msync", value: "\(v)", source: .rule, note: ruleNote))
        }

        var cpuCount: Int?
        if let v = overrides.cpuCount {
            cpuCount = v
            reasons.append(.init(setting: "cpuCount", value: "\(v)", source: .user, note: ""))
        } else if let v = rule?.set?.cpuCount {
            cpuCount = v
            reasons.append(.init(setting: "cpuCount", value: "\(v)", source: .rule, note: ruleNote))
        }

        if let v = overrides.maxFrameRate {
            reasons.append(.init(setting: "maxFrameRate", value: "\(v)", source: .user, note: ""))
        }
        if let v = overrides.noExecute {
            reasons.append(.init(setting: "noExecute", value: "\(v)", source: .user, note: ""))
        }

        var arguments = rule?.set?.arguments ?? []
        if let v = overrides.arguments { arguments = v }

        if !facts.graphics.isEmpty {
            let apis = facts.graphics.map(\.rawValue).sorted().joined(separator: ", ")
            reasons.append(.init(setting: "graphics.detected", value: apis, source: .inspection, note: ""))
        }

        // Only from a program that loads it by name and can do without it: one that imports it
        // (Qt 6) would not start at all.
        let hidesD3D12 = facts.graphics.contains(.direct3D12) && !facts.importsD3D12
            && (graphics == .automatic && !facts.graphics.isDisjoint(with: [.direct3D11, .direct3D10, .vulkan]) || graphics == .direct3D11)
        if hidesD3D12 {
            reasons.append(.init(setting: "graphics.d3d12", value: "hidden", source: graphics == .automatic ? .inspection : .user,
                                 note: "it can also draw with Direct3D 11 or Vulkan, which run better on this engine"))
        }
        var direct3D12Driver: Direct3D12Driver?
        if engine.hasMullion, !hidesD3D12, graphics != .wined3d {
            if let v = overrides.direct3D12Driver {
                direct3D12Driver = v
                reasons.append(.init(setting: "graphics.d3d12", value: v.rawValue, source: .user, note: ""))
            } else if let v = rule?.set?.direct3D12Driver {
                direct3D12Driver = v
                reasons.append(.init(setting: "graphics.d3d12", value: v.rawValue, source: .rule, note: ruleNote))
            }
        }
        // Lyra (Unreal Engine 5.2), measured: Direct3D 12 shows a black window, Direct3D 11 draws.
        let unrealD3D11 = facts.isUnrealWithD3D11 && (graphics == .automatic || graphics == .direct3D11)
        if unrealD3D11 {
            reasons.append(.init(setting: "arguments", value: "-dx11", source: graphics == .automatic ? .inspection : .user,
                                 note: "Unreal Engine: its Direct3D 12 renderer stays black on this engine, its Direct3D 11 one draws"))
        }
        let chromiumGPUInProcess = facts.drawsWithChromium && !engine.drawsIntoOtherProcessesWindows
        if chromiumGPUInProcess {
            reasons.append(.init(setting: "arguments", value: "--in-process-gpu --no-sandbox", source: .inspection,
                                 note: "Chromium: its GPU process draws into a window the Mac driver does not show"))
        } else if facts.drawsWithChromium {
            reasons.append(.init(setting: "arguments", value: "--no-sandbox", source: .inspection,
                                 note: "Chromium: its sandbox stops at the engine's checks"))
        }

        return LaunchPlan(
            executable: executable,
            arguments: arguments,
            workingDirectory: executable.deletingLastPathComponent(),
            graphics: graphics,
            msync: msync,
            cpuCount: cpuCount,
            metalHUD: overrides.metalHUD ?? false,
            maxFrameRate: overrides.maxFrameRate,
            reasons: reasons,
            drawsWithChromium: facts.drawsWithChromium,
            chromiumGPUInProcess: chromiumGPUInProcess,
            hidesD3D12: hidesD3D12,
            direct3D12Driver: direct3D12Driver,
            unrealD3D11: unrealD3D11,
            noExecute: overrides.noExecute ?? true)
    }

}
