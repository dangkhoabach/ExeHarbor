import Foundation

/// What can be learned from a Windows executable without running it: the CPU
/// it was built for, whether it opens a window, the DLLs it imports, its
/// version information and its icon. The format is Microsoft's PE/COFF.
public struct PEFile: Sendable {
    public enum Machine: Sendable, Equatable, Hashable {
        case x86, x64, arm64, arm64ec, other(UInt16)

        init(_ raw: UInt16) {
            switch raw {
            case 0x014C: self = .x86
            case 0x8664: self = .x64
            case 0xAA64: self = .arm64
            case 0xA641: self = .arm64ec
            default: self = .other(raw)
            }
        }
    }

    public enum Subsystem: Sendable, Equatable {
        case gui, console, other(UInt16)
    }

    public struct Section: Sendable, Equatable {
        public let name: String
        public let virtualAddress: Int
        public let virtualSize: Int
        public let rawOffset: Int
        public let rawSize: Int
        public let characteristics: UInt32
    }

    public enum ParseError: Error, Equatable {
        case notPE
        case truncated
    }

    public let machine: Machine
    public let subsystem: Subsystem
    public let is64Bit: Bool
    /// A .NET assembly (it has a CLR header), which needs Wine Mono or .NET.
    public let isDotNet: Bool
    /// Every DLL imported, normal and delay-loaded, lowercased, sorted.
    public let imports: [String]
    public let sections: [Section]
    /// Where data appended after the last section starts (installers keep
    /// their payload there); equal to `fileSize` when there is none.
    public let overlayOffset: Int
    public let fileSize: Int
    /// `StringFileInfo` values (`CompanyName`, `ProductName`, `FileDescription`,
    /// `ProductVersion`, ...), first language found.
    public let versionStrings: [String: String]

    let source: any ByteSource
    let resourceRoot: (rva: Int, size: Int)?

    public init(url: URL) throws {
        try self.init(source: FileSource(url: url))
    }

    public init(source: any ByteSource) throws {
        self.source = source
        fileSize = source.size
        guard let dos = source.read(0, 64), dos.u16(0) == 0x5A4D, let peOffset = dos.u32(0x3C).map(Int.init),
              let header = source.read(peOffset, 24), header.u32(0) == 0x0000_4550 else { throw ParseError.notPE }
        guard let rawMachine = header.u16(4), let sectionCount = header.u16(6).map(Int.init),
              let optionalSize = header.u16(20).map(Int.init) else { throw ParseError.truncated }
        machine = Machine(rawMachine)

        let optionalOffset = peOffset + 24
        guard let optional = source.read(optionalOffset, optionalSize), let magic = optional.u16(0) else { throw ParseError.truncated }
        is64Bit = magic == 0x20B
        let subsystemRaw = optional.u16(68) ?? 0
        switch subsystemRaw {
        case 2: subsystem = .gui
        case 3: subsystem = .console
        default: subsystem = .other(subsystemRaw)
        }
        let directoryCountOffset = is64Bit ? 108 : 92
        let directoryCount = Int(optional.u32(directoryCountOffset) ?? 0)
        func directory(_ index: Int) -> (rva: Int, size: Int)? {
            guard index < directoryCount, let rva = optional.u32(directoryCountOffset + 4 + index * 8),
                  let size = optional.u32(directoryCountOffset + 8 + index * 8), rva != 0, size != 0 else { return nil }
            return (Int(rva), Int(size))
        }

        var sections: [Section] = []
        let tableOffset = optionalOffset + optionalSize
        if let table = source.read(tableOffset, sectionCount * 40) {
            for i in 0..<sectionCount {
                let o = i * 40
                let nameBytes = table.subdata(in: o..<o + 8).prefix { $0 != 0 }
                sections.append(Section(
                    name: String(bytes: nameBytes, encoding: .ascii) ?? "",
                    virtualAddress: Int(table.u32(o + 12) ?? 0),
                    virtualSize: Int(table.u32(o + 8) ?? 0),
                    rawOffset: Int(table.u32(o + 20) ?? 0),
                    rawSize: Int(table.u32(o + 16) ?? 0),
                    characteristics: table.u32(o + 36) ?? 0))
            }
        }
        self.sections = sections
        overlayOffset = min(source.size, sections.map { $0.rawOffset + $0.rawSize }.max() ?? source.size)
        isDotNet = directory(14) != nil
        resourceRoot = directory(2)

        var names = Set<String>()
        // Import descriptors: 20 bytes each, the DLL name's RVA at +12, an all-zero one ends the table.
        if let dir = directory(1) {
            var o = 0
            while o + 20 <= max(dir.size, 20 * 4096), let entry = Self.read(source, sections, rva: dir.rva + o, count: 20),
                  (entry.u32(0) ?? 0) != 0 || (entry.u32(12) ?? 0) != 0 {
                if let nameRVA = entry.u32(12), let name = Self.string(source, sections, rva: Int(nameRVA)) {
                    names.insert(name.lowercased())
                }
                o += 20
            }
        }
        // Delay-load descriptors: 32 bytes each, the DLL name's RVA at +4.
        if let dir = directory(13) {
            var o = 0
            while o + 32 <= dir.size, let entry = Self.read(source, sections, rva: dir.rva + o, count: 32),
                  let nameRVA = entry.u32(4), nameRVA != 0 {
                if let name = Self.string(source, sections, rva: Int(nameRVA)) {
                    names.insert(name.lowercased())
                }
                o += 32
            }
        }
        imports = names.sorted()
        versionStrings = Self.versionStrings(source, sections, resourceRoot)
    }

    // MARK: - Addresses

    static func offset(_ sections: [Section], rva: Int) -> Int? {
        for s in sections where rva >= s.virtualAddress && rva < s.virtualAddress + max(s.virtualSize, s.rawSize) {
            let delta = rva - s.virtualAddress
            return delta < s.rawSize ? s.rawOffset + delta : nil
        }
        return nil
    }

    static func read(_ source: any ByteSource, _ sections: [Section], rva: Int, count: Int) -> Data? {
        offset(sections, rva: rva).flatMap { source.read($0, count) }
    }

    static func string(_ source: any ByteSource, _ sections: [Section], rva: Int) -> String? {
        guard let o = offset(sections, rva: rva) else { return nil }
        return source.read(o, min(256, source.size - o))?.cString(0)
    }

    /// A section marked as code that is both executable and writable: code that
    /// keeps its variables in the pages it runs from. UPX's sections are not
    /// marked as code and do not count.
    public var hasWritableCode: Bool {
        sections.contains { $0.characteristics & 0xA000_0020 == 0xA000_0020 }
    }

    // MARK: - Facts derived from the imports

    /// The graphics APIs the program loads directly.
    public var graphicsAPIs: Set<GraphicsAPI> {
        var apis = Set<GraphicsAPI>()
        for dll in imports {
            switch dll {
            case "d3d8.dll": apis.insert(.direct3D8)
            case "d3d9.dll": apis.insert(.direct3D9)
            case "d3d10.dll", "d3d10_1.dll", "d3d10core.dll": apis.insert(.direct3D10)
            case "d3d11.dll": apis.insert(.direct3D11)
            case "d3d12.dll": apis.insert(.direct3D12)
            case "vulkan-1.dll": apis.insert(.vulkan)
            case "opengl32.dll": apis.insert(.openGL)
            case "ddraw.dll": apis.insert(.directDraw)
            default: break
            }
        }
        return apis
    }
}

public enum GraphicsAPI: String, Sendable, Codable, CaseIterable, Hashable {
    case directDraw, direct3D8, direct3D9, direct3D10, direct3D11, direct3D12, vulkan, openGL
}
