import Foundation

/// Makes the engine's COM type libraries readable the way Windows' are.
///
/// Wine registers a type library that is the second or third one inside a DLL
/// as `C:\windows\system32\name.dll\2`. Windows reads that form, but Python's
/// comtypes (and pywinauto on top of it) checks the path with `os.path.exists`
/// and stops with an AssertionError. Each of those becomes a `.tlb` file of
/// its own, next to the DLL, and the registry points at it.
///
/// UIAutomationCore.dll also holds its type libraries in another order than
/// Windows': its first one, the one `LoadTypeLib("UIAutomationCore.dll")`
/// returns, is Wine's private one, where Windows has UIAutomationClient. The
/// environment's copy of the DLL gets the two swapped. The engine's own file
/// is never touched: the copy in the environment is only read for resources.
public enum TypeLibRepair {
    static let marker = ".exeharbor-typelibs"

    /// DLLs whose first type library on Windows is a later one in the engine's.
    static let windowsFirst: [String: UInt32] = ["uiautomationcore": 2]

    /// The marker holds the state of the engine's files the repair was made on
    /// (`EnvironmentStore.engineStamp`): another engine replaces the DLLs in
    /// the environment and registers their type libraries by number again.
    public static func isApplied(in prefix: URL) -> Bool {
        guard let applied = try? String(contentsOf: prefix.appendingPathComponent(marker), encoding: .utf8) else { return false }
        return applied == EnvironmentStore.engineStamp(of: prefix)
    }

    public enum Failure: Error, LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self { case .unreadable(let file): "The type library in \(file) could not be read." }
        }
    }

    /// A registered type library: its registry key and where it points.
    struct Registration: Equatable {
        var key: String          // Software\Classes\Typelib\{…}\1.0\0\win64
        var dll: String          // uiautomationcore (lower case, no extension)
        var index: UInt32
    }

    public static func apply(to prefix: URL, engine: EngineLayout) async throws {
        guard !isApplied(in: prefix) else { return }
        let registry = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let found = registrations(in: registry)
        let windows = prefix.appendingPathComponent("drive_c/windows")
        var lines: [String] = []
        for dll in Set(found.map(\.dll)).sorted() {
            let swap = windowsFirst[dll]
            for folder in ["system32", "syswow64"] {
                let file = windows.appendingPathComponent("\(folder)/\(dll).dll")
                guard var data = try? Data(contentsOf: file) else { continue }
                guard let libraries = typeLibraries(in: data) else { throw Failure.unreadable(file.path) }
                if let swap, let first = libraries[1], let other = libraries[swap] {
                    let a = data.subdata(in: first.entry..<first.entry + 16)
                    let b = data.subdata(in: other.entry..<other.entry + 16)
                    data.replaceSubrange(first.entry..<first.entry + 16, with: b)
                    data.replaceSubrange(other.entry..<other.entry + 16, with: a)
                    try data.write(to: file)
                }
                for index in Set(found.filter { $0.dll == dll }.map { position(of: $0.index, swap: swap) }) where index != 1 {
                    guard let library = typeLibraries(in: data)?[index] else { throw Failure.unreadable(file.path) }
                    try library.data.write(to: windows.appendingPathComponent("\(folder)/\(dll)_\(index).tlb"))
                }
            }
        }
        for item in found {
            let index = position(of: item.index, swap: windowsFirst[item.dll])
            let path = index == 1 ? "C:\\\\windows\\\\system32\\\\\(item.dll).dll" : "C:\\\\windows\\\\system32\\\\\(item.dll)_\(index).tlb"
            lines += ["[HKEY_LOCAL_MACHINE\\\(item.key)]", "@=\"\(path)\"", ""]
        }
        if !lines.isEmpty {
            try await EnvironmentStore.importRegistry(
                (["Windows Registry Editor Version 5.00", ""] + lines).joined(separator: "\n"), into: prefix, engine: engine)
        }
        try EnvironmentStore.engineStamp(of: prefix).write(to: prefix.appendingPathComponent(marker), atomically: true, encoding: .utf8)
    }

    /// Where a library registered at `index` sits once the swap is made.
    static func position(of index: UInt32, swap: UInt32?) -> UInt32 {
        guard let swap else { return index }
        return index == 1 ? swap : index == swap ? 1 : index
    }

    /// The `win32`/`win64` values of `HKLM\Software\Classes\Typelib` that name
    /// a type library by its number inside a DLL in system32.
    static func registrations(in systemReg: String) -> [Registration] {
        var result: [Registration] = []
        var key: String?
        let keyPattern = /^Software\\Classes\\Typelib\\\{[0-9A-Fa-f-]+\}\\[^\\]+\\[0-9A-Fa-f]+\\win(32|64)$/
        let valuePattern = /^@="C:\\\\windows\\\\system32\\\\(\w+)\.dll\\\\(\d+)"$/
        for line in systemReg.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                let name = line[line.index(after: line.startIndex)..<end].replacingOccurrences(of: "\\\\", with: "\\")
                key = name.wholeMatch(of: keyPattern) != nil ? name : nil
            } else if let key, let match = line.wholeMatch(of: valuePattern), let index = UInt32(match.2) {
                result.append(Registration(key: key, dll: match.1.lowercased(), index: index))
            }
        }
        return result
    }

    /// The `TYPELIB` resources of a PE file by number: the file offset of each
    /// one's `IMAGE_RESOURCE_DATA_ENTRY` and its bytes. Nil when it is not a PE.
    static func typeLibraries(in file: Data) -> [UInt32: (entry: Int, data: Data)]? {
        let bytes = [UInt8](file)
        func u16(_ o: Int) -> Int? { o >= 0 && o + 2 <= bytes.count ? Int(bytes[o]) | Int(bytes[o + 1]) << 8 : nil }
        func u32(_ o: Int) -> Int? {
            guard let lo = u16(o), let hi = u16(o + 2) else { return nil }
            return lo | hi << 16
        }
        guard u16(0) == 0x5A4D, let pe = u32(0x3C), u32(pe) == 0x4550,
              let sectionCount = u16(pe + 6), let optionalSize = u16(pe + 20), let magic = u16(pe + 24) else { return nil }
        let directories = pe + 24 + (magic == 0x20B ? 112 : 96)
        guard let resourceRVA = u32(directories + 16), resourceRVA > 0 else { return [:] }
        let sections = (0..<sectionCount).compactMap { i -> (va: Int, size: Int, raw: Int)? in
            let s = pe + 24 + optionalSize + i * 40
            guard let virtualSize = u32(s + 8), let va = u32(s + 12), let rawSize = u32(s + 16), let raw = u32(s + 20) else { return nil }
            return (va, max(virtualSize, rawSize), raw)
        }
        func offset(_ rva: Int) -> Int? {
            sections.first { rva >= $0.va && rva < $0.va + $0.size }.map { $0.raw + rva - $0.va }
        }
        guard let root = offset(resourceRVA) else { return nil }
        func entries(_ directory: Int) -> [(name: String?, id: Int, target: Int, isDirectory: Bool)] {
            guard let named = u16(root + directory + 12), let ids = u16(root + directory + 14) else { return [] }
            return (0..<min(named + ids, 4096)).compactMap { i in
                let at = root + directory + 16 + i * 8
                guard let name = u32(at), let target = u32(at + 4) else { return nil }
                var text: String?
                if name & 0x8000_0000 != 0, let length = u16(root + (name & 0x7FFF_FFFF)) {
                    let start = root + (name & 0x7FFF_FFFF) + 2
                    guard start + length * 2 <= bytes.count else { return nil }
                    text = String(utf16CodeUnits: (0..<length).map { UInt16(bytes[start + $0 * 2]) | UInt16(bytes[start + $0 * 2 + 1]) << 8 },
                                  count: length)
                }
                return (text, name & 0x7FFF_FFFF, target & 0x7FFF_FFFF, target & 0x8000_0000 != 0)
            }
        }
        guard let type = entries(0).first(where: { $0.name == "TYPELIB" && $0.isDirectory }) else { return [:] }
        var result: [UInt32: (entry: Int, data: Data)] = [:]
        for item in entries(type.target) where item.name == nil && item.isDirectory {
            guard let language = entries(item.target).first(where: { !$0.isDirectory }),
                  let rva = u32(root + language.target), let size = u32(root + language.target + 4),
                  let start = offset(rva), start + size <= bytes.count else { return nil }
            result[UInt32(item.id)] = (root + language.target, file.subdata(in: start..<start + size))
        }
        return result
    }
}
