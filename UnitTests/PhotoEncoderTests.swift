//
//  PhotoEncoderTests.swift
//  UnitTests
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import catalogue_it

struct PhotoEncoderTests {

    // MARK: - Fixtures

    /// A gradient, so the encoders have detail to work on.
    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let colors = [CGColor(red: 1, green: 0.2, blue: 0, alpha: 1), CGColor(red: 0, green: 0.3, blue: 1, alpha: 1)]
        let gradient = try #require(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        return try #require(context.makeImage())
    }

    private func encode(_ image: CGImage, as type: UTType, properties: [CFString: Any] = [:]) throws -> Data {
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func jpeg(width: Int, height: Int, properties: [CFString: Any] = [:]) throws -> Data {
        try encode(makeImage(width: width, height: height), as: .jpeg, properties: properties)
    }

    private let location: [CFString: Any] = [kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W",
    ]]

    private struct Info {
        let width: Int
        let height: Int
        let type: String?
        let orientation: Int
        let hasLocation: Bool
    }

    private func info(_ data: Data) throws -> Info {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return Info(
            width: try #require(properties[kCGImagePropertyPixelWidth] as? Int),
            height: try #require(properties[kCGImagePropertyPixelHeight] as? Int),
            type: CGImageSourceGetType(source) as String?,
            orientation: properties[kCGImagePropertyOrientation] as? Int ?? 1,
            hasLocation: properties[kCGImagePropertyGPSDictionary] != nil
        )
    }

    // MARK: - Size

    @Test("Each level reduces the long side to its limit", arguments: [(PhotoQuality.standard, 2048), (.high, 3000)])
    func reducesToLimit(quality: PhotoQuality, longSide: Int) throws {
        let photo = try #require(PhotoEncoder.encode(try jpeg(width: 4000, height: 3000), quality: quality))
        let result = try info(photo.data)
        #expect(result.width == longSide)
        #expect(result.height == longSide * 3 / 4)
        #expect(result.type == PhotoEncoder.outputType.identifier)
    }

    @Test("A photo under the limit is never upscaled")
    func neverUpscales() throws {
        let photo = try #require(PhotoEncoder.encode(try jpeg(width: 800, height: 600), quality: .high))
        let result = try info(photo.data)
        #expect(result.width == 800)
        #expect(result.height == 600)
    }

    // MARK: - Metadata

    @Test("Orientation is baked into the pixels")
    func bakesOrientation() throws {
        // 6: the stored pixels are shown rotated 90° clockwise.
        let source = try jpeg(width: 400, height: 200, properties: [kCGImagePropertyOrientation: 6])
        let result = try info(try #require(PhotoEncoder.encode(source, quality: .standard)).data)
        #expect(result.width == 200)
        #expect(result.height == 400)
        #expect(result.orientation == 1)
    }

    @Test("Location never reaches the catalogue", arguments: PhotoQuality.allCases)
    func dropsLocation(quality: PhotoQuality) throws {
        let source = try jpeg(width: 400, height: 300, properties: location)
        #expect(try info(source).hasLocation)
        let result = try info(try #require(PhotoEncoder.encode(source, quality: quality)).data)
        #expect(!result.hasLocation)
    }

    // MARK: - Original

    @Test("Original keeps a JPEG as JPEG at full size")
    func originalKeepsSourceFormat() throws {
        let source = try jpeg(width: 4000, height: 3000, properties: [kCGImagePropertyOrientation: 6])
        let result = try info(try #require(PhotoEncoder.encode(source, quality: .original)).data)
        #expect(result.type == UTType.jpeg.identifier)
        #expect(result.width == 4000)
        #expect(result.orientation == 6)
    }

    @Test("Original re-encodes other formats at full size")
    func originalConvertsOtherFormats() throws {
        let png = try encode(makeImage(width: 3200, height: 2400), as: .png)
        let result = try info(try #require(PhotoEncoder.encode(png, quality: .original)).data)
        #expect(result.type == PhotoEncoder.outputType.identifier)
        #expect(result.width == 3200)
    }

    // MARK: - Batches

    @Test("A batch keeps its order and drops what isn't an image")
    func batchKeepsOrder() async throws {
        let images = [try jpeg(width: 300, height: 200), Data("not an image".utf8),
                      try jpeg(width: 500, height: 200), try jpeg(width: 700, height: 200)]
        let encoded = await PhotoEncoder.encode(images, quality: .standard)
        #expect(try encoded.map { try info($0.data).width } == [300, 500, 700])
    }

    @Test("Data that isn't an image encodes to nothing")
    func rejectsGarbage() {
        #expect(PhotoEncoder.encode(Data("nope".utf8), quality: .standard)?.data == nil)
    }

    // MARK: - Content Type

    @Test("The content type is read from the bytes")
    func sniffsContentType() throws {
        #expect(try jpeg(width: 10, height: 10).imageContentType == .jpeg)
        #expect(try encode(makeImage(width: 10, height: 10), as: .png).imageContentType == .png)
        #expect(Data("nope".utf8).imageContentType == nil)
    }

    // MARK: - Setting

    @Test("Layout options saved before the setting existed read as Standard")
    func missingSettingIsStandard() throws {
        let options = try JSONDecoder().decode(CatalogueLayoutOptions.self, from: Data(#"{"showPhotosInList":false}"#.utf8))
        #expect(options.photoQuality == .standard)
        #expect(!options.showPhotosInList)
    }

    @Test("A level from a newer build reads as Standard and keeps the other options")
    func unknownLevelIsStandard() throws {
        let options = try JSONDecoder().decode(
            CatalogueLayoutOptions.self, from: Data(#"{"photoQuality":"ultra","hiddenColumns":["a"]}"#.utf8))
        #expect(options.photoQuality == .standard)
        #expect(options.hiddenColumns == ["a"])
    }

    @Test("The setting survives a round trip")
    func settingRoundTrips() throws {
        let options = CatalogueLayoutOptions(photoQuality: .high)
        let decoded = try JSONDecoder().decode(CatalogueLayoutOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded == options)
    }
}
