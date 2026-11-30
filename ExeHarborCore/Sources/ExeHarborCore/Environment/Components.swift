import Foundation

/// Extra pieces a program can need, installed into one environment from the
/// publisher's own servers.
public enum Component: String, Sendable, CaseIterable, Codable, Identifiable {
    /// .NET Framework programs (WinForms, WPF on Framework). The engine does not ship it.
    case wineMono
    /// Web pages inside programs (MSHTML). The engine does not ship it.
    case wineGecko
    case vcRedist
    case dotNetDesktop8, dotNetDesktop9, dotNetDesktop10
    /// For programs built for ARM64: their app host loads only an ARM64 runtime.
    case dotNetDesktop8ARM64, dotNetDesktop9ARM64, dotNetDesktop10ARM64

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .wineMono: "Wine Mono 11.3.0 (.NET Framework)"
        case .wineGecko: "Wine Gecko 2.47.4 (web views)"
        case .vcRedist: "Microsoft Visual C++ Redistributable"
        case .dotNetDesktop8: ".NET Desktop Runtime 8"
        case .dotNetDesktop9: ".NET Desktop Runtime 9"
        case .dotNetDesktop10: ".NET Desktop Runtime 10"
        case .dotNetDesktop8ARM64: ".NET Desktop Runtime 8 (ARM64)"
        case .dotNetDesktop9ARM64: ".NET Desktop Runtime 9 (ARM64)"
        case .dotNetDesktop10ARM64: ".NET Desktop Runtime 10 (ARM64)"
        }
    }

    struct Download {
        var url: URL
        /// Pinned when the publisher keeps the file fixed; Microsoft replaces
        /// the file behind its links with each update, so those are checked by
        /// the server they come from and the signer named in the file instead.
        var sha256: String?
        var arguments: [String]
        var runsThroughMsiexec: Bool
    }

    var downloads: [Download] {
        switch self {
        case .wineMono:
            [Download(url: AddOn.wineMono.url, sha256: AddOn.wineMono.sha256, arguments: ["/qn"], runsThroughMsiexec: true)]
        case .wineGecko:
            [AddOn.wineGecko64, AddOn.wineGecko32].map { Download(url: $0.url, sha256: $0.sha256, arguments: ["/qn"], runsThroughMsiexec: true) }
        case .vcRedist:
            // The latest supported release. Older ones (aka.ms/vs/17 is 14.44)
            // are older than the engine's own msvcp140 (14.51), so Windows
            // Installer keeps the engine's file and installs nothing over it.
            ["x64", "x86"].map {
                Download(url: URL(string: "https://aka.ms/vc14/vc_redist.\($0).exe")!, sha256: nil,
                         arguments: ["/install", "/quiet", "/norestart"], runsThroughMsiexec: false)
            }
        case .dotNetDesktop8, .dotNetDesktop9, .dotNetDesktop10,
             .dotNetDesktop8ARM64, .dotNetDesktop9ARM64, .dotNetDesktop10ARM64:
            // The x64 runtime goes into dotnet\x64, where Windows on ARM keeps it and where its
            // app hosts look first, so the ARM64 one in dotnet does not replace it.
            [Download(url: URL(string: "https://aka.ms/dotnet/\(dotNetChannel!)/windowsdesktop-runtime-win-\(dotNetMachine == .arm64 ? "arm64" : "x64").exe")!, sha256: nil,
                      arguments: ["/install", "/quiet", "/norestart"] + (dotNetMachine == .arm64 ? [] : [#"DOTNETHOME_X64=C:\Program Files\dotnet\x64"#]),
                      runsThroughMsiexec: false)]
        }
    }

    var dotNetChannel: String? {
        switch self {
        case .dotNetDesktop8, .dotNetDesktop8ARM64: "8.0"
        case .dotNetDesktop9, .dotNetDesktop9ARM64: "9.0"
        case .dotNetDesktop10, .dotNetDesktop10ARM64: "10.0"
        default: nil
        }
    }

    var dotNetMachine: PEFile.Machine? {
        switch self {
        case .dotNetDesktop8, .dotNetDesktop9, .dotNetDesktop10: .x64
        case .dotNetDesktop8ARM64, .dotNetDesktop9ARM64, .dotNetDesktop10ARM64: .arm64
        default: nil
        }
    }

    /// The .NET Desktop Runtime a framework-dependent program asks for in
    /// its `<name>.runtimeconfig.json`, for the architecture it is built for.
    public static func dotNetRuntime(for executable: URL) -> Component? {
        let arm64 = (try? PEFile(url: executable))?.machine == .arm64
        let config = executable.deletingPathExtension().appendingPathExtension("runtimeconfig.json")
        guard let data = try? Data(contentsOf: config),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let options = json["runtimeOptions"] as? [String: Any] else { return nil }
        let frameworks = (options["frameworks"] as? [[String: Any]]) ?? [options["framework"] as? [String: Any]].compactMap { $0 }
        for framework in frameworks {
            guard let version = framework["version"] as? String, let major = version.split(separator: ".").first else { continue }
            switch major {
            case "8": return arm64 ? .dotNetDesktop8ARM64 : .dotNetDesktop8
            case "9": return arm64 ? .dotNetDesktop9ARM64 : .dotNetDesktop9
            case "10": return arm64 ? .dotNetDesktop10ARM64 : .dotNetDesktop10
            default: continue
            }
        }
        return nil
    }

    /// Whether it is already in the environment.
    public func isInstalled(in prefix: URL) -> Bool {
        let fm = FileManager.default
        let driveC = prefix.appendingPathComponent("drive_c")
        switch self {
        case .wineMono: return fm.fileExists(atPath: driveC.appendingPathComponent("windows/mono").path)
        case .wineGecko: return fm.fileExists(atPath: driveC.appendingPathComponent("windows/system32/gecko").path)
        // Wine ships its own msvcp140 and vcruntime140 and writes the
        // VC\Runtimes registry keys itself, so neither says anything. MFC comes
        // only with the Redistributable, and both halves are needed: on ARM64
        // the x64 package installs the ARM64 one only (a program's own x64
        // installer often does that alone), and 32-bit programs use the x86 one.
        case .vcRedist:
            return ["system32", "syswow64"].allSatisfy {
                fm.fileExists(atPath: driveC.appendingPathComponent("windows/\($0)/mfc140u.dll").path)
            }
        // ARM64 in dotnet, x64 in dotnet\x64 (or in dotnet, as ExeHarbor put it
        // before). Both installers write dotnet.exe in dotnet, so the machine
        // is read from the runtime's own hostfxr.dll.
        case .dotNetDesktop8, .dotNetDesktop9, .dotNetDesktop10,
             .dotNetDesktop8ARM64, .dotNetDesktop9ARM64, .dotNetDesktop10ARM64:
            let dotnet = driveC.appendingPathComponent("Program Files/dotnet")
            let major = dotNetChannel!.split(separator: ".").first.map(String.init) ?? ""
            let folders = dotNetMachine == .arm64 ? [dotnet] : [dotnet.appendingPathComponent("x64"), dotnet]
            return folders.contains { folder in
                let fxr = folder.appendingPathComponent("host/fxr")
                let shared = folder.appendingPathComponent("shared/Microsoft.WindowsDesktop.App")
                return ((try? fm.contentsOfDirectory(atPath: fxr.path)) ?? []).contains {
                    (try? PEFile(url: fxr.appendingPathComponent("\($0)/hostfxr.dll")))?.machine == dotNetMachine
                } && ((try? fm.contentsOfDirectory(atPath: shared.path)) ?? []).contains { $0.hasPrefix(major + ".") }
            }
        }
    }

    /// DLLs the Visual C++ Redistributable puts in system32. The engine has
    /// its own msvcp140, vcruntime140 and concrt140, so in practice a program
    /// misses MFC (mfc140u) or C++ AMP, which only the redistributable brings.
    public static func isVCRedistDLL(_ name: String) -> Bool {
        let dll = name.lowercased()
        return ["mfc1", "mfcm1", "vcamp1", "msvcp14", "vcruntime14", "concrt14", "vccorlib14", "vcomp14"].contains { dll.hasPrefix($0) }
    }

    /// The Redistributable's DLLs that the engine also has a version of. They
    /// load as native, then built-in, once Microsoft's are installed (as
    /// winetricks does for vcrun2022): an installer that checks the runtime
    /// reads Microsoft's version then, not Wine's, which has none for
    /// vcruntime140. Wine gives a 32-bit process its own built-in when it
    /// reads an ARM64 DLL in Sysnative.
    public static let vcRuntimeOverrides = [
        "concrt140", "msvcp140", "msvcp140_1", "msvcp140_2", "msvcp140_atomic_wait", "msvcp140_codecvt_ids",
        "vcamp140", "vccorlib140", "vcomp140", "vcruntime140", "vcruntime140_1",
    ]

    /// What a program needs before it can start, from what its file says.
    public static func required(by facts: ProgramFacts, executable: URL) -> [Component] {
        var needed: [Component] = []
        if facts.risks.contains(.needsWineMono) { needed.append(.wineMono) }
        for case .missingDLLs(let dlls) in facts.risks where dlls.contains(where: isVCRedistDLL) {
            needed.append(.vcRedist)
        }
        if facts.risks.contains(.needsDotNetRuntime), let runtime = dotNetRuntime(for: executable) { needed.append(runtime) }
        return needed
    }

    static let microsoftHosts = ["download.visualstudio.microsoft.com", "builds.dotnet.microsoft.com", "download.microsoft.com"]
}

public enum ComponentInstaller {
    public enum Failure: Error, LocalizedError, Equatable {
        case untrustedSource(String)
        case installerFailed(String, Int32)

        public var errorDescription: String? {
            switch self {
            case .untrustedSource(let detail): "The download did not come from the expected publisher: \(detail)"
            case .installerFailed(let name, let status): "\(name) did not install (status \(status))."
            }
        }
    }

    public static func install(_ component: Component, into prefix: URL, engine: EngineLayout, log: URL,
                               progress: @escaping @Sendable (Double) -> Void) async throws {
        let downloads = component.downloads
        for (index, item) in downloads.enumerated() {
            let file = try await Downloader.fetch(item.url, sha256: item.sha256,
                                                  allowedHosts: item.sha256 == nil ? Component.microsoftHosts : nil) { fraction in
                progress((Double(index) + fraction * 0.7) / Double(downloads.count))
            }
            defer { try? FileManager.default.removeItem(at: file) }
            if item.sha256 == nil {
                try checkMicrosoftFile(file, requested: item.url)
            }
            let env = EnvironmentStore.baseEnvironment(prefix: prefix)
            let program = Mach9Adapter.windowsPath(file)
            let arguments = item.runsThroughMsiexec ? ["msiexec", "/i", program] + item.arguments : [program] + item.arguments
            let result = try await ProcessRunner.run(engine.wine, arguments, environment: env, log: log)
            _ = try await ProcessRunner.run(engine.wineserver, ["-w"], environment: env)
            // 3010: installed, a restart is wanted (there is none to do in Wine).
            guard result.status == 0 || result.status == 3010 else {
                throw Failure.installerFailed(component.displayName, result.status)
            }
            progress(Double(index + 1) / Double(downloads.count))
        }
        if component == .wineMono {
            try FrameworkDirectory.fill(prefix)
        }
        if component == .vcRedist {
            let overrides = Component.vcRuntimeOverrides.map { "\"\($0)\"=\"native,builtin\"" }.joined(separator: "\n")
            try await EnvironmentStore.importRegistry("""
            Windows Registry Editor Version 5.00

            [HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]
            \(overrides)

            """, into: prefix, engine: engine)
        }
    }

    /// A Microsoft installer must say it is Microsoft's in its version information.
    static func checkMicrosoftFile(_ file: URL, requested: URL) throws {
        guard let pe = try? PEFile(url: file) else { throw Failure.untrustedSource("not a Windows program") }
        let company = pe.versionStrings["CompanyName"] ?? ""
        guard company == "Microsoft Corporation" else {
            throw Failure.untrustedSource("signed as \"\(company)\" (from \(requested.absoluteString))")
        }
    }
}
