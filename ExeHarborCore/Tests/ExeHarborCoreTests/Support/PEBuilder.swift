import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Builds small, valid PE files for the tests: one section holding the
/// import tables and the resource tree, so no third-party binary is needed.
struct PEBuilder {
    var machine: UInt16 = 0x8664
    var is64Bit = true
    var subsystem: UInt16 = 2
    var imports: [String] = []
    var delayImports: [String] = []
    var isDotNet = false
    var versionStrings: [String: String] = [:]
    var iconPNG: Data?
    var overlay = Data()
    /// Strings typed binary with their length in bytes, as WiX writes them.
    var binaryVersionStrings = false
    /// The section's flags (IMAGE_SCN_*); 0x60000020 is code, executable and readable.
    var sectionCharacteristics: UInt32 = 0

    static let sectionRVA = 0x1000, sectionOffset = 0x200

    func build() -> Data {
        var section = Data()
        func rva(_ offset: Int) -> UInt32 { UInt32(Self.sectionRVA + offset) }
        func align(_ n: Int) { while section.count % n != 0 { section.append(0) } }
        func append32(_ v: UInt32, to data: inout Data) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ v: UInt16, to data: inout Data) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

        var directories = [(UInt32, UInt32)](repeating: (0, 0), count: 16)

        // Imports: names first, then the descriptor table.
        var nameOffsets: [Int] = []
        for name in imports {
            nameOffsets.append(section.count)
            section.append(contentsOf: Array(name.utf8) + [0])
        }
        align(4)
        let importTable = section.count
        for offset in nameOffsets {
            var d = Data(count: 20)
            d.replaceSubrange(0..<4, with: withUnsafeBytes(of: UInt32(1).littleEndian, Array.init))   // OriginalFirstThunk, not 0
            d.replaceSubrange(12..<16, with: withUnsafeBytes(of: rva(offset).littleEndian, Array.init))
            section.append(d)
        }
        section.append(Data(count: 20))
        if !imports.isEmpty { directories[1] = (rva(importTable), UInt32((imports.count + 1) * 20)) }

        var delayNames: [Int] = []
        for name in delayImports {
            delayNames.append(section.count)
            section.append(contentsOf: Array(name.utf8) + [0])
        }
        align(4)
        let delayTable = section.count
        for offset in delayNames {
            var d = Data(count: 32)
            d.replaceSubrange(4..<8, with: withUnsafeBytes(of: rva(offset).littleEndian, Array.init))
            section.append(d)
        }
        section.append(Data(count: 32))
        if !delayImports.isEmpty { directories[13] = (rva(delayTable), UInt32((delayImports.count + 1) * 32)) }
        if isDotNet { directories[14] = (rva(0), 72) }

        // Resources.
        var leaves: [(type: UInt32, data: Data)] = []
        if !versionStrings.isEmpty { leaves.append((16, Self.versionBlob(versionStrings, binary: binaryVersionStrings))) }
        if let iconPNG {
            leaves.append((3, iconPNG))
            var group = Data()
            append16(0, to: &group); append16(1, to: &group); append16(1, to: &group)
            group.append(contentsOf: [32, 32, 0, 0])
            append16(1, to: &group); append16(32, to: &group)
            append32(UInt32(iconPNG.count), to: &group); append16(1, to: &group)
            leaves.append((14, group))
        }
        if !leaves.isEmpty {
            align(4)
            let root = section.count
            // Root (16) + type entries, then per type: name dir (16 + 8), language dir (16 + 8), data entry (16).
            let typeCount = leaves.count
            let rootSize = 16 + typeCount * 8
            let perType = 24 + 24 + 16
            var tree = Data(count: rootSize + typeCount * perType)
            func put32(_ v: UInt32, _ o: Int) { tree.replaceSubrange(o..<o + 4, with: withUnsafeBytes(of: v.littleEndian, Array.init)) }
            func put16(_ v: UInt16, _ o: Int) { tree.replaceSubrange(o..<o + 2, with: withUnsafeBytes(of: v.littleEndian, Array.init)) }
            put16(UInt16(typeCount), 14)
            var dataOffsets: [Int] = []
            for (i, leaf) in leaves.enumerated() {
                let typeDir = rootSize + i * perType
                put32(leaf.type, 16 + i * 8)
                put32(0x8000_0000 | UInt32(typeDir), 20 + i * 8)
                put16(1, typeDir + 14)
                put32(1, typeDir + 16)
                put32(0x8000_0000 | UInt32(typeDir + 24), typeDir + 20)
                put16(1, typeDir + 24 + 14)
                put32(1033, typeDir + 24 + 16)
                put32(UInt32(typeDir + 48), typeDir + 24 + 20)
                dataOffsets.append(typeDir + 48)
            }
            section.append(tree)
            for (i, leaf) in leaves.enumerated() {
                align(4)
                let at = section.count
                section.append(leaf.data)
                let entry = root + dataOffsets[i]
                section.replaceSubrange(entry..<entry + 4, with: withUnsafeBytes(of: rva(at).littleEndian, Array.init))
                section.replaceSubrange(entry + 4..<entry + 8, with: withUnsafeBytes(of: UInt32(leaf.data.count).littleEndian, Array.init))
            }
            directories[2] = (rva(root), UInt32(section.count - root))
        }
        align(0x200)

        var file = Data(count: 0x40)
        file[0] = 0x4D; file[1] = 0x5A
        file.replaceSubrange(0x3C..<0x40, with: withUnsafeBytes(of: UInt32(0x40).littleEndian, Array.init))
        file.append(contentsOf: Array("PE".utf8) + [0, 0])
        let optionalSize = is64Bit ? 240 : 224
        append16(machine, to: &file); append16(1, to: &file); append32(0, to: &file); append32(0, to: &file); append32(0, to: &file)
        append16(UInt16(optionalSize), to: &file); append16(0x22, to: &file)
        var optional = Data(count: optionalSize)
        optional.replaceSubrange(0..<2, with: withUnsafeBytes(of: UInt16(is64Bit ? 0x20B : 0x10B).littleEndian, Array.init))
        optional.replaceSubrange(68..<70, with: withUnsafeBytes(of: subsystem.littleEndian, Array.init))
        let countOffset = is64Bit ? 108 : 92
        optional.replaceSubrange(countOffset..<countOffset + 4, with: withUnsafeBytes(of: UInt32(16).littleEndian, Array.init))
        for (i, dir) in directories.enumerated() {
            let o = countOffset + 4 + i * 8
            optional.replaceSubrange(o..<o + 4, with: withUnsafeBytes(of: dir.0.littleEndian, Array.init))
            optional.replaceSubrange(o + 4..<o + 8, with: withUnsafeBytes(of: dir.1.littleEndian, Array.init))
        }
        file.append(optional)
        var header = Data(count: 40)
        header.replaceSubrange(0..<6, with: Array(".rdata".utf8))
        header.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(section.count).littleEndian, Array.init))
        header.replaceSubrange(12..<16, with: withUnsafeBytes(of: UInt32(Self.sectionRVA).littleEndian, Array.init))
        header.replaceSubrange(16..<20, with: withUnsafeBytes(of: UInt32(section.count).littleEndian, Array.init))
        header.replaceSubrange(20..<24, with: withUnsafeBytes(of: UInt32(Self.sectionOffset).littleEndian, Array.init))
        header.replaceSubrange(36..<40, with: withUnsafeBytes(of: sectionCharacteristics.littleEndian, Array.init))
        file.append(header)
        while file.count < Self.sectionOffset { file.append(0) }
        file.append(section)
        file.append(overlay)
        return file
    }

    /// VS_VERSIONINFO with a fixed-info value and one string table.
    static func versionBlob(_ strings: [String: String], binary: Bool = false) -> Data {
        func block(_ key: String, type: UInt16, value: Data?, valueLength: Int, children: [Data]) -> Data {
            var d = Data(count: 6)
            d.append(contentsOf: key.utf16.flatMap { withUnsafeBytes(of: $0.littleEndian, Array.init) } + [0, 0])
            while d.count % 4 != 0 { d.append(0) }
            if let value { d.append(value) }
            for child in children {
                while d.count % 4 != 0 { d.append(0) }
                d.append(child)
            }
            d.replaceSubrange(0..<2, with: withUnsafeBytes(of: UInt16(d.count).littleEndian, Array.init))
            d.replaceSubrange(2..<4, with: withUnsafeBytes(of: UInt16(valueLength).littleEndian, Array.init))
            d.replaceSubrange(4..<6, with: withUnsafeBytes(of: type.littleEndian, Array.init))
            return d
        }
        let entries = strings.keys.sorted().map { key -> Data in
            let units = Array(strings[key]!.utf16) + [0]
            return block(key, type: binary ? 0 : 1, value: Data(units.flatMap { withUnsafeBytes(of: $0.littleEndian, Array.init) }),
                         valueLength: binary ? units.count * 2 : units.count, children: [])
        }
        let table = block("040904b0", type: 1, value: nil, valueLength: 0, children: entries)
        let fileInfo = block("StringFileInfo", type: 1, value: nil, valueLength: 0, children: [table])
        var fixed = Data(count: 52)
        fixed.replaceSubrange(0..<4, with: withUnsafeBytes(of: UInt32(0xFEEF04BD).littleEndian, Array.init))
        return block("VS_VERSION_INFO", type: 0, value: fixed, valueLength: 52, children: [fileInfo])
    }

    /// A 32×32 red PNG, the kind of image an icon resource can hold.
    static func redPNG() -> Data {
        let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}

/// Real installers and programs kept in a local test folder (`~/ExeHarborLab`, or the folder in
/// `EXEHARBOR_LAB`), downloaded from their publishers and never committed. Tests that read them
/// are skipped where the folder does not exist.
enum Lab {
    static let root = ProcessInfo.processInfo.environment["EXEHARBOR_LAB"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ExeHarborLab")
    static var isPresent: Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent("downloads").path) }
    static func file(_ path: String) -> URL { root.appendingPathComponent(path) }
}
