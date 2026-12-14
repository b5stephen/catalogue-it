//
//  ZipArchive.swift
//  catalogue-it
//

import Compression
import Foundation

// MARK: - Zip Archive

/// Reads entries of a zip archive held as `Data` (memory-mapped for a large file): stored or
/// deflated, Zip64 or not, no encryption. That covers every Office Open XML file and what
/// `ZipWriter` writes. Foundation has no public zip reader.
nonisolated struct ZipArchive {

    enum ReadError: Error {
        case notAZip
        case damaged
        case unsupported
    }

    private struct Entry {
        let method: UInt16
        let flags: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    /// Guards against a small file that inflates to gigabytes.
    static let maximumEntrySize = 256 * 1024 * 1024

    private let data: Data
    private let entries: [String: Entry]

    var paths: Set<String> { Set(entries.keys) }

    static func isZip(_ data: Data) -> Bool {
        data.starts(with: [0x50, 0x4B, 0x03, 0x04])
    }

    init(_ data: Data) throws {
        // Index from zero: a Data slice keeps its parent's indices. Only a slice is copied, so
        // a mapped file stays mapped.
        let data = data.startIndex == 0 ? data : Data(data)
        guard Self.isZip(data) else { throw ReadError.notAZip }
        self.data = data

        // The end-of-central-directory record is last, followed by a comment of up to 64 KB.
        let earliest = max(0, data.count - 22 - 0xFFFF)
        guard var end = data.count >= 22 ? data.count - 22 : nil else { throw ReadError.damaged }
        while data.uint32(at: end) != 0x0605_4B50 {
            guard end > earliest else { throw ReadError.damaged }
            end -= 1
        }
        var count = Int(data.uint16(at: end + 10))
        var directoryOffset = Int(data.uint32(at: end + 16))
        if count == 0xFFFF || directoryOffset == 0xFFFF_FFFF {
            // The Zip64 locator sits just before the classic record and points at the Zip64 one.
            let locator = end - 20
            guard locator >= 0, data.uint32(at: locator) == 0x0706_4B50 else { throw ReadError.damaged }
            let record = Int(data.uint64(at: locator + 8))
            guard record >= 0, record + 56 <= data.count, data.uint32(at: record) == 0x0606_4B50 else {
                throw ReadError.damaged
            }
            count = Int(data.uint64(at: record + 32))
            directoryOffset = Int(data.uint64(at: record + 48))
        }

        var entries: [String: Entry] = [:]
        var offset = directoryOffset
        for _ in 0..<count {
            guard offset >= 0, offset + 46 <= data.count, data.uint32(at: offset) == 0x0201_4B50 else { throw ReadError.damaged }
            let nameLength = Int(data.uint16(at: offset + 28))
            let extraLength = Int(data.uint16(at: offset + 30))
            let commentLength = Int(data.uint16(at: offset + 32))
            guard offset + 46 + nameLength + extraLength <= data.count else { throw ReadError.damaged }
            let name = String(decoding: data[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
            var compressedSize = UInt64(data.uint32(at: offset + 20))
            var uncompressedSize = UInt64(data.uint32(at: offset + 24))
            var localHeaderOffset = UInt64(data.uint32(at: offset + 42))
            Self.applyZip64(
                in: data[(offset + 46 + nameLength)..<(offset + 46 + nameLength + extraLength)],
                uncompressedSize: &uncompressedSize, compressedSize: &compressedSize, offset: &localHeaderOffset)
            guard compressedSize < UInt64(Int.max), uncompressedSize < UInt64(Int.max), localHeaderOffset < UInt64(Int.max) else {
                throw ReadError.damaged
            }
            entries[name] = Entry(
                method: data.uint16(at: offset + 10),
                flags: data.uint16(at: offset + 8),
                compressedSize: Int(compressedSize),
                uncompressedSize: Int(uncompressedSize),
                localHeaderOffset: Int(localHeaderOffset))
            offset += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
    }

    /// The entry's contents, or nil when the archive has no such path. A leading `/` is ignored.
    func contents(of path: String) throws -> Data? {
        let key = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let entry = entries[key] else { return nil }
        guard entry.flags & 0x1 == 0 else { throw ReadError.unsupported }
        guard entry.uncompressedSize <= Self.maximumEntrySize else { throw ReadError.unsupported }

        // Sizes come from the central directory: the local header's may be zero when a data
        // descriptor follows the entry.
        let header = entry.localHeaderOffset
        guard header + 30 <= data.count, data.uint32(at: header) == 0x0403_4B50 else { throw ReadError.damaged }
        let start = header + 30 + Int(data.uint16(at: header + 26)) + Int(data.uint16(at: header + 28))
        guard start + entry.compressedSize <= data.count else { throw ReadError.damaged }
        let compressed = data[start..<(start + entry.compressedSize)]

        switch entry.method {
        case 0:
            return Data(compressed)
        case 8:
            return try Self.inflate(compressed, size: entry.uncompressedSize)
        default:
            throw ReadError.unsupported
        }
    }

    /// A Zip64 extra field holds only the values its central header marks as `0xFFFFFFFF`, in
    /// this fixed order.
    private static func applyZip64(
        in extra: Data, uncompressedSize: inout UInt64, compressedSize: inout UInt64, offset: inout UInt64
    ) {
        var cursor = extra.startIndex
        while cursor + 4 <= extra.endIndex {
            let id = extra.uint16(at: cursor)
            let length = Int(extra.uint16(at: cursor + 2))
            var field = cursor + 4
            let fieldEnd = min(field + length, extra.endIndex)
            if id == 0x0001 {
                if uncompressedSize == 0xFFFF_FFFF, field + 8 <= fieldEnd {
                    uncompressedSize = extra.uint64(at: field)
                    field += 8
                }
                if compressedSize == 0xFFFF_FFFF, field + 8 <= fieldEnd {
                    compressedSize = extra.uint64(at: field)
                    field += 8
                }
                if offset == 0xFFFF_FFFF, field + 8 <= fieldEnd {
                    offset = extra.uint64(at: field)
                }
                return
            }
            cursor = fieldEnd
        }
    }

    /// `COMPRESSION_ZLIB` is raw DEFLATE (RFC 1951), which is what zip stores.
    private static func inflate(_ compressed: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        guard !compressed.isEmpty else { throw ReadError.damaged }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { source in
                compression_decode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress!, size,
                    source.bindMemory(to: UInt8.self).baseAddress!, compressed.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ReadError.damaged }
        return output
    }
}

// MARK: - Little-Endian Reads

extension Data {
    nonisolated func uint16(at offset: Int) -> UInt16 {
        guard offset >= startIndex, offset + 2 <= endIndex else { return 0 }
        return UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    nonisolated func uint32(at offset: Int) -> UInt32 {
        guard offset >= startIndex, offset + 4 <= endIndex else { return 0 }
        return UInt32(self[offset]) | UInt32(self[offset + 1]) << 8 | UInt32(self[offset + 2]) << 16 | UInt32(self[offset + 3]) << 24
    }

    nonisolated func uint64(at offset: Int) -> UInt64 {
        guard offset >= startIndex, offset + 8 <= endIndex else { return 0 }
        return UInt64(uint32(at: offset)) | UInt64(uint32(at: offset + 4)) << 32
    }
}
