//
//  UploadImage.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Prepares image content for object storage uploads.
enum UploadImage {

    /// The maximum area of a compressed image, in pixels.
    private static let pixelLimit = 1080 * 1920

    /// The JPEG encoder quality, from zero to one.
    private static let jpegQuality = 0.9

    /// The maximum number of bytes inspected for pass-through format detection.
    private static let headerSize = 4096

    /// Encodes an upright JPEG, preserving aspect ratio and compositing transparency over white.
    ///
    /// Small images retain their size. Larger images fit within the pixel limit.
    static func jpeg(
        from source: StorageUploadSource
    ) throws -> Data {
        let imageSource: CGImageSource?
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        switch source {
        case .data(let data):
            imageSource = CGImageSourceCreateWithData(
                data as CFData,
                options
            )
        case .file(let url):
            imageSource = CGImageSourceCreateWithURL(
                url as CFURL,
                options
            )
        }
        guard let imageSource,
            let properties = CGImageSourceCopyPropertiesAtIndex(
                imageSource,
                0,
                nil
            ) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
            let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
            width.intValue > 0, height.intValue > 0
        else {
            throw XmaxError(
                code: .mediaError,
                message: "Cannot decode upload image"
            )
        }

        let scale = min(1, sqrt(Double(pixelLimit) / (width.doubleValue * height.doubleValue)))
        var targetWidth = max(1, min(pixelLimit, Int(width.doubleValue * scale)))
        var targetHeight = max(1, min(pixelLimit / targetWidth, Int(height.doubleValue * scale)))
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(targetWidth, targetHeight)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            imageSource,
            0,
            thumbnailOptions as CFDictionary
        ) else {
            throw XmaxError(
                code: .mediaError,
                message: "Cannot decode upload image"
            )
        }
        if (image.width > image.height) != (targetWidth > targetHeight) {
            swap(
                &targetWidth,
                &targetHeight
            )
        }
        try Task.checkCancellation()

        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw XmaxError(
                code: .mediaError,
                message: "Cannot process upload image"
            )
        }
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: targetWidth,
            height: targetHeight
        )
        context.setFillColor(
            gray: 1,
            alpha: 1
        )
        context.fill(bounds)
        context.draw(
            image,
            in: bounds
        )

        let data = NSMutableData()
        guard let opaqueImage = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(
                data,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            )
        else {
            throw XmaxError(
                code: .mediaError,
                message: "Cannot encode upload JPEG"
            )
        }
        CGImageDestinationAddImage(
            destination,
            opaqueImage,
            [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw XmaxError(
                code: .mediaError,
                message: "Cannot encode upload JPEG"
            )
        }
        return data as Data
    }

    /// Detects the MIME type from a bounded header without decoding or loading the full file.
    static func contentType(
        of source: StorageUploadSource
    ) throws -> String {
        let header: Data
        switch source {
        case .data(let data):
            header = data.prefix(headerSize)
        case .file(let url):
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            header = try file.read(upToCount: headerSize) ?? Data()
        }
        let bytes = Array(header)
        if bytes.starts(with: [0xff, 0xd8, 0xff]) { return "image/jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) { return "image/png" }
        if bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8) { return "image/gif" }
        if bytes.count >= 26, bytes.starts(with: "BM".utf8) { return "image/bmp" }
        if bytes.starts(with: [0x49, 0x49, 0x2a, 0]) || bytes.starts(with: [0x4d, 0x4d, 0, 0x2a]) {
            return "image/tiff"
        }
        if bytes.count >= 16, bytes.starts(with: "RIFF".utf8), bytes[8..<12].elementsEqual("WEBP".utf8) {
            return "image/webp"
        }
        if bytes.count >= 16, bytes[4..<8].elementsEqual("ftyp".utf8) {
            let boxSize = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            let limit = min(boxSize, bytes.count)
            var heic = false
            var heif = false
            for offset in stride(
                from: 8,
                through: limit - 4,
                by: 4
            ) where offset != 12 {
                let brand = String(
                    decoding: bytes[offset..<offset + 4],
                    as: UTF8.self
                )
                if ["avif", "avis"].contains(brand) { return "image/avif" }
                if ["heic", "heix", "hevc", "hevx"].contains(brand) { heic = true }
                if ["mif1", "msf1"].contains(brand) { heif = true }
            }
            if heic { return "image/heic" }
            if heif { return "image/heif" }
        }

        var text = String(
            decoding: bytes,
            as: UTF8.self
        )
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        while !text.isEmpty {
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
            if text.hasPrefix("<svg"), let next = text.dropFirst(4).first, " \t\r\n/>".contains(next) {
                return "image/svg+xml"
            }
            let end: String
            if text.hasPrefix("<?xml") {
                end = "?>"
            } else if text.hasPrefix("<!--") {
                end = "-->"
            } else if text.hasPrefix("<!DOCTYPE svg") {
                end = ">"
            } else {
                break
            }
            guard let range = text.range(of: end) else { break }
            text = String(text[range.upperBound...])
        }
        throw XmaxError(
            code: .mediaError,
            message: "Unrecognized image format"
        )
    }
}
