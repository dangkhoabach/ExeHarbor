import Foundation

/// Turns a Wine log into what went wrong, in plain words, with the
/// component that fixes it when there is one. Patterns come from the
/// failures seen with real programs on this engine.
public enum LogFinding: Sendable, Equatable, Hashable {
    case missingDLL(String)
    case needsWineMono
    case needsGecko
    case usesPowerShell
    case crashed(String)
    case blankChromium

    public var fix: Component? {
        switch self {
        case .needsWineMono: .wineMono
        case .needsGecko: .wineGecko
        case .missingDLL(let dll) where Component.isVCRedistDLL(dll): .vcRedist
        default: nil
        }
    }
}

public enum LogExplainer {
    /// What every line that `findings` tells apart has in it.
    private static let signs = try? NSRegularExpression(
        pattern: #"which is needed by|not installed|Could not find Wine Gecko|:powershell:wmain stub|Unhandled "#)

    /// The lines of `log` with one of the signs, found in one pass: a game's log can be tens of
    /// MB, and looking for each sign in each of its lines took 15 seconds for 50 MB.
    private static func signLines(of log: String) -> String {
        let text = log as NSString
        var lines = "", end = 0
        for match in signs?.matches(in: log, range: NSRange(location: 0, length: text.length)) ?? [] where match.range.location >= end {
            let line = text.lineRange(for: match.range)
            lines += text.substring(with: line)
            end = NSMaxRange(line)
        }
        return lines
    }

    public static func findings(in log: String) -> [LogFinding] {
        var found: [LogFinding] = []
        func add(_ finding: LogFinding) { if !found.contains(finding) { found.append(finding) } }
        for line in signLines(of: log).split(whereSeparator: \.isNewline) {
            let text = String(line)
            if let dll = capture(#"Library ([^ ]+) \(which is needed by"#, text) {
                add(.missingDLL(dll.lowercased()))
            } else if text.contains("Wine Mono is not installed") || text.contains("mscoree") && text.contains("not installed") {
                add(.needsWineMono)
            } else if text.contains("Wine Gecko") && text.contains("not installed") || text.contains("Could not find Wine Gecko") {
                add(.needsGecko)
            } else if text.contains(":powershell:wmain stub") {
                add(.usesPowerShell)
            } else if let what = capture(#"(Unhandled (?:page fault|exception)[^\n]{0,80})"#, text) {
                add(.crashed(what))
            }
        }
        return found
    }

    /// A 32-bit program that ran code from memory it had not made executable, with no-execute
    /// on (UserOverrides.noExecute): unhandled, Wine says it faulted on execute access; handled
    /// by its own code, the exceptions nest until the 64-bit stack, above 4 GB, overflows
    /// (AvatarStar's launcher, which patches kernel32 through a page it made read/write).
    public static func showsNoExecuteCrash(in log: String) -> Bool {
        log.split(whereSeparator: \.isNewline).contains { line in
            if line.contains("Unhandled page fault on execute access") { return true }
            guard line.contains("virtual_setup_exception stack overflow"),
                  let stack = capture(#" stack 0x([0-9a-f]+) "#, String(line)) else { return false }
            return (UInt64(stack, radix: 16) ?? 0) > 0xFFFF_FFFF
        }
    }

    /// The executables in which Direct3D 9 failed to initialize, so the process ended before its
    /// entry point, by file name. The engine's own (mtld3d) read a packed game's import table
    /// that the loader had already filled in (athei/mtld3d#1459). The loader names the
    /// executable on the line after its error.
    public static func executablesWhereD3D9FailedToStart(in log: String) -> [String] {
        var names: [String] = [], failed = false
        for line in log.split(whereSeparator: \.isNewline) {
            if line.contains(#"loader_init "d3d9.dll" failed to initialize"#) {
                failed = true
            } else if failed, let path = capture(#"Initializing dlls for L"(.+)" failed"#, String(line)) {
                failed = false
                let name = String(path.split(separator: "\\").last ?? Substring(path))
                if !names.contains(name) { names.append(name) }
            }
        }
        return names
    }

    static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// The compatdb block the engine writes for each process: which program
    /// it saw and the Direct3D trees it chose. The engine always writes it, whatever WINEDEBUG says.
    public static func appliedGraphics(in log: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in log.split(whereSeparator: \.isNewline) {
            for family in ["dxgi", "d3d9"] {
                if let value = capture(#"^compatdb:\s+"# + family + #" = ([a-z0-9]+)"#, String(line)), result[family] == nil {
                    result[family] = value
                }
            }
        }
        return result
    }
}

/// A report to attach to a bug report: versions, the launch settings and the
/// end of the log, with the home folder replaced by `~` and no user name.
public enum DiagnosticReport {
    public static func make(appVersion: String, engine: EngineDescriptor, plan: LaunchPlan?, log: String,
                            home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "ExeHarbor \(appVersion)",
            "Engine: \(engine.id) \(engine.version)",
            "macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "Mac: \(String(decoding: model.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self))",
        ]
        if let plan {
            lines.append("Program: \(plan.executable.lastPathComponent)")
            lines.append("Graphics: \(plan.graphics.rawValue), msync: \(plan.msync), CPUs: \(plan.cpuCount.map(String.init) ?? "all")")
        }
        let findings = LogExplainer.findings(in: log)
        if !findings.isEmpty { lines.append("Findings: \(findings)") }
        lines.append("--- last 200 lines of the log ---")
        lines += log.split(separator: "\n", omittingEmptySubsequences: false).suffix(200).map(String.init)
        let user = (home as NSString).lastPathComponent
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: home, with: "~")
            .replacingOccurrences(of: "\\Users\\\(user)", with: "\\Users\\<user>")
            .replacingOccurrences(of: "\\users\\\(user)", with: "\\users\\<user>")
    }
}
