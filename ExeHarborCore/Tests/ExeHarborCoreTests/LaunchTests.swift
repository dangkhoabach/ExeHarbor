import Foundation
import Testing
@testable import ExeHarborCore

@Suite("Compatibility rules")
struct CompatTests {
    let json = """
    {"version": 1, "rules": [
      {"id": "old", "match": {"fileName": "tool.exe", "versionBelow": "3.0"}, "verdict": "works",
       "set": {"graphics": "wined3d"}, "note": "Old releases draw wrong with Metal",
       "verified": {"engine": "mach9-0.4.0", "macOS": "27.3", "date": "2026-11-28"}},
      {"id": "any", "match": {"fileName": "tool.exe"}, "verdict": "issues", "set": {"msync": false}, "note": "General"},
      {"id": "hash", "match": {"sha256": "ABC"}, "verdict": "broken", "note": "This exact build crashes"},
      {"id": "folder-only", "match": {}, "verdict": "broken", "note": "matches nothing"}
    ]}
    """

    @Test func decodesAndOrdersBySpecificity() throws {
        let db = try CompatDatabase(json: Data(json.utf8))
        #expect(db.rules.count == 4)
        let old = db.rules(for: ProgramIdentity(fileName: "TOOL.EXE", version: "2.9.1"))
        #expect(old.map(\.id) == ["old", "any"])
        let new = db.rules(for: ProgramIdentity(fileName: "tool.exe", version: "3.0"))
        #expect(new.map(\.id) == ["any"])
        let hashed = db.rules(for: ProgramIdentity(fileName: "x.exe", sha256: "abc"))
        #expect(hashed.map(\.id) == ["hash"])
        #expect(db.rules(for: ProgramIdentity(fileName: "other.exe")).isEmpty)
    }

    @Test func comparesDottedVersions() {
        #expect(CompatDatabase.compare("1.10", "1.9") == .orderedDescending)
        #expect(CompatDatabase.compare("2.0", "2") == .orderedSame)
        #expect(CompatDatabase.compare("8.9.9.1", "8.10") == .orderedAscending)
    }

    @Test func theShippedRulesDecode() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ExeHarborApp/Resources/compat-rules.json")
        let db = try CompatDatabase(json: Data(contentsOf: url))
        #expect(!db.rules.isEmpty)
        #expect(db.rules.allSatisfy { $0.verified != nil || $0.verdict == .broken })
        // NeoG's installer (named by its version information) and the program it installs.
        let setup = ProgramIdentity(fileName: "NeoG_Setup_3.0.93.exe", productName: "NeoG", companyName: "NeoG Platform")
        #expect(db.rules(for: setup).map(\.verdict) == [.broken])
        #expect(db.rules(for: ProgramIdentity(fileName: "NeoG.exe")).map(\.verdict) == [.broken])
        #expect(db.rules(for: ProgramIdentity(fileName: "Setup.exe", productName: "NeoG")).isEmpty)
        // GTA V Legacy and Enhanced, by Steam app id: Story Mode without BattlEye, in Steam's rules file only, and
        // only for PlayGTAV.exe, the program Steam starts: the launcher's service holds the id too and stops at it.
        for id in [271590, 3240220] {
            #expect(db.steamRules.split(separator: "\n").contains("exe=steam:\(id);product=Rockstar Games Launcher Redirector;arguments=-nobattleye"))
        }
        let unnamed = CompatDatabase(rules: [CompatRule(id: "x", match: .init(steamAppID: 1), verdict: .issues,
                                                        set: .init(arguments: ["-x"]), note: "")])
        #expect(unnamed.steamRules.isEmpty)
        #expect(db.rules(for: ProgramIdentity(fileName: "GTA5.exe")).isEmpty)
        // GTA V Enhanced draws with Mullion, on an engine that has it: an earlier one does not start with its name.
        let mullion = "exe=steam:3240220;product=Grand Theft Auto V;dxgi=dxmt-mullion"
        let new = try CompatDatabase(json: Data(contentsOf: url), engine: .mach9v090)
        #expect(new.steamRules.split(separator: "\n").map(String.init).contains(mullion))
        #expect(new.direct3D12Driver(steamAppID: 3240220) == .mullion)
        #expect(new.direct3D12Driver(steamAppID: 271590) == nil)
        let old = try CompatDatabase(json: Data(contentsOf: url), engine: .mach9v040)
        #expect(!old.steamRules.contains("dxgi="))
        #expect(old.direct3D12Driver(steamAppID: 3240220) == nil)
    }
}

@Suite("Launch plans")
struct LaunchPlanTests {
    let exe = URL(fileURLWithPath: "/Apps/Game/game.exe")
    let facts = ProgramFacts(name: "Game", isGUI: true, graphics: [.direct3D11], installer: nil, risks: [])

    func rule(_ settings: CompatRule.Settings) -> CompatRule {
        CompatRule(id: "r", match: .init(fileName: "game.exe"), verdict: .issues, set: settings, note: "n", verified: nil)
    }

    @Test func theDriverForDirect3D12() {
        let game = ProgramFacts(name: "Game", isGUI: true, graphics: [.direct3D12], installer: nil, risks: [])
        func plan(_ facts: ProgramFacts, _ overrides: UserOverrides, rules: [CompatRule] = [],
                  engine: EngineDescriptor = .mach9v090) -> LaunchPlan {
            LaunchPlanner.plan(for: exe, facts: facts, rules: rules, overrides: overrides, engine: engine)
        }
        func compatdb(_ plan: LaunchPlan) -> String? {
            Mach9Adapter(layout: EngineLayout(root: URL(fileURLWithPath: "/engine")))
                .command(for: plan, prefix: URL(fileURLWithPath: "/prefix")).environment["WINE_COMPATDB"]
        }
        var mullion = UserOverrides()
        mullion.direct3D12Driver = .mullion
        var vkd3d = UserOverrides()
        vkd3d.direct3D12Driver = .vkd3d
        #expect(compatdb(plan(game, UserOverrides())) == nil)
        #expect(compatdb(plan(game, mullion)) == "exe=game.exe;dxgi=dxmt-mullion")
        // The user's choice wins over a rule's.
        #expect(plan(game, UserOverrides(), rules: [rule(.init(direct3D12Driver: .mullion))]).direct3D12Driver == .mullion)
        #expect(compatdb(plan(game, vkd3d, rules: [rule(.init(direct3D12Driver: .mullion))])) == "exe=game.exe;dxgi=dxmt-vkd3d")
        // An engine without Mullion does not start a program with its name.
        #expect(plan(game, mullion, engine: .mach9v040).direct3D12Driver == nil)
        // Not beside wined3d, which sets the same thing, nor where Direct3D 12 is hidden.
        mullion.graphics = .wined3d
        #expect(compatdb(plan(game, mullion)) == "exe=game.exe;d3d9=wined3d;dxgi=wined3d")
        let both = ProgramFacts(name: "Game", isGUI: true, graphics: [.direct3D11, .direct3D12], installer: nil, risks: [])
        mullion.graphics = nil
        #expect(plan(both, mullion).direct3D12Driver == nil)
        mullion.graphics = .direct3D12
        #expect(plan(both, mullion).direct3D12Driver == .mullion)
    }

    @Test func defaultsComeFromTheMeasurements() {
        let plan = LaunchPlanner.plan(for: exe, facts: facts, rules: [])
        #expect(plan.graphics == .automatic)
        #expect(plan.msync)
        #expect(plan.cpuCount == nil)
        #expect(plan.workingDirectory.path == "/Apps/Game")
        #expect(plan.reasons.contains { $0.setting == "graphics.detected" && $0.source == .inspection })
    }

    @Test func userBeatsRuleBeatsDefault() {
        let withRule = LaunchPlanner.plan(for: exe, facts: facts, rules: [rule(.init(graphics: .wined3d, cpuCount: 4))])
        #expect(withRule.graphics == .wined3d)
        #expect(withRule.cpuCount == 4)
        #expect(withRule.reasons.contains { $0.setting == "graphics" && $0.source == .rule })
        let user = LaunchPlanner.plan(for: exe, facts: facts, rules: [rule(.init(graphics: .wined3d))],
                                      overrides: UserOverrides(graphics: .automatic, msync: false))
        #expect(user.graphics == .automatic)
        #expect(!user.msync)
        #expect(user.reasons.contains { $0.setting == "graphics" && $0.source == .user })
    }

    @Test func noExecuteStaysOnUnlessTurnedOff() {
        #expect(LaunchPlanner.plan(for: exe, facts: facts, rules: []).noExecute)
        let off = LaunchPlanner.plan(for: exe, facts: facts, rules: [], overrides: UserOverrides(noExecute: false))
        #expect(!off.noExecute)
        #expect(off.reasons.contains { $0.setting == "noExecute" && $0.value == "false" && $0.source == .user })
    }

}

@Suite("Mach9 adapter")
struct AdapterTests {
    let adapter = Mach9Adapter(layout: EngineLayout(root: URL(fileURLWithPath: "/E")))
    let prefix = URL(fileURLWithPath: "/P")

    func plan(_ path: String, graphics: GraphicsBackend = .automatic, msync: Bool = true, cpu: Int? = nil, hud: Bool = false) -> LaunchPlan {
        let url = URL(fileURLWithPath: path)
        return LaunchPlan(executable: url, arguments: ["-x"], workingDirectory: url.deletingLastPathComponent(),
                          graphics: graphics, msync: msync, cpuCount: cpu, metalHUD: hud, reasons: [])
    }

    @Test func environmentOfAPlainLaunch() {
        let command = adapter.command(for: plan("/P/drive_c/App/app.exe"), prefix: prefix)
        #expect(command.environment["WINEPREFIX"] == "/P")
        // The errors of memory handling only, where a crash of no-execute shows (LogExplainer.showsNoExecuteCrash).
        #expect(command.environment["WINEDEBUG"] == "-all,err+virtual,err+module")
        #expect(command.environment["WINEMSYNC"] == "1")
        #expect(command.environment["WINENCPU"] == nil)
        #expect(command.environment["WINE_COMPATDB"] == nil)
        #expect(command.environment["WINEDLLOVERRIDES"]?.contains("winemenubuilder.exe=d") == true)
        // A crashed program ends at once instead of minutes later, after the debugger.
        #expect(command.environment["WINEDLLOVERRIDES"]?.contains(";winedbg.exe=d") == true)
        // The engine's PowerShell stub answers 0 to anything; installers decide better without it.
        #expect(command.environment["WINEDLLOVERRIDES"]?.contains("powershell.exe=d") == true)
        // .NET through NLS: the engine's ICU crashes next to Microsoft's Visual C++ runtime.
        #expect(command.environment["DOTNET_SYSTEM_GLOBALIZATION_USENLS"] == "1")
        // Through C:, as the program's registry entries and shortcuts name it: a program that compares
        // its own path with them (single instance, updater, its own libraries) finds the same one.
        #expect(command.arguments == ["C:\\App\\app.exe", "-x"])
    }

    @Test func settingsBecomeVariables() {
        let command = adapter.command(for: plan("/Games/g.exe", graphics: .wined3d, msync: false, cpu: 4, hud: true), prefix: prefix)
        #expect(command.environment["WINEMSYNC"] == "0")
        #expect(command.environment["WINENCPU"] == "4")
        #expect(command.environment["MTL_HUD_ENABLED"] == "1")
        #expect(command.environment["WINE_COMPATDB"] == "exe=g.exe;d3d9=wined3d;dxgi=wined3d")
    }

    @Test func noExecuteOffIsTheProgramsOwnRule() {
        var launcher = plan("/Games/AvatarStar.exe")
        launcher.noExecute = false
        #expect(adapter.command(for: launcher, prefix: prefix).environment["WINE_COMPATDB"] == "exe=AvatarStar.exe;force_nx=false")
        var installer = plan("/Downloads/tool.msi")
        installer.noExecute = false
        #expect(adapter.command(for: installer, prefix: prefix).environment["WINE_COMPATDB"] == nil)
    }

    @Test func wined3dRulesAreByName() {
        #expect(Mach9Adapter.wined3dRules(["client.exe", "client.exe", "a.exe"]) == ["exe=a.exe;d3d9=wined3d", "exe=client.exe;d3d9=wined3d"])
        // Saved before the setting existed: read as none.
        let saved = try? JSONDecoder().decode(UserOverrides.self, from: Data(#"{"noExecute":false}"#.utf8))
        #expect(saved?.noExecute == false && saved?.wined3dExecutables == nil)
    }

    @Test func theOverlayGetsFrameTimesOnlyWhereItIsOn() {
        var game = plan("/Games/g.exe", hud: true)
        let env = adapter.command(for: game, prefix: prefix).environment
        // The HUD invisible, its frame times on stderr, which the program's Mac app sends to its log.
        #expect(env["MTL_HUD_ENABLED"] == "1")
        #expect(env["MTL_HUD_OPACITY"] == "0")
        #expect(env["MTL_HUD_LOG_ENABLED"] == "1")
        #expect(env["MTL_LOG_TO_STDERR"] == "1")
        game.metalHUD = false
        #expect(adapter.command(for: game, prefix: prefix).environment.keys.contains { $0.hasPrefix("MTL_") } == false)
    }

    @Test func aFrameRateLimitReachesDXMTOnlyWhenChosen() {
        #expect(adapter.command(for: plan("/Games/g.exe"), prefix: prefix).environment["DXMT_CONFIG"] == nil)
        let exe = URL(fileURLWithPath: "/Games/g.exe")
        let facts = ProgramFacts(name: "Game", isGUI: true, graphics: [.direct3D11], installer: nil, risks: [])
        let limited = LaunchPlanner.plan(for: exe, facts: facts, rules: [], overrides: UserOverrides(maxFrameRate: 85))
        #expect(limited.reasons.contains { $0.setting == "maxFrameRate" && $0.value == "85" && $0.source == .user })
        #expect(adapter.command(for: limited, prefix: prefix).environment["DXMT_CONFIG"] == "d3d11.preferredMaxFrameRate=85;")
        // Settings saved before the limit existed still read.
        let old = try? JSONDecoder().decode(UserOverrides.self, from: Data(#"{"msync":false}"#.utf8))
        #expect(old == UserOverrides(msync: false))
    }

    @Test func chromiumGetsItsGPUInProcess() {
        var chromium = plan("/P/drive_c/App/Obsidian.exe")
        chromium.drawsWithChromium = true
        chromium.chromiumGPUInProcess = true
        #expect(adapter.command(for: chromium, prefix: prefix).environment["WINE_COMPATDB"] == "exe=Obsidian.exe;arguments=--in-process-gpu;arguments=--no-sandbox")
        var squirrel = plan("/P/drive_c/users/me/AppData/Local/Discord/Update.exe")
        squirrel.arguments = ["--processStart", "Discord.exe"]
        squirrel.drawsWithChromium = true
        squirrel.chromiumGPUInProcess = true
        #expect(adapter.command(for: squirrel, prefix: prefix).environment["WINE_COMPATDB"] == "exe=Discord.exe;arguments=--in-process-gpu;arguments=--no-sandbox")
        chromium.graphics = .wined3d
        #expect(adapter.command(for: chromium, prefix: prefix).environment["WINE_COMPATDB"]
            == "exe=Obsidian.exe;d3d9=wined3d;dxgi=wined3d;arguments=--in-process-gpu;arguments=--no-sandbox")
        chromium.graphics = .automatic
        chromium.chromiumGPUInProcess = false
        #expect(adapter.command(for: chromium, prefix: prefix).environment["WINE_COMPATDB"] == "exe=Obsidian.exe;arguments=--no-sandbox")
    }

    /// From Mach9 0.8.0 Chromium's GPU process draws into the program's window; 0.4.0 needs it in process.
    @Test func chromiumKeepsItsGPUProcessOnEnginesThatDrawForIt() {
        var chromium = ProgramFacts(name: "Obsidian", isGUI: true, graphics: [], installer: nil, risks: [])
        chromium.drawsWithChromium = true
        let obsidian = URL(fileURLWithPath: "/P/drive_c/App/Obsidian.exe")
        let old = LaunchPlanner.plan(for: obsidian, facts: chromium, rules: [], engine: .mach9v040)
        #expect(old.drawsWithChromium && old.chromiumGPUInProcess)
        #expect(old.reasons.contains { $0.value == "--in-process-gpu --no-sandbox" })
        let new = LaunchPlanner.plan(for: obsidian, facts: chromium, rules: [], engine: .mach9v090)
        #expect(new.drawsWithChromium && !new.chromiumGPUInProcess)
        #expect(new.reasons.contains { $0.value == "--no-sandbox" })
        chromium.drawsWithChromium = false
        #expect(!LaunchPlanner.plan(for: obsidian, facts: chromium, rules: [], engine: .mach9v040).drawsWithChromium)
        #expect(!EngineDescriptor.mach9v040.drawsIntoOtherProcessesWindows)
        #expect(EngineDescriptor.mach9v090.drawsIntoOtherProcessesWindows)
    }

    @Test func d3d12IsHiddenFromProgramsThatCanDrawAnotherWay() {
        var game = plan("/P/drive_c/Godot/godot.exe")
        game.hidesD3D12 = true
        #expect(adapter.command(for: game, prefix: prefix).environment["WINE_COMPATDB"] == "exe=godot.exe;dll_overrides=d3d12,d3d12core=")
        func facts(_ apis: Set<GraphicsAPI>) -> ProgramFacts {
            ProgramFacts(name: "Game", isGUI: true, graphics: apis, installer: nil, risks: [])
        }
        let exe = URL(fileURLWithPath: "/P/drive_c/g.exe")
        #expect(LaunchPlanner.plan(for: exe, facts: facts([.direct3D12, .vulkan]), rules: []).hidesD3D12)
        #expect(LaunchPlanner.plan(for: exe, facts: facts([.direct3D12, .direct3D11]), rules: []).hidesD3D12)
        // Qt 6 imports d3d12.dll: without it the program would not start at all.
        var qt = facts([.direct3D12, .direct3D11])
        qt.importsD3D12 = true
        #expect(!LaunchPlanner.plan(for: exe, facts: qt, rules: []).hidesD3D12)
        // Only D3D12: hiding it would leave nothing to draw with.
        #expect(!LaunchPlanner.plan(for: exe, facts: facts([.direct3D12]), rules: []).hidesD3D12)
        // The user chose Wine's own Direct3D: theirs to decide.
        #expect(!LaunchPlanner.plan(for: exe, facts: facts([.direct3D12, .direct3D11]), rules: [],
                                    overrides: UserOverrides(graphics: .wined3d)).hidesD3D12)
    }

    @Test func unrealGamesStartWithDirect3D11UnlessTheUserChoseOtherwise() {
        var facts = ProgramFacts(name: "Lyra", isGUI: true, graphics: [], installer: nil, risks: [])
        facts.isUnrealWithD3D11 = true
        let exe = URL(fileURLWithPath: "/P/drive_c/Lyra/LyraGame.exe")
        let automatic = LaunchPlanner.plan(for: exe, facts: facts, rules: [])
        #expect(automatic.unrealD3D11)
        #expect(automatic.reasons.contains { $0.value == "-dx11" && $0.source == .inspection })
        #expect(adapter.command(for: automatic, prefix: prefix).environment["WINE_COMPATDB"] == "exe=LyraGame.exe;arguments=-dx11")
        #expect(LaunchPlanner.plan(for: exe, facts: facts, rules: [], overrides: UserOverrides(graphics: .direct3D11)).unrealD3D11)
        #expect(!LaunchPlanner.plan(for: exe, facts: facts, rules: [], overrides: UserOverrides(graphics: .direct3D12)).unrealD3D11)
        #expect(!LaunchPlanner.plan(for: exe, facts: facts, rules: [], overrides: UserOverrides(graphics: .wined3d)).unrealD3D11)
        #expect(Mach9Adapter.unrealD3D11Rules([exe, URL(fileURLWithPath: "/S/A/Game-Win64-Shipping.exe"), exe])
            == ["exe=Game-Win64-Shipping.exe;arguments=-dx11", "exe=LyraGame.exe;arguments=-dx11"])
    }

    @Test func programsWithWritableCodeGetFullCodeChecksInSingleBlocks() {
        #expect(Mach9Adapter.writableCodeRules(["GameApp.exe", "App2S.exe", "GameApp.exe"]) == [
            "exe=App2S.exe;env=FEX_SMCCHECKS=full;env=FEX_MULTIBLOCK=0",
            "exe=GameApp.exe;env=FEX_SMCCHECKS=full;env=FEX_MULTIBLOCK=0",
        ])
        #expect(Mach9Adapter.writableCodeRules([]).isEmpty)
    }

    @Test func theUserPicksDirect3D11OrDirect3D12() {
        let exe = URL(fileURLWithPath: "/P/drive_c/g.exe")
        let godot = ProgramFacts(name: "Godot", isGUI: true, graphics: [.direct3D12, .vulkan], installer: nil, risks: [])
        #expect(!LaunchPlanner.plan(for: exe, facts: godot, rules: [], overrides: UserOverrides(graphics: .direct3D12)).hidesD3D12)
        let only12 = ProgramFacts(name: "Game", isGUI: true, graphics: [.direct3D12, .direct3D11], installer: nil, risks: [])
        let d3d11 = LaunchPlanner.plan(for: exe, facts: only12, rules: [], overrides: UserOverrides(graphics: .direct3D11))
        #expect(d3d11.hidesD3D12)
        #expect(d3d11.reasons.contains { $0.setting == "graphics.d3d12" && $0.source == .user })
        // Neither choice is wined3d's.
        #expect(adapter.command(for: d3d11, prefix: prefix).environment["WINE_COMPATDB"] == "exe=g.exe;dll_overrides=d3d12,d3d12core=")
        // Old databases hold "automatic" and "wined3d" and still read.
        #expect(GraphicsBackend(rawValue: "wined3d") == .wined3d)
    }

    @Test func steamGetsTheRulesFileForItsGames() {
        var steam = plan("/P/drive_c/Program Files (x86)/Steam/steam.exe")
        steam.rulesFile = URL(fileURLWithPath: "/S/steam-rules.conf")
        #expect(adapter.command(for: steam, prefix: prefix).environment["WINE_COMPATDB_FILE"] == "/S/steam-rules.conf")
        #expect(adapter.command(for: plan("/P/drive_c/App/app.exe"), prefix: prefix).environment["WINE_COMPATDB_FILE"] == nil)
    }

    @Test func packagesGoThroughMsiexec() {
        let command = adapter.command(for: plan("/Downloads/tool.msi"), prefix: prefix)
        #expect(command.arguments == ["msiexec", "/i", "Z:\\Downloads\\tool.msi", "-x"])
    }

    @Test func pathsBothWays() {
        #expect(Mach9Adapter.windowsPath(URL(fileURLWithPath: "/P/drive_c/A b/x.exe"), prefix: prefix) == "C:\\A b\\x.exe")
        #expect(Mach9Adapter.windowsPath(URL(fileURLWithPath: "/Users/me/x.exe")) == "Z:\\Users\\me\\x.exe")
        #expect(Mach9Adapter.macPath("C:\\Program Files\\X\\x.exe", prefix: prefix)?.path == "/P/drive_c/Program Files/X/x.exe")
        #expect(Mach9Adapter.macPath("Z:\\Users\\me\\x.exe", prefix: prefix)?.path == "/Users/me/x.exe")
        #expect(Mach9Adapter.macPath("relative.exe", prefix: prefix) == nil)
    }

    @Test func launchConfigIsOneSettingPerLine() {
        var command = adapter.command(for: plan("/A/app.exe"), prefix: prefix)
        command.arguments.append("two\nlines")
        let text = LaunchConfig.text(command, log: URL(fileURLWithPath: "/L/app.log"))
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.contains("env WINEPREFIX=/P"))
        #expect(lines.contains("cwd /A"))
        #expect(lines.contains("log /L/app.log"))
        #expect(lines.suffix(3) == ["arg Z:\\A\\app.exe", "arg -x", "arg two lines"])
        // Variables are sorted, so the file only changes when a setting does.
        let envLines = lines.filter { $0.hasPrefix("env ") }
        #expect(envLines == envLines.sorted())
    }
}

@Suite("Benchmark")
struct BenchTests {
    @Test func readsTheTotalRatingWhateverTheLineEndings() {
        let mac = "Avr:  642  100   7980  5126\nTot:  737  100   8245  6082\n"
        #expect(BenchRunner.rating(mac) == 6082)
        let windows = "Avr:  642  100   7980  5126\r\nTot:  737  100   8245  6082\r\n"
        #expect(BenchRunner.rating(windows) == 6082)
        #expect(BenchRunner.rating("no total here") == nil)
    }
}

@Suite("Logs")
struct LogTests {
    @Test func explainsKnownFailures() {
        let log = """
        0024:err:module:import_dll Library WinSCard.dll (which is needed by L"C:\\\\Program Files\\\\KeePassXC\\\\KeePassXC.exe") not found
        0024:err:module:import_dll Library MSVCP140.dll (which is needed by L"C:\\\\x.exe") not found
        0264:fixme:powershell:wmain stub.
        0100:err:mscoree:CLRRuntimeInfo_GetRuntimeHost Wine Mono is not installed
        wine: Unhandled page fault on read access to 0000000000000000 at address 0000000140001000
        """
        let findings = LogExplainer.findings(in: log)
        #expect(findings.contains(.missingDLL("winscard.dll")))
        #expect(findings.contains(.missingDLL("msvcp140.dll")))
        #expect(findings.contains(.usesPowerShell))
        #expect(findings.contains(.needsWineMono))
        #expect(findings.contains { if case .crashed = $0 { true } else { false } })
        #expect(LogFinding.missingDLL("msvcp140.dll").fix == .vcRedist)
        #expect(LogFinding.needsWineMono.fix == .wineMono)
        #expect(LogFinding.missingDLL("winscard.dll").fix == nil)
    }

    @Test func findsTheLinesThatMatterInALongLog() {
        let filler = String(repeating: "0024:fixme:d3d:made_up (0x7ff0, 4), stub\r\n", count: 20_000)
        // Two signs in one line, Windows line ends, and a last line without one.
        let log = filler + "0024:err:module:import_dll Library A.dll (which is needed by L\"C:\\\\Unhandled x.exe\") not found\r\n"
            + filler + "wine: Unhandled exception 0xc0000005 at address 1"
        #expect(LogExplainer.findings(in: log) == [.missingDLL("a.dll"), .crashed("Unhandled exception 0xc0000005 at address 1")])
        #expect(LogExplainer.findings(in: filler).isEmpty)
        #expect(LogExplainer.findings(in: "").isEmpty)
    }

    @Test func recognisesACrashOfNoExecute() {
        // Lines from AvatarStar's launcher (handled, nested until the 64-bit stack overflows) and a probe (unhandled).
        #expect(LogExplainer.showsNoExecuteCrash(in: """
        compatdb:   force_nx = true, built-in
        0024:err:virtual:virtual_setup_exception stack overflow 464 bytes addr 0x6fcc0e5cc254 stack 0x100000e30 (0x100000000-0x100001000-0x1000ffb80)
        """))
        #expect(LogExplainer.showsNoExecuteCrash(in: "wine: Unhandled page fault on execute access to 00D00000 at address 00D00000 (thread 0024), starting debugger..."))
        // A 32-bit program's own stack, below 4 GB, is a recursion of its own; a fault on reading is no sign either.
        #expect(!LogExplainer.showsNoExecuteCrash(in: "0024:err:virtual:virtual_setup_exception stack overflow 1024 bytes addr 0x401000 stack 0x30f00 (0x30000-0x31000-0x130000)"))
        #expect(!LogExplainer.showsNoExecuteCrash(in: "wine: Unhandled page fault on read access to 00000000 at address 00401000 (thread 0024), starting debugger..."))
    }

    @Test func findsWhereDirect3D9FailedToStart() {
        // A packed game that a launcher started (AvatarStar's client.exe), twice in one log.
        let log = #"""
        compatdb: client.exe [i386] company="WISE GAME" product="client" original_filename="client.exe"
        01a4:err:module:loader_init "d3d9.dll" failed to initialize, aborting
        01a4:err:module:loader_init Initializing dlls for L"Z:\\Users\\me\\Games\\AvatarStar\\client.exe" failed, status c0000005
        01b0:err:module:loader_init "d3d9.dll" failed to initialize, aborting
        01b0:err:module:loader_init Initializing dlls for L"Z:\\Users\\me\\Games\\AvatarStar\\client.exe" failed, status c0000005
        """#
        #expect(LogExplainer.executablesWhereD3D9FailedToStart(in: log) == ["client.exe"])
        // Another DLL that failed is not Direct3D 9's.
        #expect(LogExplainer.executablesWhereD3D9FailedToStart(in: """
        0024:err:module:loader_init "fmodex.dll" failed to initialize, aborting
        0024:err:module:loader_init Initializing dlls for L"C:\\game.exe" failed, status c0000005
        """).isEmpty)
    }

    @Test func readsTheGraphicsTheEngineChose() {
        let log = """
        compatdb: game.exe [x86_64 (arm64ec)]
        compatdb:   dxgi = dxmt (from /E/lib/wine/dxgi/dxmt), built-in
        compatdb:   d3d9 = mtld3d (from /E/lib/wine/d3d9/mtld3d), built-in
        """
        #expect(LogExplainer.appliedGraphics(in: log) == ["dxgi": "dxmt", "d3d9": "mtld3d"])
    }

    @Test func reportHidesTheUser() {
        let report = DiagnosticReport.make(appVersion: "1.0.0", engine: .mach9v040, plan: nil,
                                           log: "C:\\users\\alice\\AppData x /Users/alice/Library/y", home: "/Users/alice")
        #expect(!report.contains("alice"))
        #expect(report.contains("~/Library/y"))
        #expect(report.contains("Engine: mach9 0.4.0"))
    }
}

@Suite("Shader cache")
struct ShaderCacheTests {
    @Test func measuresAndClearsOnlyItsFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shaders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ShaderCache(root: root)
        let folders = cache.folders(executableName: "game.exe", bundleID: "com.example.game")
        #expect(folders.map(\.lastPathComponent) == ["game.exe", "com.example.game"])
        let other = root.appendingPathComponent("dxmt/other.exe")
        for folder in folders + [other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(count: 10_000).write(to: folder.appendingPathComponent("shaders.db"))
        }
        #expect(cache.size(of: folders) >= 20_000)
        cache.clear(folders)
        #expect(cache.size(of: folders) == 0)
        #expect(FileManager.default.fileExists(atPath: other.path))
        // A name that would leave the cache keeps only the bundle folder.
        #expect(cache.folders(executableName: "..", bundleID: "b").map(\.lastPathComponent) == ["b"])
    }
}
