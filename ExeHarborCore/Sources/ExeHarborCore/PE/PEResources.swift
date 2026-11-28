import Foundation

/// The resource tree: type, then name or id, then language, each level an
/// `IMAGE_RESOURCE_DIRECTORY` of 16 bytes followed by 8-byte entries.
extension PEFile {
    static let typeIcon = 3, typeGroupIcon = 14, typeVersion = 16

    struct ResourceEntry {
        let id: UInt32?          // nil for a named entry
        let data: Data
    }

    /// Every resource of a type, first language of each.
    static func resources(_ source: any ByteSource, _ sections: [Section], _ root: (rva: Int, size: Int)?, type: Int) -> [ResourceEntry] {
        guard let root else { return [] }
        func entries(at dirOffset: Int) -> [(id: UInt32?, offset: Int, isDirectory: Bool)] {
            guard let header = read(source, sections, rva: root.rva + dirOffset, count: 16),
                  let named = header.u16(12), let ids = header.u16(14) else { return [] }
            let count = min(Int(named) + Int(ids), 4096)
            guard let table = read(source, sections, rva: root.rva + dirOffset + 16, count: count * 8) else { return [] }
            return (0..<count).compactMap { i in
                guard let name = table.u32(i * 8), let target = table.u32(i * 8 + 4) else { return nil }
                return (name & 0x8000_0000 != 0 ? nil : name, Int(target & 0x7FFF_FFFF), target & 0x8000_0000 != 0)
            }
        }
        guard let typeDir = entries(at: 0).first(where: { $0.id == UInt32(type) && $0.isDirectory }) else { return [] }
        var result: [ResourceEntry] = []
        for item in entries(at: typeDir.offset) where item.isDirectory {
            guard let language = entries(at: item.offset).first(where: { !$0.isDirectory }),
                  let leaf = read(source, sections, rva: root.rva + language.offset, count: 16),
                  let dataRVA = leaf.u32(0), let size = leaf.u32(4), size > 0, size < 64 << 20,
                  let data = read(source, sections, rva: Int(dataRVA), count: Int(size)) else { continue }
            result.append(ResourceEntry(id: item.id, data: data))
        }
        return result
    }

    // MARK: - Version information

    static func versionStrings(_ source: any ByteSource, _ sections: [Section], _ root: (rva: Int, size: Int)?) -> [String: String] {
        guard let blob = resources(source, sections, root, type: typeVersion).first?.data else { return [:] }
        var strings: [String: String] = [:]
        VersionBlock.walk(blob, range: 0..<blob.count) { key, value in
            if strings[key] == nil, !value.isEmpty { strings[key] = value }
        }
        return strings
    }

    // MARK: - Icon

    /// The program's largest icon as the bytes of an `.ico` file, which
    /// ImageIO and NSImage read. Nil when it has none.
    public func iconData() -> Data? {
        let groups = Self.resources(source, sections, resourceRoot, type: Self.typeGroupIcon)
        guard let group = groups.first?.data, let count = group.u16(4).map(Int.init), count > 0 else { return nil }
        let images = Dictionary(Self.resources(source, sections, resourceRoot, type: Self.typeIcon)
            .compactMap { entry in entry.id.map { ($0, entry.data) } }, uniquingKeysWith: { first, _ in first })
        // GRPICONDIRENTRY, 14 bytes: width, height (0 means 256), colours, reserved,
        // planes, bit count, size, then the RT_ICON id.
        var best: (score: Int, entry: Data, image: Data)?
        for i in 0..<count {
            let o = 6 + i * 14
            guard o + 14 <= group.count, let id = group.u16(o + 12), let image = images[UInt32(id)] else { continue }
            let width = Int(group.u8(o) ?? 0) == 0 ? 256 : Int(group.u8(o) ?? 0)
            let bits = Int(group.u16(o + 6) ?? 0)
            let score = width * 64 + bits
            if score > best?.score ?? -1 {
                best = (score, group.subdata(in: o..<o + 12), image)
            }
        }
        guard let best else { return nil }
        // ICONDIR (6 bytes) + one ICONDIRENTRY (16 bytes) + the image.
        var ico = Data([0, 0, 1, 0, 1, 0])
        var entry = best.entry
        entry.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(best.image.count).littleEndian, Array.init))
        ico.append(entry)
        ico.append(contentsOf: withUnsafeBytes(of: UInt32(22).littleEndian, Array.init))
        ico.append(best.image)
        return ico
    }
}

/// `VS_VERSIONINFO` and its children share one layout: length, value length,
/// type, a UTF-16 key, padding to 4 bytes, the value, padding, then children.
/// The strings are at depth 3 (VS_VERSIONINFO › StringFileInfo › table ›
/// string). Some resource compilers (WiX among them, which builds the Visual
/// C++ Redistributable) mark them binary and count their length in bytes.
enum VersionBlock {
    static func walk(_ data: Data, range: Range<Int>, depth: Int = 0, visit: (String, String) -> Void) {
        var o = range.lowerBound
        while o + 6 <= range.upperBound {
            guard let length = data.u16(o).map(Int.init), length >= 6, o + length <= range.upperBound,
                  let valueLength = data.u16(o + 2).map(Int.init), let type = data.u16(o + 4) else { return }
            var keyEnd = o + 6
            var key = [UInt16]()
            while keyEnd + 1 < o + length, let ch = data.u16(keyEnd), ch != 0 { key.append(ch); keyEnd += 2 }
            keyEnd += 2
            let keyString = String(utf16CodeUnits: key, count: key.count)
            let valueStart = align4(keyEnd)
            // Text values count UTF-16 units; binary values (the fixed info) count bytes.
            let valueBytes = type == 1 ? valueLength * 2 : valueLength
            if depth == 3, valueLength > 0, valueStart + valueBytes <= o + length {
                var units = [UInt16]()
                var i = valueStart
                while i + 1 < valueStart + valueBytes, let ch = data.u16(i), ch != 0 { units.append(ch); i += 2 }
                visit(keyString, String(utf16CodeUnits: units, count: units.count).trimmingCharacters(in: .whitespaces))
            }
            let childrenStart = align4(valueStart + valueBytes)
            if childrenStart < o + length, keyString != "VarFileInfo" {
                walk(data, range: childrenStart..<(o + length), depth: depth + 1, visit: visit)
            }
            o = align4(o + length)
        }
    }

    static func align4(_ value: Int) -> Int { (value + 3) & ~3 }
}
