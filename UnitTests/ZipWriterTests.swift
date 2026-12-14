//
//  ZipWriterTests.swift
//  UnitTests
//

import Foundation
import Testing
@testable import catalogue_it

// MARK: - Zip Writer Tests

/// What `ZipWriter` writes, read back with `ZipArchive`.
struct ZipWriterTests {

    private func withArchive(
        classicLimit: UInt64 = 0xFFFF_FFFF,
        _ build: (ZipWriter, URL) throws -> Void
    ) throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "test.zip")
        let writer = try ZipWriter(url: url, modified: Date(timeIntervalSince1970: 1_700_000_000), classicLimit: classicLimit)
        try build(writer, directory)
        try writer.finish()
        return try Data(contentsOf: url)
    }

    @Test("Entries from memory and from a file read back byte for byte")
    func roundTrip() throws {
        let photo = Data((0..<5000).map { UInt8($0 % 251) })
        let json = Data(#"{"version":3}"#.utf8)
        let data = try withArchive { writer, directory in
            try writer.add("photos/1.heic", data: photo)
            let source = directory.appending(path: "source.json")
            try json.write(to: source)
            try writer.add("catalogue.json", contentsOf: source)
        }

        let archive = try ZipArchive(data)
        #expect(archive.paths == ["photos/1.heic", "catalogue.json"])
        #expect(try archive.contents(of: "photos/1.heic") == photo)
        #expect(try archive.contents(of: "catalogue.json") == json)
    }

    @Test("Names keep accents and spaces")
    func utf8Names() throws {
        let data = try withArchive { writer, _ in
            try writer.add("Café Racer 1.jpg", data: Data([1, 2, 3]))
        }
        #expect(try ZipArchive(data).contents(of: "Café Racer 1.jpg") == Data([1, 2, 3]))
    }

    @Test("An empty entry reads back empty")
    func emptyEntry() throws {
        let data = try withArchive { writer, _ in try writer.add("empty.txt", data: Data()) }
        #expect(try ZipArchive(data).contents(of: "empty.txt") == Data())
    }

    @Test("Past the classic limits, Zip64 records carry sizes, offsets and the directory")
    func zip64() throws {
        let first = Data(repeating: 7, count: 300)
        let second = Data(repeating: 9, count: 50)
        // With the limit at 100 bytes the first entry's size, the second's offset and the
        // directory's position all overflow.
        let data = try withArchive(classicLimit: 100) { writer, _ in
            try writer.add("big.bin", data: first)
            try writer.add("small.bin", data: second)
        }

        let archive = try ZipArchive(data)
        #expect(try archive.contents(of: "big.bin") == first)
        #expect(try archive.contents(of: "small.bin") == second)
    }

    @Test("The checksum matches zip's CRC-32")
    func checksum() {
        let value = Data("hello".utf8).withUnsafeBytes { ZipWriter.crc32(0, $0) }
        #expect(value == 0x3610_A686)
    }

    @Test("A Data slice is read from its own start")
    func readsSlice() throws {
        let data = try withArchive { writer, _ in try writer.add("a.txt", data: Data("a".utf8)) }
        let padded = Data([0, 0, 0]) + data
        let slice = padded[3...]
        #expect(try ZipArchive(slice).contents(of: "a.txt") == Data("a".utf8))
    }
}
