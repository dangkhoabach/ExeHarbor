import Foundation

/// Random access to the bytes of a file without loading all of it: an
/// installer can be hundreds of megabytes and only its headers, resources and
/// the start of its overlay are read.
public protocol ByteSource: Sendable {
    var size: Int { get }
    /// `count` bytes at `offset`, or nil when that range is not all in the file.
    func read(_ offset: Int, _ count: Int) -> Data?
}

public struct DataSource: ByteSource {
    let data: Data

    public init(_ data: Data) { self.data = Data(data) }

    public var size: Int { data.count }

    public func read(_ offset: Int, _ count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset <= data.count, count <= data.count - offset else { return nil }
        return data.subdata(in: offset..<offset + count)
    }
}

public final class FileSource: ByteSource, @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    public let size: Int

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = Int(try handle.seekToEnd())
    }

    deinit { try? handle.close() }

    public func read(_ offset: Int, _ count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else { return nil }
        lock.lock(); defer { lock.unlock() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: count) ?? Data()
            return data.count == count ? data : nil
        } catch {
            return nil
        }
    }
}

extension Data {
    /// Little-endian integers at a byte offset from the start, nil past the end.
    func u8(_ o: Int) -> UInt8? { o >= 0 && o < count ? self[startIndex + o] : nil }

    func u16(_ o: Int) -> UInt16? {
        guard let a = u8(o), let b = u8(o + 1) else { return nil }
        return UInt16(a) | UInt16(b) << 8
    }

    func u32(_ o: Int) -> UInt32? {
        guard let a = u16(o), let b = u16(o + 2) else { return nil }
        return UInt32(a) | UInt32(b) << 16
    }

    /// A NUL-terminated ASCII string starting at `o`.
    func cString(_ o: Int, max: Int = 256) -> String? {
        guard o >= 0, o < count else { return nil }
        var bytes: [UInt8] = []
        var i = o
        while i < count, bytes.count < max, let b = u8(i), b != 0 {
            bytes.append(b); i += 1
        }
        return String(bytes: bytes, encoding: .ascii)
    }
}
