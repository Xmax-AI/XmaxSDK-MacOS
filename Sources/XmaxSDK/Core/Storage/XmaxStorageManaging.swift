//
//  XmaxStorageManaging.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation

/// Provides media uploads to Xmax object storage and downloads to local files.
public protocol XmaxStorageManaging: Sendable {

    /// Uploads an image to Xmax object storage and returns its download URL and metadata.
    ///
    /// Upload reference images in advance and pass the returned URL to
    /// `RealtimeContext.referencePath` to avoid waiting for uploads when starting generation.
    ///
    /// - Parameters:
    ///   - data: The encoded image file data.
    ///   - safetyCheck: Checks the uploaded image before returning; defaults to false.
    ///   - compression: Encodes JPEG at quality 90 with at most 2,073,600 pixels; defaults to true.
    ///     Corrects orientation, preserves aspect ratio without upscaling, and fills transparency with white.
    ///     When false, preserves the original bytes and detects the format from the image header.
    ///   - progress: The transfer progress callback; nil disables reporting.
    ///
    /// - Returns: The uploaded URL, object key, and entity tag when available.
    ///
    /// - Throws: An error on invalid images, processing or transfer failure, or a failed safety check.
    func uploadImage(
        _ data: Data,
        safetyCheck: Bool,
        compression: Bool,
        progress: XmaxStorageProgressHandler?
    ) async throws -> XmaxUploadedFile

    /// Uploads a local image to Xmax object storage and returns its download URL and metadata.
    ///
    /// Upload reference images in advance and pass the returned URL to
    /// `RealtimeContext.referencePath` to avoid waiting for uploads when starting generation.
    ///
    /// - Parameters:
    ///   - fileURL: The readable local image file URL.
    ///   - safetyCheck: Checks the uploaded image before returning; defaults to false.
    ///   - compression: Encodes JPEG at quality 90 with at most 2,073,600 pixels; defaults to true.
    ///     Corrects orientation, preserves aspect ratio without upscaling, and fills transparency with white.
    ///     When false, preserves the original bytes and detects the format from the image header.
    ///   - progress: The transfer progress callback; nil disables reporting.
    ///
    /// - Returns: The uploaded URL, object key, and entity tag when available.
    ///
    /// - Throws: An error on invalid images, processing or transfer failure, or a failed safety check.
    func uploadImage(
        at fileURL: URL,
        safetyCheck: Bool,
        compression: Bool,
        progress: XmaxStorageProgressHandler?
    ) async throws -> XmaxUploadedFile

    /// Uploads video data.
    ///
    /// - Parameters:
    ///   - data: The encoded video file data.
    ///   - fileName: The source filename; it is not included in the object key.
    ///   - contentType: The file MIME type, such as video/mp4.
    ///   - progress: The transfer progress callback; nil disables progress reporting.
    ///
    /// - Returns: The uploaded file URL, object identifier, and entity tag when available.
    ///
    /// - Throws: An error on invalid input, credential retrieval failure, or upload failure.
    func uploadVideo(
        _ data: Data,
        fileName: String,
        contentType: String,
        progress: XmaxStorageProgressHandler?
    ) async throws -> XmaxUploadedFile

    /// Uploads a local video file.
    ///
    /// - Parameters:
    ///   - fileURL: The readable local video file URL.
    ///   - contentType: The file MIME type; inferred from the filename when nil.
    ///   - progress: The transfer progress callback; nil disables progress reporting.
    ///
    /// - Returns: The uploaded file URL, object identifier, and entity tag when available.
    ///
    /// - Throws: An error on invalid input, credential retrieval failure, or upload failure.
    func uploadVideo(
        at fileURL: URL,
        contentType: String?,
        progress: XmaxStorageProgressHandler?
    ) async throws -> XmaxUploadedFile

    /// Downloads an image to the specified local file.
    ///
    /// - Parameters:
    ///   - remoteURL: The remote image URL to download.
    ///   - destinationURL: The destination local file URL.
    ///   - progress: The transfer progress callback; nil disables progress reporting.
    ///
    /// - Returns: The local file URL and downloaded byte count.
    ///
    /// - Throws: An error on invalid URLs, file write failure, or download failure.
    func downloadImage(
        from remoteURL: URL,
        to destinationURL: URL,
        progress: XmaxStorageProgressHandler?
    ) async throws -> XmaxDownloadedFile

    /// Downloads a video to the specified local file.
    ///
    /// - Parameters:
    ///   - remoteURL: The remote video URL to download.
    ///   - destinationURL: The destination local file URL.
    ///   - progress: The transfer progress callback; nil disables progress reporting.
    ///
    /// - Returns: The local file URL and downloaded byte count.
    ///
    /// - Throws: An error on invalid URLs, file write failure, or download failure.
    func downloadVideo(
        from remoteURL: URL,
        to destinationURL: URL,
        progress: XmaxStorageProgressHandler?
    ) async throws -> XmaxDownloadedFile
}

public extension XmaxStorageManaging {

    /// Uploads an image to Xmax object storage and returns its download URL and metadata.
    ///
    /// Upload reference images in advance and pass the returned URL to
    /// `RealtimeContext.referencePath` to avoid waiting for uploads when starting generation.
    ///
    /// - Parameters:
    ///   - data: The encoded image file data.
    ///   - safetyCheck: Checks the uploaded image before returning; defaults to false.
    ///   - compression: Encodes JPEG at quality 90 with at most 2,073,600 pixels; defaults to true.
    ///     Corrects orientation, preserves aspect ratio without upscaling, and fills transparency with white.
    ///     When false, preserves the original bytes and detects the format from the image header.
    ///   - progress: The transfer progress callback; nil disables reporting.
    ///
    /// - Returns: The uploaded URL, object key, and entity tag when available.
    ///
    /// - Throws: An error on invalid images, processing or transfer failure, or a failed safety check.
    func uploadImage(
        _ data: Data,
        safetyCheck: Bool = false,
        compression: Bool = true,
        progress: XmaxStorageProgressHandler? = nil
    ) async throws -> XmaxUploadedFile {
        try await uploadImage(
            data,
            safetyCheck: safetyCheck,
            compression: compression,
            progress: progress
        )
    }

    /// Uploads a local image to Xmax object storage and returns its download URL and metadata.
    ///
    /// Upload reference images in advance and pass the returned URL to
    /// `RealtimeContext.referencePath` to avoid waiting for uploads when starting generation.
    ///
    /// - Parameters:
    ///   - fileURL: The readable local image file URL.
    ///   - safetyCheck: Checks the uploaded image before returning; defaults to false.
    ///   - compression: Encodes JPEG at quality 90 with at most 2,073,600 pixels; defaults to true.
    ///     Corrects orientation, preserves aspect ratio without upscaling, and fills transparency with white.
    ///     When false, preserves the original bytes and detects the format from the image header.
    ///   - progress: The transfer progress callback; nil disables reporting.
    ///
    /// - Returns: The uploaded URL, object key, and entity tag when available.
    ///
    /// - Throws: An error on invalid images, processing or transfer failure, or a failed safety check.
    func uploadImage(
        at fileURL: URL,
        safetyCheck: Bool = false,
        compression: Bool = true,
        progress: XmaxStorageProgressHandler? = nil
    ) async throws -> XmaxUploadedFile {
        try await uploadImage(
            at: fileURL,
            safetyCheck: safetyCheck,
            compression: compression,
            progress: progress
        )
    }

    /// Uploads video data without progress reporting.
    ///
    /// - Parameters:
    ///   - data: The encoded video file data.
    ///   - fileName: The source filename; it is not included in the object key.
    ///   - contentType: The file MIME type, such as video/mp4.
    ///
    /// - Returns: The uploaded file URL, object identifier, and entity tag when available.
    ///
    /// - Throws: An error on invalid input, credential retrieval failure, or upload failure.
    func uploadVideo(
        _ data: Data,
        fileName: String,
        contentType: String
    ) async throws -> XmaxUploadedFile {
        try await uploadVideo(
            data,
            fileName: fileName,
            contentType: contentType,
            progress: nil
        )
    }

    /// Uploads a local video file without progress reporting.
    ///
    /// - Parameters:
    ///   - fileURL: The readable local video file URL.
    ///   - contentType: The file MIME type; inferred from the filename when nil.
    ///
    /// - Returns: The uploaded file URL, object identifier, and entity tag when available.
    ///
    /// - Throws: An error on invalid input, credential retrieval failure, or upload failure.
    func uploadVideo(
        at fileURL: URL,
        contentType: String? = nil
    ) async throws -> XmaxUploadedFile {
        try await uploadVideo(
            at: fileURL,
            contentType: contentType,
            progress: nil
        )
    }

    /// Downloads an image to the specified local file without progress reporting.
    ///
    /// - Parameters:
    ///   - remoteURL: The remote image URL to download.
    ///   - destinationURL: The destination local file URL.
    ///
    /// - Returns: The local file URL and downloaded byte count.
    ///
    /// - Throws: An error on invalid URLs, file write failure, or download failure.
    func downloadImage(
        from remoteURL: URL,
        to destinationURL: URL
    ) async throws -> XmaxDownloadedFile {
        try await downloadImage(
            from: remoteURL,
            to: destinationURL,
            progress: nil
        )
    }

    /// Downloads a video to the specified local file without progress reporting.
    ///
    /// - Parameters:
    ///   - remoteURL: The remote video URL to download.
    ///   - destinationURL: The destination local file URL.
    ///
    /// - Returns: The local file URL and downloaded byte count.
    ///
    /// - Throws: An error on invalid URLs, file write failure, or download failure.
    func downloadVideo(
        from remoteURL: URL,
        to destinationURL: URL
    ) async throws -> XmaxDownloadedFile {
        try await downloadVideo(
            from: remoteURL,
            to: destinationURL,
            progress: nil
        )
    }
}
