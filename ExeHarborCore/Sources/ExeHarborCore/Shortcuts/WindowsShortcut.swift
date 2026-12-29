import Foundation

/// A Windows `.lnk` file (MS-SHLLINK), read for what an installer meant to
/// put in the Start menu: the target, its arguments and working folder.
public struct WindowsShortcut: Sendable, Equatable {
    public var target: String
    public var arguments: String?
    public var workingDirectory: String?
    public var name: String

    public init?(url: URL) {
        guard let data = try? Data(contentsOf: url), data.count >= 76, data.u32(0) == 0x4C,
              let flags = data.u32(0x14) else { return nil }
        let hasIDList = flags & 0x1 != 0, hasLinkInfo = flags & 0x2 != 0, hasName = flags & 0x4 != 0
        let hasRelativePath = flags & 0x8 != 0, hasWorkingDir = flags & 0x10 != 0
        let hasArguments = flags & 0x20 != 0, hasIcon = flags & 0x40 != 0, isUnicode = flags & 0x80 != 0
        var o = 76
        if hasIDList {
            guard let size = data.u16(o) else { return nil }
            o += 2 + Int(size)
        }
        var target: String?
        if hasLinkInfo {
            guard let size = data.u32(o).map(Int.init), let headerSize = data.u32(o + 4).map(Int.init),
                  let infoFlags = data.u32(o + 8), o + size <= data.count else { return nil }
            if infoFlags & 0x1 != 0 {
                // VolumeIDAndLocalBasePath: the Unicode offsets exist when the header is 0x24 bytes or more.
                if headerSize >= 0x24, let unicodeBase = data.u32(o + 0x1C).map(Int.init), unicodeBase > 0,
                   let unicodeSuffix = data.u32(o + 0x20).map(Int.init) {
                    target = Self.utf16z(data, o + unicodeBase) + Self.utf16z(data, o + unicodeSuffix)
                } else if let base = data.u32(o + 0x10).map(Int.init), let suffix = data.u32(o + 0x18).map(Int.init) {
                    target = (data.cString(o + base, max: 1024) ?? "") + (data.cString(o + suffix, max: 1024) ?? "")
                }
            }
            o += size
        }
        func counted() -> String? {
            guard let count = data.u16(o).map(Int.init) else { return nil }
            let bytes = isUnicode ? count * 2 : count
            guard o + 2 + bytes <= data.count else { return nil }
            let slice = data.subdata(in: o + 2..<o + 2 + bytes)
            o += 2 + bytes
            return isUnicode ? String(data: slice, encoding: .utf16LittleEndian) : String(data: slice, encoding: .windowsCP1252)
        }
        let nameString = hasName ? counted() : nil
        let relative = hasRelativePath ? counted() : nil
        workingDirectory = hasWorkingDir ? counted() : nil
        arguments = hasArguments ? counted() : nil
        _ = hasIcon ? counted() : nil
        _ = nameString
        guard let resolved = target ?? relative, !resolved.isEmpty else { return nil }
        self.target = resolved
        name = url.deletingPathExtension().lastPathComponent
        arguments = arguments?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        if arguments?.isEmpty == true { arguments = nil }
    }

    static func utf16z(_ data: Data, _ o: Int) -> String {
        var units: [UInt16] = []
        var i = o
        while let unit = data.u16(i), unit != 0, units.count < 4096 { units.append(unit); i += 2 }
        return String(utf16CodeUnits: units, count: units.count)
    }
}

/// Programs an installer added: the shortcuts it put in the Start menu (and
/// on the desktop, which is the Mac's own Desktop through the shared folder).
public enum InstalledProgramScanner {
    public struct Found: Sendable, Equatable {
        public var name: String
        /// The Mac path of the program.
        public var executable: URL
        public var arguments: String?
        public var shortcut: URL
    }

    /// One shortcut per program inside the prefix: when several point at the
    /// same `.exe` (VLC adds "skinned" and "reset preferences" ones), the one
    /// without arguments, then the shortest name. Uninstallers left out.
    public static func scan(prefix: URL, extraFolders: [URL] = [], since: Date? = nil) -> [Found] {
        let fm = FileManager.default
        // Start menus are searched through, desktops only at their top level (installers
        // put shortcuts right on them). Nothing outside the prefix is read: a desktop
        // linked to the Mac's own is skipped, since macOS asks the user before an app
        // reads the Desktop folder, and the read waits for the answer.
        var menus = [prefix.appendingPathComponent("drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs")]
        var desktops: [URL] = []
        let users = prefix.appendingPathComponent("drive_c/users")
        for user in (try? fm.contentsOfDirectory(atPath: users.path)) ?? []
        where (try? fm.destinationOfSymbolicLink(atPath: users.appendingPathComponent(user).path)) == nil {
            menus.append(users.appendingPathComponent("\(user)/AppData/Roaming/Microsoft/Windows/Start Menu/Programs"))
            desktops.append(users.appendingPathComponent("\(user)/Desktop"))
        }
        menus += extraFolders
        var candidates: [URL] = []
        for menu in menus {
            guard let walker = fm.enumerator(at: menu, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for case let url as URL in walker where url.pathExtension.lowercased() == "lnk" { candidates.append(url) }
        }
        for desktop in desktops where !desktop.resolvingSymlinksInPath().path.hasPrefix(fm.homeDirectoryForCurrentUser.path + "/Desktop") {
            let folder = desktop.resolvingSymlinksInPath()
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.lowercased().hasSuffix(".lnk") {
                candidates.append(folder.appendingPathComponent(name))
            }
        }
        var found: [Found] = []
        do {
            for url in candidates {
                if let since, let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   modified < since { continue }
                guard let link = WindowsShortcut(url: url), link.target.lowercased().hasSuffix(".exe"),
                      let exe = Mach9Adapter.macPath(link.target, prefix: prefix),
                      exe.path.hasPrefix(prefix.path), fm.fileExists(atPath: exe.path) else { continue }
                let lowered = (link.name + " " + exe.lastPathComponent).lowercased()
                if ["uninstall", "unins0", "uninst", "remove ", "repair"].contains(where: lowered.contains) { continue }
                let item = Found(name: link.name, executable: exe, arguments: link.arguments, shortcut: url)
                let key = exe.standardizedFileURL.path.lowercased()
                if let index = found.firstIndex(where: { $0.executable.standardizedFileURL.path.lowercased() == key }) {
                    if Self.isBetter(item, than: found[index]) { found[index] = item }
                } else {
                    found.append(item)
                }
            }
        }
        return found
    }

    /// Scans until two scans in a row find the same programs, or until nothing of the installer
    /// runs. The end of the process that was started says too little: the installer may be open
    /// a second time by then, and what it opened on its last page may run on for hours.
    public static func scan(prefix: URL, since: Date, every interval: Duration = .seconds(3),
                            whileRunning isRunning: @Sendable () async -> Bool) async -> [Found] {
        var last: [Found] = []
        while true {
            let isOver = await !isRunning()
            let found = scan(prefix: prefix, since: since)
            if isOver || (!found.isEmpty && found == last) { return found }
            last = found
            try? await Task.sleep(for: interval)
        }
    }

    static func isBetter(_ a: Found, than b: Found) -> Bool {
        if (a.arguments == nil) != (b.arguments == nil) { return a.arguments == nil }
        return a.name.count < b.name.count
    }
}
