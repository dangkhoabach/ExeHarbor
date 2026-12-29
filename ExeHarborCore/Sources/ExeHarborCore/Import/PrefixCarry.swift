import Darwin
import Foundation

/// Copies what a survey found into an environment. On one APFS volume the files are cloned, which
/// takes seconds and almost no disk whatever their size; to another volume they are copied. Nothing
/// is ever moved, written over or changed in the prefix, and no link is followed.
struct PrefixCarry {
    struct Progress: Sendable, Equatable {
        /// What is being copied: the name of a program's folder, most of the time.
        var name: String
        var bytes: Int
        var total: Int
    }

    let survey: PrefixSurvey
    let prefix: URL
    let environment: URL
    /// Where the environment will be in the end, for links that name it.
    let address: URL
    let report: (Progress) -> Void

    /// Files that could not be read, which are not in the environment.
    private(set) var skipped: [String] = []
    private var bytes = 0
    private var name = ""
    private var lastReport = ContinuousClock.now - .seconds(1)

    init(_ survey: PrefixSurvey, from prefix: URL, into environment: URL, address: URL, report: @escaping (Progress) -> Void) {
        self.survey = survey
        self.prefix = prefix
        self.environment = environment
        self.address = address
        self.report = report
    }

    /// - Parameter drives: the letters of the drives that the environment gets as well.
    mutating func run(drives: Set<String>) throws {
        let fm = FileManager.default
        var end = 0
        for item in survey.items {
            name = (item.path as NSString).lastPathComponent
            let place = environment.appendingPathComponent(item.destination)
            try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            // The environment's own link to a folder of the Mac, where the prefix has a folder with files.
            if (try? fm.destinationOfSymbolicLink(atPath: place.path)) != nil { try fm.removeItem(at: place) }
            try copy(item.path, to: item.destination)
            end += item.bytes
            bytes = end
        }
        let paths = MovedPaths(from: prefix, to: address, profile: survey.profile)
        for link in survey.ownLinks {
            guard let place = survey.destination(of: link).map(environment.appendingPathComponent),
                  let target = try? fm.destinationOfSymbolicLink(atPath: place.path) else { continue }
            try fm.removeItem(at: place)
            try fm.createSymbolicLink(atPath: place.path, withDestinationPath: String(decoding: paths.move(Array(target.utf16)), as: UTF16.self))
        }
        for drive in survey.drives where drives.contains(drive.letter) {
            let link = environment.appendingPathComponent("dosdevices/\(drive.letter.lowercased()):")
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == nil { try fm.createSymbolicLink(at: link, withDestinationURL: drive.target) }
        }
        // Shortcuts and files of settings go on naming the old profile.
        let old = environment.appendingPathComponent("drive_c/users/\(survey.profile.old)")
        if survey.profile.old.lowercased() != survey.profile.new.lowercased(), !fm.fileExists(atPath: old.path) {
            try fm.createSymbolicLink(atPath: old.path, withDestinationPath: survey.profile.new)
        }
    }

    private mutating func copy(_ path: String, to destination: String) throws {
        try Task.checkCancellation()
        send()
        let source = prefix.appendingPathComponent(path).path, target = environment.appendingPathComponent(destination).path
        if survey.bigFolders.contains(path) {
            // In parts, between which it can be cancelled.
            try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
            for name in try FileManager.default.contentsOfDirectory(atPath: source).sorted() { try copy(path + "/" + name, to: destination + "/" + name) }
            _ = copyfile(source, target, nil, copyfile_flags_t(COPYFILE_METADATA))
            return
        }
        if clonefile(source, target, UInt32(CLONE_NOFOLLOW)) == 0 { return }
        guard errno != ENOSPC else { throw ImportFailure.copy(path, errno) }
        try copyFiles(source, target, path)
    }

    /// File by file, for another volume or a folder with a file that cannot be read. Each is still cloned where that works.
    private mutating func copyFiles(_ source: String, _ target: String, _ path: String) throws {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let status: copyfile_callback_t = { what, stage, state, source, _, context in
            let carry = context!.assumingMemoryBound(to: PrefixCarry.self)
            if Task.isCancelled { return COPYFILE_QUIT }
            var copied: off_t = 0
            switch (what, stage) {
            case (COPYFILE_COPY_DATA, COPYFILE_PROGRESS):
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                carry.pointee.send(with: Int(copied))
            case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                carry.pointee.bytes += Int(copied)
            case (_, COPYFILE_ERR):
                guard errno == EACCES || errno == EPERM, let source else { return COPYFILE_QUIT }
                carry.pointee.skipped.append(String(String(cString: source).dropFirst(carry.pointee.prefix.path.count + 1)))
                return COPYFILE_SKIP
            default: break
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(status, to: UnsafeRawPointer.self))
        let result = withUnsafeMutablePointer(to: &self) { context in
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context)
            return copyfile(source, target, state, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_RECURSIVE))
        }
        let code = errno
        try Task.checkCancellation()
        guard result == 0 else { throw ImportFailure.copy(path, code) }
    }

    private mutating func send(with part: Int = 0) {
        guard ContinuousClock.now - lastReport > .milliseconds(50) else { return }
        lastReport = .now
        report(Progress(name: name, bytes: bytes + part, total: survey.bytes))
    }
}

public enum ImportFailure: Error, Equatable {
    /// A program of the bottle runs: its files would change while they are copied.
    case running
    case notEnoughSpace(needed: Int64, available: Int64)
    /// The file or folder, and the system's error number.
    case copy(String, Int32)
}
