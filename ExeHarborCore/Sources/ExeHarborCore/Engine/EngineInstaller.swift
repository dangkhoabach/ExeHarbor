import Foundation
import Security

/// Puts an engine on disk the only way it works: downloaded by
/// ExeHarbor itself, checked against the pinned SHA-256, unpacked, cleared of
/// the quarantine flag (with it Gatekeeper refuses the engine's libraries),
/// and its loader's signature checked against the pinned Developer ID team.
public enum EngineInstaller {
    public enum Failure: Error, Equatable, LocalizedError {
        case macOSTooOld(String)
        case notAppleSilicon
        case unpack(String)
        case signature(String)
        case notEnoughSpace(needed: Int64, available: Int64)

        public var errorDescription: String? {
            switch self {
            case .macOSTooOld(let needed): "The engine needs macOS \(needed) or later."
            case .notAppleSilicon: "The engine runs only on a Mac with Apple silicon."
            case .unpack(let detail): "The engine could not be unpacked: \(detail)"
            case .signature(let detail): "The engine's signature is not the expected one: \(detail)"
            case .notEnoughSpace(let needed, let available):
                "The engine and the first Windows environment need \(EngineInstaller.bytes(needed)) free on this disk; \(EngineInstaller.bytes(available)) is free."
            }
        }
    }

    public enum Step: Sendable, Equatable {
        case downloading(Double), verifying, unpacking, checkingSignature
    }

    /// Refuses a Mac the engine cannot run on, before anything is downloaded.
    public static func checkHost(for descriptor: EngineDescriptor) throws {
        var arm = 0
        var size = MemoryLayout<Int>.size
        sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0)
        guard arm == 1 else { throw Failure.notAppleSilicon }
        let floor = descriptor.minimumMacOS
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(floor) else {
            throw Failure.macOSTooOld("\(floor.majorVersion).\(floor.minorVersion)")
        }
    }

    /// The engine already in `enginesFolder`, if it is there and still intact.
    public static func installed(_ descriptor: EngineDescriptor, in enginesFolder: URL) -> EngineLayout? {
        let layout = EngineLayout(root: enginesFolder.appendingPathComponent(descriptor.folderName))
        guard FileManager.default.isExecutableFile(atPath: layout.loaderExecutable.path),
              (try? verifySignature(of: layout.loaderApp, teamID: descriptor.teamID)) != nil else { return nil }
        return layout
    }

    /// What the first run puts on disk, measured with Mach9 0.4.0: the
    /// archive (130 MB, deleted after), the engine (1.1 GB), the template
    /// environment (765 MB). Rounded up so the disk is not left full.
    static func bytesNeeded(for descriptor: EngineDescriptor) -> Int64 {
        descriptor.byteCount + 2_500_000_000
    }

    /// Refuses to start a download that cannot finish for lack of space.
    public static func checkSpace(for descriptor: EngineDescriptor, at folder: URL, available: Int64? = nil) throws {
        let free = available ?? (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        guard let free else { return }
        let needed = bytesNeeded(for: descriptor)
        guard free >= needed else { throw Failure.notEnoughSpace(needed: needed, available: free) }
    }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    public static func install(_ descriptor: EngineDescriptor, into enginesFolder: URL,
                               step: @escaping @Sendable (Step) -> Void) async throws -> EngineLayout {
        try checkHost(for: descriptor)
        let fm = FileManager.default
        try fm.createDirectory(at: enginesFolder, withIntermediateDirectories: true)
        try checkSpace(for: descriptor, at: enginesFolder)
        step(.downloading(0))
        // The partial download is kept next to the engines, so a second try continues it.
        let archive = try await Downloader.fetch(descriptor.url, sha256: nil, resumeFolder: enginesFolder.appendingPathComponent(".partial")) {
            step(.downloading($0))
        }
        defer { try? fm.removeItem(at: archive) }
        step(.verifying)
        let actual = try Downloader.sha256Hex(of: archive)
        guard actual == descriptor.sha256 else {
            throw Downloader.Failure.checksum(expected: descriptor.sha256, actual: actual)
        }

        step(.unpacking)
        let staging = enginesFolder.appendingPathComponent(".staging-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        try run("/usr/bin/tar", ["-xJf", archive.path, "-C", staging.path])
        let unpacked = staging.appendingPathComponent(descriptor.archiveRoot)
        guard fm.fileExists(atPath: unpacked.path) else { throw Failure.unpack("no \(descriptor.archiveRoot) folder") }
        // Nothing ExeHarbor downloads is quarantined, but an archive copied in
        // by hand could be, and then every dylib is refused. Clear it anyway.
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", unpacked.path])

        step(.checkingSignature)
        let layout = EngineLayout(root: unpacked)
        try verifySignature(of: layout.loaderApp, teamID: descriptor.teamID)

        let destination = enginesFolder.appendingPathComponent(descriptor.folderName)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: unpacked, to: destination)
        letSystemCheckLibraries(in: destination)
        return EngineLayout(root: destination)
    }

    /// macOS checks a new library the first time a program loads it, 0.1–1 s
    /// for each. A program that pays this in the middle of its start can lock
    /// up: Steam's web helper did on its first start after an install, on
    /// Mach9 0.4.0 and 0.6.0 (0.7.0 fixed the lock itself, and macOS 26 stays on
    /// 0.4.0). Asking to map a library as code has the system check it
    /// now; nothing of the library runs, and whether the mapping is granted
    /// does not matter. On macOS 27.3 this takes 3 s for the whole engine.
    static func letSystemCheckLibraries(in root: URL) {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { ["so", "dylib"].contains($0.pathExtension) } ?? []
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            let file = open(files[index].path, O_RDONLY)
            guard file >= 0 else { return }
            defer { close(file) }
            var info = stat()
            guard fstat(file, &info) == 0, info.st_size > 0 else { return }
            let mapped = mmap(nil, Int(info.st_size), PROT_READ | PROT_EXEC, MAP_PRIVATE, file, 0)
            if mapped != MAP_FAILED { munmap(mapped, Int(info.st_size)) }
        }
    }

    /// The loader app must be signed by a Developer ID certificate Apple
    /// issued to `teamID`, and its whole bundle intact (its embedded
    /// provisioning profile carries the entitlement Wine needs).
    public static func verifySignature(of app: URL, teamID: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.signature("cannot read \(app.lastPathComponent)")
        }
        let text = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(teamID)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure.signature("bad requirement")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            throw Failure.signature(SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)")
        }
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: output) }
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
        guard process.terminationStatus == 0 else {
            throw Failure.unpack("\((tool as NSString).lastPathComponent) failed: \(text.prefix(300))")
        }
        return text
    }
}
