//
//  ZipWriter.swift
//  catalogue-it
//

import Foundation
import zlib

// MARK: - Zip Writer

/// Writes a zip to disk an entry at a time, every entry stored uncompressed: what it holds is
/// photos, which deflate can't shrink, and a small JSON file. Zip64 records are added only when
/// a size, offset or entry count outgrows the classic format. `ZipArchive` reads the result.
nonisolated final class ZipWriter {

    private struct Entry {
        let name: Data
        let crc: UInt32
        let size: UInt64
        let offset: UInt64
    }

    private static let sentinel: UInt64 = 0xFFFF_FFFF
    /// Bit 11: names are UTF-8.
    private static let utf8Flag: UInt16 = 0x0800
    private static let chunkSize = 1024 * 1024

    /// Sizes and offsets from here on need Zip64 records. Lowered only by tests.
    private let classicLimit: UInt64
    private let handle: FileHandle
    private let dosTime: UInt16
    private let dosDate: UInt16
    private var offset: UInt64 = 0
    private var entries: [Entry] = []
    private var isFinished = false

    /// Creates the file, replacing any already at `url`. Entries are stamped with `modified`.
    init(url: URL, modified: Date = .now, classicLimit: UInt64 = 0xFFFF_FFFF) throws {
        self.classicLimit = classicLimit
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        (dosDate, dosTime) = Self.dosStamp(modified)
    }

    deinit {
        try? handle.close()
    }

    func add(_ path: String, data: Data) throws {
        let crc = data.withUnsafeBytes { Self.crc32(0, $0) }
        try writeLocalHeader(path, crc: crc, size: UInt64(data.count))
        try write(data)
    }

    /// Read twice in chunks, once for the checksum the header needs and once to copy, so the
    /// file is never held whole.
    func add(_ path: String, contentsOf url: URL) throws {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        var crc: UInt32 = 0
        var size: UInt64 = 0
        while let chunk = try source.read(upToCount: Self.chunkSize), !chunk.isEmpty {
            crc = chunk.withUnsafeBytes { Self.crc32(crc, $0) }
            size += UInt64(chunk.count)
        }
        try writeLocalHeader(path, crc: crc, size: size)
        try source.seek(toOffset: 0)
        while let chunk = try source.read(upToCount: Self.chunkSize), !chunk.isEmpty {
            try write(chunk)
        }
    }

    /// Writes the central directory. The archive is unreadable until this is called.
    func finish() throws {
        guard !isFinished else { return }
        isFinished = true

        let directoryOffset = offset
        for entry in entries {
            try writeCentralHeader(entry)
        }
        let directorySize = offset - directoryOffset
        let count = UInt64(entries.count)

        let needsZip64 = count >= min(0xFFFF, classicLimit) || directoryOffset >= classicLimit || directorySize >= classicLimit
        if needsZip64 {
            let recordOffset = offset
            var record = Data()
            record.append(le32: 0x0606_4B50)
            record.append(le64: 44)
            record.append(le16: 45)
            record.append(le16: 45)
            record.append(le32: 0)
            record.append(le32: 0)
            record.append(le64: count)
            record.append(le64: count)
            record.append(le64: directorySize)
            record.append(le64: directoryOffset)
            record.append(le32: 0x0706_4B50)
            record.append(le32: 0)
            record.append(le64: recordOffset)
            record.append(le32: 1)
            try write(record)
        }

        var end = Data()
        end.append(le32: 0x0605_4B50)
        end.append(le16: 0)
        end.append(le16: 0)
        end.append(le16: needsZip64 ? 0xFFFF : UInt16(count))
        end.append(le16: needsZip64 ? 0xFFFF : UInt16(count))
        end.append(le32: needsZip64 ? UInt32(Self.sentinel) : UInt32(directorySize))
        end.append(le32: needsZip64 ? UInt32(Self.sentinel) : UInt32(directoryOffset))
        end.append(le16: 0)
        try write(end)
        try handle.close()
    }

    // MARK: Records

    private func writeLocalHeader(_ path: String, crc: UInt32, size: UInt64) throws {
        precondition(!isFinished)
        let name = Data(path.utf8)
        let isLarge = size >= classicLimit
        entries.append(Entry(name: name, crc: crc, size: size, offset: offset))

        var header = Data()
        header.append(le32: 0x0403_4B50)
        header.append(le16: isLarge ? 45 : 20)
        header.append(le16: Self.utf8Flag)
        header.append(le16: 0)
        header.append(le16: dosTime)
        header.append(le16: dosDate)
        header.append(le32: crc)
        header.append(le32: isLarge ? UInt32(Self.sentinel) : UInt32(size))
        header.append(le32: isLarge ? UInt32(Self.sentinel) : UInt32(size))
        header.append(le16: UInt16(name.count))
        header.append(le16: isLarge ? 20 : 0)
        header.append(name)
        if isLarge {
            header.append(le16: 0x0001)
            header.append(le16: 16)
            header.append(le64: size)
            header.append(le64: size)
        }
        try write(header)
    }

    private func writeCentralHeader(_ entry: Entry) throws {
        let largeSize = entry.size >= classicLimit
        let largeOffset = entry.offset >= classicLimit
        // Only the overflowing fields go in the Zip64 extra, in this fixed order.
        var extra = Data()
        if largeSize {
            extra.append(le64: entry.size)
            extra.append(le64: entry.size)
        }
        if largeOffset {
            extra.append(le64: entry.offset)
        }
        let usesZip64 = !extra.isEmpty

        var header = Data()
        header.append(le32: 0x0201_4B50)
        header.append(le16: usesZip64 ? 45 : 20)
        header.append(le16: usesZip64 ? 45 : 20)
        header.append(le16: Self.utf8Flag)
        header.append(le16: 0)
        header.append(le16: dosTime)
        header.append(le16: dosDate)
        header.append(le32: entry.crc)
        header.append(le32: largeSize ? UInt32(Self.sentinel) : UInt32(entry.size))
        header.append(le32: largeSize ? UInt32(Self.sentinel) : UInt32(entry.size))
        header.append(le16: UInt16(entry.name.count))
        header.append(le16: usesZip64 ? UInt16(4 + extra.count) : 0)
        header.append(le16: 0)
        header.append(le16: 0)
        header.append(le16: 0)
        header.append(le32: 0)
        header.append(le32: largeOffset ? UInt32(Self.sentinel) : UInt32(entry.offset))
        header.append(entry.name)
        if usesZip64 {
            header.append(le16: 0x0001)
            header.append(le16: UInt16(extra.count))
            header.append(extra)
        }
        try write(header)
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    // MARK: Helpers

    static func crc32(_ running: UInt32, _ bytes: UnsafeRawBufferPointer) -> UInt32 {
        guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return running }
        return UInt32(zlib.crc32(uLong(running), base, uInt(bytes.count)))
    }

    /// Local time, as zip tools show it; years before 1980 can't be expressed.
    static func dosStamp(_ date: Date, calendar: Calendar = .current) -> (date: UInt16, time: UInt16) {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max((c.year ?? 1980) - 1980, 0)
        let dosDate = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        let dosTime = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        return (dosDate, dosTime)
    }
}

// MARK: - Little-Endian Writes

extension Data {
    nonisolated mutating func append(le16 value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    nonisolated mutating func append(le32 value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    nonisolated mutating func append(le64 value: UInt64) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
