//
//  StorageServiceTests.swift
//  XmaxSDK
//  Repo: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/WengYuehTing
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation
import XCTest
@testable import XmaxSDK

final class StorageServiceTests: XCTestCase {
    func testUploadImageFetchesCredentialsAndDetectsMIMEWithoutAFileName() async throws {
        let apiService = StorageApiServiceStub(responses: [.success(Self.storageCredentialPayload())])
        let storageManager = StorageManagerStub()
        let service = makeService(apiService: apiService, storageManager: storageManager)
        let data = try UploadImageFixtures.image()

        let result = try await service.uploadImage(data: data, compression: false)

        XCTAssertEqual(apiService.requests, [StorageApiRequest(method: .get, path: "/cos/sts", body: nil)])
        let upload = try XCTUnwrap(storageManager.uploads.first)
        XCTAssertEqual(upload.source, .data(data))
        XCTAssertEqual(upload.objectKey, "uploads/1700000000000_fixed-id")
        XCTAssertEqual(upload.contentType, "image/png")
        XCTAssertEqual(upload.configuration.bucket, "bucket-1250000000")
        XCTAssertEqual(upload.configuration.credential.accessKeyID, "access-key")
        XCTAssertEqual(result.objectKey, upload.objectKey)
        XCTAssertEqual(result.etag, "etag")
    }

    func testOriginalBytesAndFileStreamsArePreservedWithOrWithoutSafetyChecks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A misleading extension must not override the encoded format or reach COS.
        let fileURL = directory.appendingPathComponent("用户照片 #100%?📷.JPEG")
        let data = try UploadImageFixtures.image()
        try data.write(to: fileURL)

        for variant in 0..<4 {
            let safetyCheck = variant >= 2
            var responses: [Result<Data, XmaxError>] = [.success(Self.storageCredentialPayload())]
            if safetyCheck {
                responses.append(.success(Data(#"{"safe":true,"url":"https://safe.example.com/image"}"#.utf8)))
            }
            let apiService = StorageApiServiceStub(responses: responses)
            let storageManager = StorageManagerStub()
            let service = makeService(apiService: apiService, storageManager: storageManager)
            let result: StoredFile
            if variant.isMultiple(of: 2) {
                result = try await service.uploadImage(data: data, safetyCheck: safetyCheck, compression: false)
            } else {
                result = try await service.uploadImageFile(fileURL: fileURL, safetyCheck: safetyCheck, compression: false)
            }
            let upload = try XCTUnwrap(storageManager.uploads.first)
            XCTAssertEqual(upload.objectKey, "uploads/1700000000000_fixed-id")
            XCTAssertEqual(upload.contentType, "image/png")
            XCTAssertEqual(result.objectKey, upload.objectKey)
            XCTAssertEqual(upload.source, variant.isMultiple(of: 2) ? .data(data) : .file(fileURL))
            XCTAssertEqual(apiService.requests.count, safetyCheck ? 2 : 1)
        }
    }

    func testDefaultCompressionUploadsJPEGForDataAndExtensionlessFiles() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let data = try UploadImageFixtures.image()
        try data.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        for source in [StorageUploadSource.data(data), .file(fileURL)] {
            let apiService = StorageApiServiceStub(responses: [.success(Self.storageCredentialPayload())])
            let storageManager = StorageManagerStub()
            let service = makeService(apiService: apiService, storageManager: storageManager)
            switch source {
            case .data(let data): _ = try await service.uploadImage(data: data)
            case .file(let url): _ = try await service.uploadImageFile(fileURL: url)
            }
            let upload = try XCTUnwrap(storageManager.uploads.first)
            guard case .data(let jpeg) = upload.source else { return XCTFail("Expected compressed bytes") }
            XCTAssertEqual(upload.contentType, "image/jpeg")
            XCTAssertEqual(try UploadImage.contentType(of: .data(jpeg)), "image/jpeg")
            XCTAssertNotEqual(jpeg, data)
            XCTAssertEqual(upload.objectKey, "uploads/1700000000000_fixed-id")
            XCTAssertEqual(apiService.requests.count, 1)
        }
    }

    func testUploadImageSafetyCheckUsesCheckedURL() async throws {
        let apiService = StorageApiServiceStub(
            responses: [
                .success(Self.storageCredentialPayload()),
                .success(
                    Data(
                        #"{"safe":true,"url":" https://safe.example.com/image.png "}"#.utf8
                    )
                )
            ]
        )
        let storageManager = StorageManagerStub()
        let service = makeService(
            apiService: apiService,
            storageManager: storageManager
        )

        let result = try await service.uploadImage(
            data: UploadImageFixtures.image(),
            safetyCheck: true
        )

        XCTAssertEqual(
            result.url.absoluteString,
            "https://safe.example.com/image.png"
        )
        XCTAssertEqual(apiService.requests.count, 2)
        let checkRequest = apiService.requests[1]
        XCTAssertEqual(checkRequest.method, .post)
        XCTAssertEqual(checkRequest.path, "/cos/image/check")
        let body = try XCTUnwrap(checkRequest.body)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: body) as? [String: String],
            ["url": "https://upload.example.com/file"]
        )
    }

    func testUploadImageRejectsUnsafeResult() async {
        let apiService = StorageApiServiceStub(
            responses: [
                .success(Self.storageCredentialPayload()),
                .success(Data(#"{"safe":false}"#.utf8))
            ]
        )
        let service = makeService(
            apiService: apiService,
            storageManager: StorageManagerStub()
        )

        do {
            _ = try await service.uploadImage(
                data: UploadImageFixtures.image(),
                safetyCheck: true
            )
            XCTFail("Expected unsafe image to fail")
        } catch {
            XCTAssertEqual(
                error as? XmaxError,
                XmaxError(
                    code: .unsafeImage,
                    message: "The image did not pass the safety check"
                )
            )
        }
    }

    func testUploadRejectsInvalidCredentialPayload() async {
        let apiService = StorageApiServiceStub(
            responses: [
                .success(
                    Data(
                        #"""
                        {
                            "bucket": "bucket",
                            "region": "region",
                            "endpoint": "",
                            "prefix": "uploads/",
                            "credentials": { "accessKeyId": "" }
                        }
                        """#.utf8
                    )
                )
            ]
        )
        let storageManager = StorageManagerStub()
        let service = makeService(
            apiService: apiService,
            storageManager: storageManager
        )

        do {
            _ = try await service.uploadVideo(
                data: Data("video-data".utf8),
                fileName: "video.mp4",
                contentType: "video/mp4"
            )
            XCTFail("Expected invalid credential payload to fail")
        } catch {
            XCTAssertEqual(
                error as? XmaxError,
                XmaxError(
                    code: .apiError,
                    message: "Invalid storage credential payload"
                )
            )
            XCTAssertTrue(storageManager.uploads.isEmpty)
        }
    }

    func testUploadVideoFileInfersContentType() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("MOV")
        try Data("video-data".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let apiService = StorageApiServiceStub(
            responses: [.success(Self.storageCredentialPayload())]
        )
        let storageManager = StorageManagerStub()
        let service = makeService(
            apiService: apiService,
            storageManager: storageManager
        )

        _ = try await service.uploadVideoFile(fileURL: fileURL)

        let upload = try XCTUnwrap(storageManager.uploads.first)
        XCTAssertEqual(upload.source, .file(fileURL))
        XCTAssertEqual(upload.contentType, "video/quicktime")
        XCTAssertEqual(upload.objectKey, "uploads/1700000000000_fixed-id")
    }

    func testUploadVideoDataOmitsTheOriginalFileName() async throws {
        let service = makeService(
            apiService: StorageApiServiceStub(responses: [.success(Self.storageCredentialPayload())]),
            storageManager: StorageManagerStub()
        )
        let result = try await service.uploadVideo(
            data: Data("video-data".utf8),
            fileName: "客户视频 #100%?📹.MP4",
            contentType: "video/mp4"
        )
        XCTAssertEqual(result.objectKey, "uploads/1700000000000_fixed-id")
    }

    func testUploadValidatesInputBeforeRequestingCredential() async {
        let apiService = StorageApiServiceStub(responses: [])
        let storageManager = StorageManagerStub()
        let service = makeService(
            apiService: apiService,
            storageManager: storageManager
        )

        do {
            _ = try await service.uploadImage(
                data: Data()
            )
            XCTFail("Expected empty image data to fail")
        } catch {
            XCTAssertEqual(
                error as? XmaxError,
                XmaxError(
                    code: .invalidConfiguration,
                    message: "Image data cannot be empty"
                )
            )
            XCTAssertTrue(apiService.requests.isEmpty)
            XCTAssertTrue(storageManager.uploads.isEmpty)
        }
    }

    func testUploadFileRejectsUnknownFormatBeforeCredentialRequest() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("unknown")
        try Data("value".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let apiService = StorageApiServiceStub(responses: [])
        let service = makeService(
            apiService: apiService,
            storageManager: StorageManagerStub()
        )

        do {
            _ = try await service.uploadImageFile(fileURL: fileURL, compression: false)
            XCTFail("Expected format detection to fail")
        } catch {
            XCTAssertEqual(
                error as? XmaxError,
                XmaxError(
                    code: .mediaError,
                    message: "Unrecognized image format"
                )
            )
            XCTAssertTrue(apiService.requests.isEmpty)
        }
    }

    func testInvalidImageDataFailsBeforeAnyNetworkRequest() async {
        for compression in [false, true] {
            let apiService = StorageApiServiceStub(responses: [])
            let storageManager = StorageManagerStub()
            let service = makeService(apiService: apiService, storageManager: storageManager)
            do {
                _ = try await service.uploadImage(data: Data("invalid".utf8), compression: compression)
                XCTFail("Expected invalid image to fail")
            } catch {
                XCTAssertEqual((error as? XmaxError)?.code, .mediaError)
            }
            XCTAssertTrue(apiService.requests.isEmpty)
            XCTAssertTrue(storageManager.uploads.isEmpty)
        }
    }

    func testInvalidFileURLsFailBeforeAnyNetworkRequest() async {
        for url in [
            URL(string: "https://example.com/image.png")!,
            FileManager.default.temporaryDirectory,
            FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ] {
            let apiService = StorageApiServiceStub(responses: [])
            let storageManager = StorageManagerStub()
            let service = makeService(apiService: apiService, storageManager: storageManager)
            do {
                _ = try await service.uploadImageFile(fileURL: url)
                XCTFail("Expected invalid file to fail")
            } catch {
                XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
            }
            XCTAssertTrue(apiService.requests.isEmpty)
            XCTAssertTrue(storageManager.uploads.isEmpty)
        }
    }

    func testCancelledUploadDoesNotProcessImageOrRequestCredentials() async {
        let apiService = StorageApiServiceStub(responses: [])
        let storageManager = StorageManagerStub()
        let service = makeService(apiService: apiService, storageManager: storageManager)
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await service.uploadImage(data: Data("invalid".utf8))
                return nil as XmaxErrorCode?
            } catch {
                return (error as? XmaxError)?.code
            }
        }
        let code = await operation.value
        XCTAssertEqual(code, .cancelled)
        XCTAssertTrue(apiService.requests.isEmpty)
        XCTAssertTrue(storageManager.uploads.isEmpty)
    }

    func testDownloadDelegatesValidatedURLsAndProgress() async throws {
        let apiService = StorageApiServiceStub(responses: [])
        let storageManager = StorageManagerStub()
        let service = makeService(
            apiService: apiService,
            storageManager: storageManager
        )
        let remoteURL = URL(string: "https://example.com/video.mp4")!
        let destinationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("video.mp4")
        let progress: StorageProgressListener = { _, _ in }

        let result = try await service.download(
            remoteURL: remoteURL,
            destinationURL: destinationURL,
            progress: progress
        )

        XCTAssertEqual(
            storageManager.downloads,
            [
                StorageDownloadRecord(
                    remoteURL: remoteURL,
                    destinationURL: destinationURL,
                    hasProgress: true
                )
            ]
        )
        XCTAssertEqual(result.fileURL, destinationURL)
    }
}

private extension StorageServiceTests {
    static func storageCredentialPayload() -> Data {
        Data(
            #"""
            {
                "bucket": " bucket-1250000000 ",
                "region": " ap-shanghai ",
                "endpoint": " ",
                "prefix": " uploads/ ",
                "credentials": {
                    "accessKeyId": " access-key ",
                    "secretAccessKey": " secret-key ",
                    "sessionToken": " session-token "
                }
            }
            """#.utf8
        )
    }

    func makeService(
        apiService: StorageApiServiceStub,
        storageManager: StorageManagerStub
    ) -> StorageService {
        StorageService(
            apiService: apiService,
            storageManager: storageManager,
            dateGenerator: { Date(timeIntervalSince1970: 1_700_000_000) },
            identifierGenerator: { "fixed-id" }
        )
    }
}

private struct StorageApiRequest: Equatable, Sendable {
    let method: ApiMethod
    let path: String
    let body: Data?
}

private final class StorageApiServiceStub: ApiServicing, @unchecked Sendable {

    /// Concurrent state
    private let lock = NSLock()
    private var storedResponses: [Result<Data, XmaxError>]
    private var storedRequests: [StorageApiRequest] = []

    init(responses: [Result<Data, XmaxError>]) {
        storedResponses = responses
    }

    var requests: [StorageApiRequest] {
        lock.withLock { storedRequests }
    }

    func request<Response: Decodable & Sendable>(
        _ method: ApiMethod,
        path: String,
        body: Data?,
        as responseType: Response.Type,
        onSend: (@Sendable () -> Void)?
    ) async throws -> Response {
        let result: Result<Data, XmaxError> = try lock.withLock {
            storedRequests.append(
                StorageApiRequest(method: method, path: path, body: body)
            )
            guard !storedResponses.isEmpty else {
                throw XmaxError(
                    code: .internalError,
                    message: "Missing test API response"
                )
            }
            return storedResponses.removeFirst()
        }
        return try JSONDecoder().decode(responseType, from: result.get())
    }
}

private struct StorageUploadRecord: Equatable, Sendable {
    let source: StorageUploadSource
    let objectKey: String
    let contentType: String
    let configuration: StorageConfiguration
    let hasProgress: Bool
}

private struct StorageDownloadRecord: Equatable, Sendable {
    let remoteURL: URL
    let destinationURL: URL
    let hasProgress: Bool
}

private final class StorageManagerStub: StorageManaging, @unchecked Sendable {

    /// Concurrent state
    private let lock = NSLock()
    private var storedUploads: [StorageUploadRecord] = []
    private var storedDownloads: [StorageDownloadRecord] = []

    var uploads: [StorageUploadRecord] {
        lock.withLock { storedUploads }
    }

    var downloads: [StorageDownloadRecord] {
        lock.withLock { storedDownloads }
    }

    func upload(
        source: StorageUploadSource,
        objectKey: String,
        contentType: String,
        configuration: StorageConfiguration,
        progress: StorageProgressListener?
    ) async throws -> StoredFile {
        lock.withLock {
            storedUploads.append(
                StorageUploadRecord(
                    source: source,
                    objectKey: objectKey,
                    contentType: contentType,
                    configuration: configuration,
                    hasProgress: progress != nil
                )
            )
        }
        return StoredFile(
            url: URL(string: "https://upload.example.com/file")!,
            objectKey: objectKey,
            etag: "etag"
        )
    }

    func download(
        remoteURL: URL,
        destinationURL: URL,
        progress: StorageProgressListener?
    ) async throws -> DownloadedFile {
        lock.withLock {
            storedDownloads.append(
                StorageDownloadRecord(
                    remoteURL: remoteURL,
                    destinationURL: destinationURL,
                    hasProgress: progress != nil
                )
            )
        }
        return DownloadedFile(fileURL: destinationURL, byteCount: 100)
    }
}
