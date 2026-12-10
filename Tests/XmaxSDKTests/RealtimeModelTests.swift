//
//  RealtimeModelTests.swift
//  XmaxSDK
//  Repo: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/WengYuehTing
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import XCTest
@_spi(RTCAdapter) @testable import XmaxSDK

final class RealtimeModelTests: XCTestCase {
    func testSupportedRealtimeModels() {
        XCTAssertEqual(RealtimeModel.allCases, [.x2_1, .x2_1_flash, .x2_2, .x2_2_flash])
        XCTAssertEqual(RealtimeModel.allCases.map(\.rawValue), ["x2.1", "x2.1-flash", "x2.2", "x2.2-flash"])
        for model in RealtimeModel.allCases {
            XCTAssertEqual(RealtimeModel(rawValue: model.rawValue), model)
        }
        XCTAssertNil(RealtimeModel(rawValue: "x2.0"))
        XCTAssertNil(RealtimeModel(rawValue: "x2.1.1-preview-cn"))
        XCTAssertNil(RealtimeModel(rawValue: "x2.1.1-preview-us"))
    }

    func testX21ModelCameraFormats() {
        let model = RealtimeModel.x2_1
        XCTAssertEqual(model.displayName, "X2.1")
        XCTAssertEqual(model.defaultFrameRate, 30)
        XCTAssertEqual(model.minimumInputPixels, 200000)
        XCTAssertEqual(model.maximumInputPixels, 2100000)
        XCTAssertEqual(model.inputSizeAlignment, 32)
        XCTAssertEqual(model.defaultCameraVideoFormat, RealtimeVideoFormat(width: 1920, height: 1080, fps: 30))
        XCTAssertEqual(model.supportedVideoFormats, [
            RealtimeVideoFormat(width: 1920, height: 1080, fps: 30),
            RealtimeVideoFormat(width: 1080, height: 1920, fps: 30),
            RealtimeVideoFormat(width: 1408, height: 1408, fps: 30),
            RealtimeVideoFormat(width: 1152, height: 1536, fps: 30),
            RealtimeVideoFormat(width: 1536, height: 1152, fps: 30)
        ])
    }

    func testX21FlashCameraFormatsAndInputLimits() {
        let model = RealtimeModel.x2_1_flash
        XCTAssertEqual(model.rawValue, "x2.1-flash")
        XCTAssertEqual(model.displayName, "X2.1-Flash")
        XCTAssertEqual(model.defaultFrameRate, 30)
        XCTAssertEqual(model.minimumInputPixels, 200000)
        XCTAssertEqual(model.maximumInputPixels, 921600)
        XCTAssertEqual(model.inputSizeAlignment, 32)
        XCTAssertEqual(model.defaultCameraVideoFormat, RealtimeVideoFormat(width: 1280, height: 704, fps: 30))
        XCTAssertEqual(model.supportedVideoFormats, [
            RealtimeVideoFormat(width: 704, height: 1280, fps: 30),
            RealtimeVideoFormat(width: 1280, height: 704, fps: 30),
            RealtimeVideoFormat(width: 960, height: 960, fps: 30),
            RealtimeVideoFormat(width: 1024, height: 768, fps: 30),
            RealtimeVideoFormat(width: 768, height: 1024, fps: 30)
        ])
    }

    func testX22ModelUsesStandardFormatsAndInputLimits() {
        let model = RealtimeModel.x2_2
        XCTAssertEqual(model.rawValue, "x2.2")
        XCTAssertEqual(model.displayName, "X2.2")
        XCTAssertEqual(model.supportedVideoFormats, RealtimeModel.x2_1.supportedVideoFormats)
        XCTAssertEqual(model.maximumInputPixels, 2_100_000)
        XCTAssertEqual(model.defaultCameraVideoFormat, RealtimeVideoFormat(width: 1920, height: 1080, fps: 30))
        XCTAssertEqual(RealtimeConfiguration(model: model).model, model)
    }

    func testX22FlashModelUsesFlashFormatsAndInputLimits() {
        let model = RealtimeModel.x2_2_flash
        XCTAssertEqual(model.rawValue, "x2.2-flash")
        XCTAssertEqual(model.displayName, "X2.2-Flash")
        XCTAssertEqual(model.supportedVideoFormats, RealtimeModel.x2_1_flash.supportedVideoFormats)
        XCTAssertEqual(model.maximumInputPixels, 921_600)
        XCTAssertEqual(model.defaultCameraVideoFormat, RealtimeVideoFormat(width: 1280, height: 704, fps: 30))
        XCTAssertEqual(RealtimeConfiguration(model: model).model, model)
    }

    func testAllModelsKeepFrameRateAlignmentAndInputBounds() {
        for model in RealtimeModel.allCases {
            XCTAssertEqual(model.minimumInputPixels, 200_000)
            XCTAssertEqual(model.inputSizeAlignment, 32)
            XCTAssertEqual(model.defaultFrameRate, 30)
            XCTAssertTrue(model.supportedVideoFormats.contains(model.defaultCameraVideoFormat))
            for format in model.supportedVideoFormats {
                XCTAssertEqual(format.fps, 30)
                XCTAssertTrue((model.minimumInputPixels...model.maximumInputPixels).contains(format.width * format.height))
            }
        }
    }

    func testCameraRatiosResolveToEachModelsDimensions() throws {
        let standard = [[1920, 1080], [1080, 1920], [1408, 1408], [1152, 1536], [1536, 1152]]
        let flash = [[1280, 704], [704, 1280], [960, 960], [768, 1024], [1024, 768]]
        let cases: [(RealtimeModel, [[Int]])] = [
            (.x2_1, standard), (.x2_1_flash, flash), (.x2_2, standard), (.x2_2_flash, flash)
        ]
        XCTAssertEqual(RealtimeCameraRatio.allCases.count, 5)
        for (model, expected) in cases {
            let formats = try RealtimeCameraRatio.allCases.map(model.resolveCameraFormat)
            XCTAssertEqual(formats.map { [$0.width, $0.height, $0.fps] }, expected.map { $0 + [30] })
        }
    }

    func testContextNormalizesPromptAndReferencePath() {
        XCTAssertEqual(
            RealtimeContext(
                prompt: "  animate this  ",
                referencePath: "  /image.png  "
            ),
            RealtimeContext(
                prompt: "animate this",
                referencePath: "/image.png"
            )
        )
        XCTAssertNil(
            RealtimeContext(prompt: "prompt", referencePath: " \n ")
                .referencePath
        )
    }

    func testVideoFormatRequiresPositiveEvenDimensions() throws {
        XCTAssertNoThrow(
            try RealtimeVideoFormat(width: 720, height: 1280, fps: 30)
                .validate()
        )

        XCTAssertThrowsError(
            try RealtimeVideoFormat(width: 721, height: 1280, fps: 30)
                .validate()
        ) { error in
            XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
        }
        XCTAssertThrowsError(
            try RealtimeVideoFormat(width: 720, height: 1280, fps: 0)
                .validate()
        ) { error in
            XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
        }
    }

    func testVideoTrackUpdatesReadableMetadata() {
        let emptyTrack = RealtimeVideoTrack(id: "empty-track")
        let track = RealtimeVideoTrack(
            id: "track-1",
            videoFormat: RealtimeVideoFormat(
                width: 720,
                height: 1280,
                fps: 30
            ),
            device: CameraDevice(id: "front", name: "Front Camera", isDefault: true, position: .front)
        )
        XCTAssertEqual(track.position, .front)

        track.updateVideoFormat(
            RealtimeVideoFormat(
                width: 1080,
                height: 1920,
                fps: 24
            )
        )
        let replacement = CameraDevice(id: "back", name: "Back Camera", isDefault: false, position: .back)
        track.updateDevice(replacement)
        XCTAssertEqual(track.device, replacement)

        XCTAssertEqual(track.id, "track-1")
        XCTAssertEqual(
            track.videoFormat,
            RealtimeVideoFormat(width: 1080, height: 1920, fps: 24)
        )
        XCTAssertEqual(track.position, .back)
        XCTAssertNil(emptyTrack.videoFormat)
        XCTAssertNil(emptyTrack.position)
    }

    func testRealtimeEnumRawValuesMatchCrossPlatformContract() {
        XCTAssertEqual(RealtimeModel.x2_1.rawValue, "x2.1")
        XCTAssertEqual(RealtimeConnectionState.generating.rawValue, "Generating")
        XCTAssertEqual(RealtimeNetworkQualityLevel.veryBad.rawValue, "VeryBad")
        XCTAssertEqual(RealtimePerformanceStatus.recovered.rawValue, "Recovered")
    }
}
