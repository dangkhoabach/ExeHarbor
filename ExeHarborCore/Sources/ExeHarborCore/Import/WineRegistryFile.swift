import Foundation

/// One of the two files Wine keeps a prefix's registry in, `user.reg` and `system.reg`. Wine writes
/// them in a text form of its own, which `regedit` does not import. This picks the keys programs
/// keep their settings in and writes them the way `regedit` reads them. Only read.
struct WineRegistryFile {
    enum Hive: String, CaseIterable {
        case user = "HKEY_CURRENT_USER", machine = "HKEY_LOCAL_MACHINE"
        var fileName: String { self == .user ? "user.reg" : "system.reg" }
    }

    struct Count: Sendable, Equatable {
        var keys = 0
        var values = 0
        /// Values whose text named a folder of the old prefix and now names the new one.
        var moved = 0
        /// Binary values that name a folder of the old prefix, which are left as they are.
        var unmoved = 0
    }

    let hive: Hive
    private let data: Data

    init(_ hive: Hive, of prefix: URL) throws {
        self.hive = hive
        data = try Data(contentsOf: prefix.appendingPathComponent(hive.fileName), options: .mappedIfSafe)
    }

    /// Writes what programs keep in the registry of `prefix` as the text of a `.reg` file, in parts,
    /// without the keys an environment has from the start (`template`).
    static func export(_ prefix: URL, leavingOut template: URL, moving paths: MovedPaths, to write: (Data) throws -> Void) throws -> Count {
        var text = Text()
        text.units = [0xFEFF]       // regedit reads a file without this mark in the ANSI code page.
        text.append("Windows Registry Editor Version 5.00\r\n\r\n")
        var count = Count()
        for hive in Hive.allCases {
            let file: WineRegistryFile
            do { file = try WineRegistryFile(hive, of: prefix) } catch CocoaError.fileReadNoSuchFile { continue }
            let own = try WineRegistryFile(hive, of: template).groups()
            var isOpen = false
            try file.read { key in
                if isOpen { text.append("\r\n") }
                isOpen = false
                if text.units.count > 1 << 16 { try write(text.take()) }
                guard let group = Self.group(of: key, in: hive), !own.contains(group) else { return false }
                text.append("[\(hive.rawValue)\\\(key)]\r\n")
                count.keys += 1
                isOpen = true
                return true
            } value: { name, type, bytes in
                var bytes = bytes
                if [1, 2, 7].contains(type), bytes.count % 2 == 0 {
                    let units = Self.units(bytes), moved = paths.move(units)
                    if moved != units {
                        count.moved += 1
                        bytes = Self.bytes(moved)
                    }
                } else if type != 4, paths.isNamed(in: bytes) {
                    count.unmoved += 1
                }
                count.values += 1
                text.append(name: name, type: type, bytes: bytes)
            }
            if isOpen { text.append("\r\n") }
        }
        try write(text.take())
        return count
    }

    /// The text of a value, or nil when there is none.
    func string(_ name: String, in key: String) throws -> String? {
        var found: String?
        try read { $0.caseInsensitiveCompare(key) == .orderedSame } value: { units, type, bytes in
            if type == 1 || type == 2, String(decoding: units, as: UTF16.self).caseInsensitiveCompare(name) == .orderedSame {
                found = String(decoding: Self.units(bytes).prefix { $0 != 0 }, as: UTF16.self)
            }
        }
        return found
    }

    // MARK: - Which keys

    /// What belongs to one program or publisher and is taken as a whole: `software\<publisher>`, and
    /// the entry of a program in Windows' list of installed ones. Nil for a key that is part of
    /// Windows. In lowercase.
    static func group(of key: String, in hive: Hive) -> String? {
        let parts = key.lowercased().split(separator: "\\", omittingEmptySubsequences: false)
        guard parts.first == "software" else { return nil }
        let start = hive == .machine && parts.dropFirst().first == "wow6432node" ? 2 : 1
        guard parts.count > start else { return nil }
        var length = start + 1
        if parts[start...].starts(with: ["microsoft", "windows", "currentversion", "uninstall"]) {
            length = start + 5
            guard parts.count >= length else { return nil }
        } else if ["microsoft", "classes", "policies", "wine", "wow6432node"].contains(parts[start]) {
            return nil
        }
        return parts.prefix(length).joined(separator: "\\")
    }

    /// What programs registered with Windows in `prefix`, which stays behind: types of files and
    /// parts for other programs, and services. By name, without what an environment has from the start.
    /// Of the types only those that name a file outside of Windows' own folders: every version of
    /// Wine registers other ones of its own.
    static func registrations(of prefix: URL, leavingOut template: URL) throws -> (types: [String], services: [String]) {
        let here = try registrations(of: prefix), new = try registrations(of: template)
        return (here.types.filter { new.types[$0.key] == nil }.values.sorted(), here.services.filter { new.services[$0.key] == nil }.values.sorted())
    }

    /// By the name in lowercase, as Windows compares them.
    private static func registrations(of prefix: URL) throws -> (types: [String: String], services: [String: String]) {
        var types: [String: String] = [:], services: [String: String] = [:]
        for hive in Hive.allCases {
            let file: WineRegistryFile
            do { file = try WineRegistryFile(hive, of: prefix) } catch CocoaError.fileReadNoSuchFile { continue }
            var type = ""
            try file.read { key in
                let parts = key.split(separator: "\\").filter { $0.lowercased() != "wow6432node" }, place = parts.prefix(3).map { $0.lowercased() }
                guard parts.count > 2 else { return false }
                if place.starts(with: ["software", "classes"]) {
                    // Those with a number for a name are one level down.
                    let isNumbered = ["clsid", "interface", "typelib", "appid"].contains(place[2])
                    guard !isNumbered || parts.count > 3, place[2] != "installer" else { return false }     // What Windows Installer notes for itself.
                    type = parts[2...(isNumbered ? 3 : 2)].joined(separator: "\\")
                    return types[type.lowercased()] == nil
                } else if place[0] == "system", place[1].hasPrefix("controlset"), place[2] == "services", parts.count > 3 {
                    services[parts[3].lowercased()] = String(parts[3])
                }
                return false
            } value: { _, kind, bytes in
                if kind == 1 || kind == 2, bytes.contains(0x3A), isOutsideWindows(units(bytes)) { types[type.lowercased()] = type }
            }
        }
        return (types, services)
    }

    /// Whether a text names a file on a drive that is not Windows' own.
    private static func isOutsideWindows(_ text: [UInt16]) -> Bool {
        guard let colon = text.indices.dropFirst().first(where: { text[$0] == 0x3A && text.dropFirst($0 + 1).first == 0x5C }) else { return false }
        let path = String(decoding: text[(colon - 1)...], as: UTF16.self).lowercased().replacingOccurrences(of: "\\", with: "/")
        return !path.hasPrefix("c:/") || !PrefixSurvey.isWindows(String(path.dropFirst(3)))
    }

    private func groups() throws -> Set<String> {
        var groups = Set<String>()
        try read { key in
            if let group = Self.group(of: key, in: hive) { groups.insert(group) }
            return false
        } value: { _, _, _ in }
        return groups
    }

    // MARK: - Wine's text form

    /// Goes through the file line by line. `value` gets the values of the keys that `key` answers
    /// true for: the name in UTF-16, the type as Windows numbers it, the bytes as Windows keeps them.
    private func read(key begin: (String) throws -> Bool, value: ([UInt16], UInt32, [UInt8]) throws -> Void) throws {
        try data.withUnsafeBytes { (file: UnsafeRawBufferPointer) in
            var position = 0, isWanted = false
            func nextLine() -> UnsafeRawBufferPointer? {
                guard position < file.count else { return nil }
                let start = position
                let end = memchr(file.baseAddress! + start, 0x0A, file.count - start).map { file.baseAddress!.distance(to: $0) } ?? file.count
                position = end + 1
                return UnsafeRawBufferPointer(rebasing: file[start..<end])
            }
            while let line = nextLine() {
                guard let first = line.first else { continue }
                if first == UInt8(ascii: "[") {
                    var next = 1
                    let name = Self.unescape(line, from: &next, until: UInt8(ascii: "]"))
                    // Lines about the key itself. One with "#link" is a second name of another key.
                    var isLink = false
                    while position < file.count, file[position] == UInt8(ascii: "#"), let about = nextLine() {
                        if about.starts(with: "#link".utf8) { isLink = true }
                    }
                    // A line break in a name would end its line in a .reg file.
                    isWanted = try begin(isLink || name.contains { $0 < 0x20 } ? "" : String(decoding: name, as: UTF16.self))
                    continue
                }
                guard isWanted, first == UInt8(ascii: "\"") || first == UInt8(ascii: "@") else { continue }
                var next = 1
                let name = first == UInt8(ascii: "@") ? [] : Self.unescape(line, from: &next, until: UInt8(ascii: "\""))
                guard next < line.count, line[next] == UInt8(ascii: "=") else { continue }
                let rest = UnsafeRawBufferPointer(rebasing: line[(next + 1)...])
                if rest.first == UInt8(ascii: "\"") {
                    next = 1
                    try value(name, 1, Self.bytes(Self.unescape(rest, from: &next, until: UInt8(ascii: "\"")) + [0]))
                } else if rest.starts(with: "str(".utf8) {
                    next = 4
                    let type = Self.hex(rest, from: &next, digits: 8)
                    next += 3       // `):"`
                    try value(name, type, Self.bytes(Self.unescape(rest, from: &next, until: UInt8(ascii: "\"")) + [0]))
                } else if rest.starts(with: "dword:".utf8) {
                    next = 6
                    let number = Self.hex(rest, from: &next, digits: 8)
                    try value(name, 4, (0..<4).map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) })
                } else if rest.starts(with: "hex".utf8) {
                    var type: UInt32 = 3
                    next = 3
                    if next < rest.count, rest[next] == UInt8(ascii: "(") {
                        next += 1
                        type = Self.hex(rest, from: &next, digits: 8)
                        next += 1
                    }
                    next += 1       // `:`
                    var bytes: [UInt8] = [], part = rest
                    while true {
                        while next < part.count {
                            let before = next
                            let byte = Self.hex(part, from: &next, digits: 2)
                            if next > before { bytes.append(UInt8(byte)) } else { next += 1 }
                        }
                        // A long value goes on in the next line.
                        guard part.last == UInt8(ascii: "\\"), let more = nextLine() else { break }
                        part = more
                        next = 0
                    }
                    try value(name, type, bytes)
                }
            }
        }
    }

    /// Reads up to `end` and past it. Wine writes everything outside of ASCII as `\x` with up to four digits.
    private static func unescape(_ line: UnsafeRawBufferPointer, from next: inout Int, until end: UInt8) -> [UInt16] {
        var units: [UInt16] = []
        while next < line.count, line[next] != end {
            guard line[next] == UInt8(ascii: "\\"), next + 1 < line.count else {
                units.append(UInt16(line[next]))
                next += 1
                continue
            }
            let escaped = line[next + 1]
            next += 2
            switch escaped {
            case UInt8(ascii: "x"): units.append(UInt16(hex(line, from: &next, digits: 4)))
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var number = UInt16(escaped & 7), digits = 1
                while digits < 3, next < line.count, (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(line[next]) {
                    number = number * 8 + UInt16(line[next] & 7)
                    next += 1
                    digits += 1
                }
                units.append(number)
            case UInt8(ascii: "a"): units.append(7)
            case UInt8(ascii: "b"): units.append(8)
            case UInt8(ascii: "e"): units.append(27)
            case UInt8(ascii: "f"): units.append(12)
            case UInt8(ascii: "n"): units.append(10)
            case UInt8(ascii: "r"): units.append(13)
            case UInt8(ascii: "t"): units.append(9)
            case UInt8(ascii: "v"): units.append(11)
            default: units.append(UInt16(escaped))
            }
        }
        next += 1
        return units
    }

    private static func hex(_ line: UnsafeRawBufferPointer, from next: inout Int, digits: Int) -> UInt32 {
        var number: UInt32 = 0, left = digits
        while left > 0, next < line.count, let digit = Character(UnicodeScalar(line[next])).hexDigitValue {
            number = number << 4 | UInt32(digit)
            next += 1
            left -= 1
        }
        return number
    }

    static func units(_ bytes: [UInt8]) -> [UInt16] {
        stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
    }

    static func bytes(_ units: [UInt16]) -> [UInt8] {
        units.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
    }

    // MARK: - regedit's text form

    /// In UTF-16 units and not a `String`, which cannot hold every value: Windows allows half a surrogate pair.
    private struct Text {
        var units: [UInt16] = []

        mutating func append(_ text: String) { units.append(contentsOf: text.utf16) }

        mutating func append(name: [UInt16], type: UInt32, bytes: [UInt8]) {
            if name.isEmpty { append("@") } else { append(quoted: name) }
            append("=")
            let text = type == 1 && bytes.count % 2 == 0 ? WineRegistryFile.units(bytes) : []
            if type == 4, bytes.count == 4 {
                append("dword:")
                for byte in bytes.reversed() { append(hex: byte) }
            } else if text.last == 0, text.dropLast().allSatisfy({ $0 >= 0x20 }) {
                append(quoted: Array(text.dropLast()))
            } else {
                // Also text with a line break or without its end, which the quoted form cannot say.
                append(type == 3 ? "hex:" : "hex(\(String(type, radix: 16))):")
                for (index, byte) in bytes.enumerated() {
                    if index > 0 { append(",") }
                    append(hex: byte)
                }
            }
            append("\r\n")
        }

        private mutating func append(quoted text: [UInt16]) {
            append("\"")
            for unit in text {
                switch unit {
                case 0x0A: append("\\n")
                case 0x0D: append("\\r")
                case 0x22, 0x5C: units.append(contentsOf: [0x5C, unit])
                default: units.append(unit)
                }
            }
            append("\"")
        }

        private mutating func append(hex byte: UInt8) {
            for digit in [byte >> 4, byte & 15] { units.append(UInt16(digit < 10 ? 0x30 + digit : 0x57 + digit)) }
        }

        mutating func take() -> Data {
            defer { units.removeAll(keepingCapacity: true) }
            return Data(WineRegistryFile.bytes(units))
        }
    }
}

/// The folders of a prefix that have another address in the environment it is brought into, for text
/// that names them: the prefix itself, by its Mac path, and the user's Windows profile.
struct MovedPaths {
    private let pairs: [(from: [UInt16], to: [UInt16])]

    /// - Parameter profile: the name of the profile folder, before and after.
    init(from old: URL, to new: URL, profile: (old: String, new: String)) {
        let users = "drive_c/users/"
        let paths = [(old.path + "/" + users + profile.old, new.path + "/" + users + profile.new),
                     (old.path, new.path), ("C:/users/" + profile.old, "C:/users/" + profile.new)]
        pairs = paths.flatMap { pair in
            [pair, (pair.0.replacingOccurrences(of: "/", with: "\\"), pair.1.replacingOccurrences(of: "/", with: "\\"))]
        }.map { (Array($0.0.utf16).map(Self.lower), Array($0.1.utf16)) }
    }

    func move(_ text: [UInt16]) -> [UInt16] {
        var result: [UInt16] = [], index = 0, isChanged = false
        while index < text.count {
            if let pair = pairs.first(where: { Self.starts(text, at: index, with: $0.from) }) {
                result += pair.to
                index += pair.from.count
                isChanged = true
            } else {
                result.append(text[index])
                index += 1
            }
        }
        return isChanged ? result : text
    }

    /// Whether binary data holds one of the old addresses, in either of the two ways Windows writes text.
    func isNamed(in bytes: [UInt8]) -> Bool {
        guard bytes.count > 8 else { return false }
        let forms = [bytes.map(UInt16.init), WineRegistryFile.units(bytes), WineRegistryFile.units(Array(bytes.dropFirst()))]
        return forms.contains { text in
            text.indices.contains { index in pairs.contains { Self.starts(text, at: index, with: $0.from) } }
        }
    }

    /// Without upper and lower case, as Windows, and only a whole folder name.
    private static func starts(_ text: [UInt16], at index: Int, with path: [UInt16]) -> Bool {
        guard lower(text[index]) == path[0], index + path.count <= text.count else { return false }
        for offset in path.indices where lower(text[index + offset]) != path[offset] { return false }
        guard index + path.count < text.count else { return true }
        // What can follow a path in text; a letter, a digit or a space is a longer name.
        return [0x5C, 0x2F, 0x22, 0x27, 0x3B, 0x2C, 0x00].contains(text[index + path.count])
    }

    private static func lower(_ unit: UInt16) -> UInt16 { (0x41...0x5A).contains(unit) ? unit + 32 : unit }
}
