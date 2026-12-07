//
//  UploadImageTests.swift
//  XmaxSDK
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import XmaxSDK

final class UploadImageTests: XCTestCase {
    func testCompressionFitsPixelBudgetWithoutUpscaling() throws {
        for (width, height, expectedWidth, expectedHeight) in [
            (3840, 2160, 1920, 1080),
            (2160, 3840, 1080, 1920),
            (64, 32, 64, 32),
            (1, 4000, 1, 4000),
            (4001, 3001, 1662, 1247)
        ] {
            let original = try UploadImageFixtures.image(width: width, height: height)
            let jpeg = try UploadImage.jpeg(from: .data(original))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
            XCTAssertEqual(image.width, expectedWidth)
            XCTAssertEqual(image.height, expectedHeight)
            XCTAssertLessThanOrEqual(image.width * image.height, 2_073_600)
            XCTAssertLessThanOrEqual(image.width * image.height, width * height)
        }
    }

    func testCompressionAppliesAllEXIFOrientationsAndRemovesOrientationMetadata() throws {
        for orientation in 1...8 {
            let original = try UploadImageFixtures.image(
                width: 80,
                height: 40,
                type: "public.jpeg",
                orientation: orientation
            )
            let jpeg = try UploadImage.jpeg(from: .data(original))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, orientation >= 5 ? 40 : 80)
            XCTAssertEqual(image.height, orientation >= 5 ? 80 : 40)
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            XCTAssertEqual((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, 1)
        }
    }

    func testTransparencyIsCompositedOverWhite() throws {
        let transparent = try UploadImageFixtures.image(color: [0, 0, 0, 0])
        let white = try UploadImageFixtures.image(color: [1, 1, 1, 1])
        XCTAssertEqual(
            try UploadImage.jpeg(from: .data(transparent)),
            try UploadImage.jpeg(from: .data(white))
        )
    }

    func testEXIFMirroringIsBakedIntoPixels() throws {
        let original = try UploadImageFixtures.image(
            width: 80,
            height: 40,
            type: "public.jpeg",
            orientation: 2,
            splitColors: true
        )
        let jpeg = try UploadImage.jpeg(from: .data(original))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 80 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 80, height: 40))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let left = (20 * 80 + 20) * 4
        let right = (20 * 80 + 60) * 4
        XCTAssertGreaterThan(bytes[left + 2], 240)
        XCTAssertLessThan(bytes[left], 15)
        XCTAssertGreaterThan(bytes[right], 240)
        XCTAssertLessThan(bytes[right + 2], 15)
    }

    func testHeaderDetectionCoversSupportedFormatsForDataAndExtensionlessFiles() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let samples: [(Data, String)] = [
            (Data([0xff, 0xd8, 0xff, 0]), "image/jpeg"),
            (Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), "image/png"),
            (Data("GIF87a".utf8), "image/gif"),
            (Data("GIF89a".utf8), "image/gif"),
            (Data("BM".utf8) + Data(repeating: 0, count: 24), "image/bmp"),
            (Data([0x49, 0x49, 0x2a, 0]), "image/tiff"),
            (Data([0x4d, 0x4d, 0, 0x2a]), "image/tiff"),
            (Data("RIFF0000WEBP0000".utf8), "image/webp"),
            (box(major: "avif"), "image/avif"),
            (box(major: "avis"), "image/avif"),
            (box(major: "heic"), "image/heic"),
            (box(major: "mif1"), "image/heif"),
            (box(major: "mif1", compatible: "heic"), "image/heic"),
            (box(major: "mif1", compatible: "avif"), "image/avif"),
            (Data("<svg/>".utf8), "image/svg+xml"),
            (Data("\u{feff} \n<?xml version='1.0'?><!-- test --><!DOCTYPE svg><svg xmlns='x'/>".utf8), "image/svg+xml")
        ]
        for (data, type) in samples {
            try data.write(to: file)
            XCTAssertEqual(try UploadImage.contentType(of: .data(data)), type)
            XCTAssertEqual(try UploadImage.contentType(of: .file(file)), type)
        }
    }

    func testUnknownAndTruncatedHeadersFailAsMediaErrors() throws {
        for data in [
            Data(), Data("not an image".utf8), Data([0xff, 0xd8]),
            Data("<svg-not-an-image/>".utf8), Data("<?xml unterminated".utf8),
            Data([0, 0, 0, 1]) + Data("ftypmif10000".utf8),
            Data(repeating: 0x20, count: 4096) + Data("<svg/>".utf8)
        ] {
            XCTAssertThrowsError(try UploadImage.contentType(of: .data(data))) { error in
                XCTAssertEqual((error as? XmaxError)?.code, .mediaError)
            }
        }
    }

    func testInvalidImageCannotBeCompressed() {
        XCTAssertThrowsError(try UploadImage.jpeg(from: .data(Data("invalid".utf8)))) { error in
            XCTAssertEqual((error as? XmaxError)?.code, .mediaError)
        }
    }

    private func box(major: String, compatible: String = "") -> Data {
        let size = UInt32(16 + compatible.utf8.count)
        return Data([UInt8(size >> 24), UInt8(size >> 16), UInt8(size >> 8), UInt8(size)])
            + Data("ftyp\(major)0000\(compatible)".utf8)
    }
}

enum UploadImageFixtures {
    static func image(
        width: Int = 4,
        height: Int = 2,
        color: [CGFloat] = [1, 0, 0, 1],
        type: String = "public.png",
        orientation: Int? = nil,
        splitColors: Bool = false
    ) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: color[3])
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if splitColors {
            context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        }
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        let properties: [CFString: Any] = orientation.map { [kCGImagePropertyOrientation: $0] } ?? [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
