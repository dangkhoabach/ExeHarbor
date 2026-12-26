import Foundation

/// Known programs and what they need, shipped as JSON with the app and
/// reviewed in public; no server, nothing collected.
public struct CompatRule: Sendable, Codable, Equatable {
    public struct Match: Sendable, Codable, Equatable {
        public var fileName: String?
        public var productName: String?
        public var companyName: String?
        /// Applies to versions below this one (dotted numbers).
        public var versionBelow: String?
        public var versionFrom: String?
        public var sha256: String?
        /// A file or folder next to the program, relative, e.g. `EasyAntiCheat/EasyAntiCheat_EOS.sys`.
        public var siblingFile: String?
        /// A game Steam starts, by its app id: the rule reaches the game's
        /// processes through Steam's rules file (`steamRules`), never a
        /// program the user opens. Its `productName` names the one program
        /// it is for: every process the game starts holds the id, its
        /// launcher's service too.
        public var steamAppID: Int?
        /// Applies only with an engine older than this version: what a later engine fixed.
        public var engineBelow: String?
        /// Applies only with an engine of this version or later: what that engine brought.
        public var engineFrom: String?
    }

    public enum Verdict: String, Sendable, Codable {
        case works, issues, broken
    }

    public struct Settings: Sendable, Codable, Equatable {
        public var graphics: GraphicsBackend?
        public var direct3D12Driver: Direct3D12Driver?
        public var retina: Bool?
        public var cpuCount: Int?
        public var msync: Bool?
        public var arguments: [String]?
    }

    public struct Verified: Sendable, Codable, Equatable {
        public var engine: String
        public var macOS: String
        public var date: String
    }

    public var id: String
    public var match: Match
    public var verdict: Verdict
    public var set: Settings?
    public var note: String
    public var verified: Verified?
}

/// What a rule is matched against.
public struct ProgramIdentity: Sendable, Equatable {
    public var fileName: String
    public var productName: String?
    public var companyName: String?
    public var version: String?
    public var sha256: String?
    public var folder: URL?

    public init(fileName: String, productName: String? = nil, companyName: String? = nil,
                version: String? = nil, sha256: String? = nil, folder: URL? = nil) {
        self.fileName = fileName
        self.productName = productName
        self.companyName = companyName
        self.version = version
        self.sha256 = sha256
        self.folder = folder
    }
}

public struct CompatDatabase: Sendable {
    public let rules: [CompatRule]

    public init(rules: [CompatRule]) { self.rules = rules }

    /// The rules of the file that hold for `engine`.
    public init(json: Data, engine: EngineDescriptor = .current) throws {
        struct File: Decodable { var version: Int; var rules: [CompatRule] }
        rules = try JSONDecoder().decode(File.self, from: json).rules.filter { rule in
            (rule.match.engineBelow.map { !engine.isAtLeast($0) } ?? true)
                && (rule.match.engineFrom.map { engine.isAtLeast($0) } ?? true)
        }
    }

    /// Matching rules, most specific first: by SHA-256, then by name and
    /// version, then by name alone. Every condition of a rule must hold.
    public func rules(for program: ProgramIdentity) -> [CompatRule] {
        rules.filter { matches($0.match, program) }.sorted { specificity($0.match) > specificity($1.match) }
    }

    func specificity(_ m: CompatRule.Match) -> Int {
        if m.sha256 != nil { return 3 }
        if m.versionBelow != nil || m.versionFrom != nil { return 2 }
        return 1
    }

    func matches(_ m: CompatRule.Match, _ p: ProgramIdentity) -> Bool {
        if m.steamAppID != nil { return false }
        if let v = m.fileName, v.caseInsensitiveCompare(p.fileName) != .orderedSame { return false }
        if let v = m.productName, v.caseInsensitiveCompare(p.productName ?? "") != .orderedSame { return false }
        if let v = m.companyName, v.caseInsensitiveCompare(p.companyName ?? "") != .orderedSame { return false }
        if let v = m.sha256, v.lowercased() != p.sha256?.lowercased() { return false }
        if let v = m.versionBelow {
            guard let version = p.version, Self.compare(version, v) == .orderedAscending else { return false }
        }
        if let v = m.versionFrom {
            guard let version = p.version, Self.compare(version, v) != .orderedAscending else { return false }
        }
        if let v = m.siblingFile {
            guard let folder = p.folder,
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent(v).path) else { return false }
        }
        // A rule must say something about the program, not only about its folder.
        return m.fileName != nil || m.productName != nil || m.companyName != nil || m.sha256 != nil || m.siblingFile != nil
    }

    /// The rules for games by Steam app id, in the engine's compatdb format
    /// (one per line), for the file Steam is started with: Steam hands its
    /// environment to every game it starts, and the engine matches each
    /// process by the app id Steam gives it.
    public var steamRules: String {
        rules.compactMap { rule -> String? in
            // Arguments for every process of the game would reach programs that do not take them
            // (the Rockstar Games Launcher's service stops at -nobattleye), so only with a product.
            guard let id = rule.match.steamAppID, let product = rule.match.productName else { return nil }
            var settings: [String] = (rule.set?.arguments ?? []).map { "arguments=\($0)" }
            if let driver = rule.set?.direct3D12Driver { settings.append(driver.setting) }
            guard !settings.isEmpty else { return nil }
            return "exe=steam:\(id);product=\(product);" + settings.joined(separator: ";")
        }.joined(separator: "\n")
    }

    /// The Direct3D 12 driver the rules give a Steam game; nil is the engine's default.
    public func direct3D12Driver(steamAppID id: Int) -> Direct3D12Driver? {
        rules.lazy.filter { $0.match.steamAppID == id }.compactMap(\.set?.direct3D12Driver).first
    }

    /// The kernel-level anti-cheat to warn about before `program` runs. Not for a Steam game that
    /// has a rule of its own: its arguments start it without the anti-cheat (GTA V's Story Mode).
    public func antiCheat(of program: ProgramRecord) -> String? {
        if let id = program.steamAppID, rules.contains(where: { $0.match.steamAppID == id && $0.set?.arguments != nil }) { return nil }
        return ProgramInspector.antiCheat(for: program.executable)
    }

    /// Dotted version numbers compared part by part, missing parts as 0.
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] {
            s.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
