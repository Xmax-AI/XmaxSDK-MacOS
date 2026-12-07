//
//  StorageServicing.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation

/// Defines media uploads to Xmax object storage and downloads to local files.
protocol StorageServicing: Sendable {

    /// Uploads an image to Xmax object storage and returns its download URL and metadata.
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
        data: Data,
        safetyCheck: Bool,
        compression: Bool,
        progress: StorageProgressListener?
    ) async throws -> StoredFile

    /// Uploads a local image to Xmax object storage and returns its download URL and metadata.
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
    func uploadImageFile(
        fileURL: URL,
        safetyCheck: Bool,
        compression: Bool,
        progress: StorageProgressListener?
    ) async throws -> StoredFile

    /// Uploads video data.
    ///
    /// - Parameters:
    ///   - data: The encoded video file data.
    ///   - fileName: The source filename; it is not included in the object key.
    ///   - contentType: The file MIME type.
    ///   - progress: The transferred and total byte count callback; `nil` disables progress reporting.
    ///
    /// - Returns: The upload result with access URL, object path, and ETag when available.
    ///
    /// - Throws: An error on invalid input, credential retrieval failure, or upload failure.
    func uploadVideo(
        data: Data,
        fileName: String,
        contentType: String,
        progress: StorageProgressListener?
    ) async throws -> StoredFile

    /// Uploads a local video file.
    ///
    /// - Parameters:
    ///   - fileURL: The readable local video file URL.
    ///   - contentType: The file MIME type; inferred from the filename when `nil`.
    ///   - progress: The transferred and total byte count callback; `nil` disables progress reporting.
    ///
    /// - Returns: The upload result with access URL, object path, and ETag when available.
    ///
    /// - Throws: An error on invalid files, credential retrieval failure, or upload failure.
    func uploadVideoFile(
        fileURL: URL,
        contentType: String?,
        progress: StorageProgressListener?
    ) async throws -> StoredFile

    /// Downloads a remote file to a local destination.
    ///
    /// - Parameters:
    ///   - remoteURL: The remote file URL to download.
    ///   - destinationURL: The local destination file URL.
    ///   - progress: The transferred and total byte count callback; `nil` disables progress reporting.
    ///
    /// - Returns: The completed local file URL and byte count.
    ///
    /// - Throws: An error on invalid URLs, download or file write failure, or cancellation.
    func download(
        remoteURL: URL,
        destinationURL: URL,
        progress: StorageProgressListener?
    ) async throws -> DownloadedFile
}
