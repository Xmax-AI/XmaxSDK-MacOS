//
//  GenerationSizingTests.swift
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

final class GenerationSizingTests: XCTestCase {
    func testInterpolationPixelLimitIncludes900000AndScalesLargerFrames() throws {
        XCTAssertTrue(MediaService.supportsFrameInterpolationSize(CGSize(width: 1000, height: 899)))
        XCTAssertTrue(MediaService.supportsFrameInterpolationSize(CGSize(width: 1000, height: 900)))
        XCTAssertFalse(MediaService.supportsFrameInterpolationSize(CGSize(width: 1000, height: 901)))

        let service = MediaService()
        let withinLimit = CGSize(width: 1000, height: 896)
        XCTAssertEqual(try service.resolveTargetSize(
            withinLimit,
            maximumSize: withinLimit,
            frameInterpolationEnabled: true
        ), withinLimit)

        let source = CGSize(width: 1000, height: 904)
        let target = try service.resolveTargetSize(
            source,
            maximumSize: source,
            frameInterpolationEnabled: true
        )
        XCTAssertLessThanOrEqual(target.width * target.height, 900000)
        XCTAssertTrue(Int(target.width).isMultiple(of: 4))
        XCTAssertTrue(Int(target.height).isMultiple(of: 4))
        XCTAssertEqual(try service.resolveTargetSize(
            source,
            maximumSize: source,
            frameInterpolationEnabled: false
        ), source)
    }

    func testCappedMediaSizeBecomesUplinkBaselineWithoutChangingGenerationBucket() throws {
        let service = MediaService()
        let mediaSize = try service.resolveMediaSize(CGSize(width: 3840, height: 2160), source: .video)
        let baseline = RealtimeVideoFormat(width: Int(mediaSize.width), height: Int(mediaSize.height), fps: 30)

        XCTAssertEqual(mediaSize, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(QualityVideoFormat.resolve(baseline, level: .l2, downlink: false).size, CGSize(width: 1728, height: 972))
        XCTAssertEqual(QualityVideoFormat.resolve(baseline, level: .l5, downlink: false).size, CGSize(width: 960, height: 540))
        XCTAssertEqual(try service.resolveGenerationSize(mediaSize), CGSize(width: 1920, height: 1080))
    }

    func testGenerationCanvasUsesNearestBucketWithoutValidatingMediaAsBucket() throws {
        let service = MediaService()
        let cases = [
            (CGSize(width: 3840, height: 2160), CGSize(width: 1920, height: 1080)),
            (CGSize(width: 2160, height: 3840), CGSize(width: 1080, height: 1920)),
            (CGSize(width: 640, height: 640), CGSize(width: 1408, height: 1408)),
            (CGSize(width: 480, height: 640), CGSize(width: 1152, height: 1536)),
            (CGSize(width: 640, height: 480), CGSize(width: 1536, height: 1152))
        ]
        for (source, expected) in cases {
            XCTAssertEqual(try service.resolveGenerationSize(source), expected)
            XCTAssertEqual(try service.resolveMediaSize(expected, source: .camera), expected)
        }
        XCTAssertThrowsError(try service.resolveMediaSize(CGSize(width: 1024, height: 1920), source: .camera))
        XCTAssertThrowsError(try service.resolveGenerationSize(.zero))
    }

    func testFlashUsesItsCameraBucketsForGenerationAndCapsOtherInputs() throws {
        let service = MediaService(model: .x2_1_flash)
        for format in service.model.supportedVideoFormats {
            let size = format.size
            XCTAssertEqual(try service.resolveMediaSize(size, source: .camera), size)
            let largeInput = CGSize(width: size.width * 2, height: size.height * 2)
            for source in [RealtimeMediaSource.image, .video, .external] {
                let input = try service.resolveMediaSize(largeInput, source: source)
                XCTAssertLessThanOrEqual(input.width * input.height, 921600)
                XCTAssertEqual(try service.resolveGenerationSize(input), size)
            }
        }
        XCTAssertThrowsError(
            try service.resolveMediaSize(CGSize(width: 1920, height: 1080), source: .camera)
        ) { error in
            XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
        }
    }

    func testInterpolationAndNetworkLimitsAreCombinedNotMultiplied() throws {
        let baseline = RealtimeVideoFormat(width: 1024, height: 1920, fps: 30)
        let limit = try targetFormat(baseline, level: .l1, interpolation: true).size
        XCTAssertEqual(limit, CGSize(width: 672, height: 1260))
        let expected = [limit, limit, limit, CGSize(width: 608, height: 1140), CGSize(width: 512, height: 960)]
        for level in RealtimeQualityLevel.allCases {
            let format = try targetFormat(baseline, level: level, interpolation: true)
            XCTAssertEqual(format.size, expected[level.rawValue - 1])
            XCTAssertLessThanOrEqual(format.width * format.height, 900000)
            XCTAssertEqual(format.width * baseline.height, format.height * baseline.width)
        }
        let disabled = try targetFormat(baseline, level: .l4, interpolation: false)
        XCTAssertEqual(disabled.size, CGSize(width: 608, height: 1140))
        XCTAssertEqual(try targetFormat(baseline, level: .l1, interpolation: false).size, baseline.size)
    }

    func testReturnSizeUsesVideoSourceNotGenerationCanvas() throws {
        let source = RealtimeVideoFormat(width: 1008, height: 1792, fps: 30)
        let service = MediaService()
        let canvas = try service.resolveGenerationSize(source.size)
        XCTAssertEqual(canvas, CGSize(width: 1080, height: 1920))
        let normal = try targetFormat(source, level: .l2, interpolation: false)
        XCTAssertEqual(normal.size, CGSize(width: 900, height: 1600))
        let interpolated = try targetFormat(source, level: .l2, interpolation: true)
        XCTAssertEqual(interpolated.size, CGSize(width: 684, height: 1216))
        XCTAssertEqual(interpolated.width * 16, interpolated.height * 9)
    }

    func testUplinkAndReturnSizeBothFallBackToFourAlignment() throws {
        let source = RealtimeVideoFormat(width: 802, height: 600, fps: 30)
        let target = try targetFormat(source, level: .l1, interpolation: false)
        XCTAssertEqual(target.size, CGSize(width: 800, height: 600))
        XCTAssertEqual(QualityVideoFormat.resolve(source, level: .l1, downlink: false).size, CGSize(width: 800, height: 600))
    }

    func testReturnSizeRemainsAlignedAndWithinLimitsAcrossTiersAndOrientations() throws {
        let sizes = [(720, 1280), (832, 1472), (1024, 1920), (1922, 1080), (802, 600), (160, 120)]
        for (width, height) in sizes {
            for (w, h) in [(width, height), (height, width)] {
                let source = RealtimeVideoFormat(width: w, height: h, fps: 30)
                for level in RealtimeQualityLevel.allCases {
                    let network = QualityVideoFormat.resolveDownlinkMaximumSize(source, level: level)
                    for interpolation in [false, true] {
                        let target = try targetFormat(source, level: level, interpolation: interpolation)
                        XCTAssertTrue(target.width.isMultiple(of: 4))
                        XCTAssertTrue(target.height.isMultiple(of: 4))
                        XCTAssertGreaterThanOrEqual(target.width, 4)
                        XCTAssertGreaterThanOrEqual(target.height, 4)
                        XCTAssertLessThanOrEqual(Double(target.width), network.width)
                        XCTAssertLessThanOrEqual(Double(target.height), network.height)
                        XCTAssertLessThanOrEqual(target.width, source.width)
                        XCTAssertLessThanOrEqual(target.height, source.height)
                        let ratioError = abs(Double(target.width) * Double(h) / (Double(target.height) * Double(w)) - 1)
                        XCTAssertLessThan(ratioError, 0.01)
                        if interpolation {
                            XCTAssertLessThanOrEqual(target.width * target.height, 900000)
                        }
                    }
                }
            }
        }
    }

    func testReturnSizeRejectsDimensionsThatCannotFitFourPixels() {
        for size in [(2, 600), (600, 2)] {
            let source = RealtimeVideoFormat(width: size.0, height: size.1, fps: 30)
            XCTAssertThrowsError(try targetFormat(source, level: .l1, interpolation: false)) { error in
                XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
            }
        }
    }
    func testLowerTierWithinBudgetDoesNotShrinkForInterpolation() throws {
        let source = RealtimeVideoFormat(width: 1922, height: 1080, fps: 30)
        for level in [RealtimeQualityLevel.l4, .l5] {
            let plain = try targetFormat(source, level: level, interpolation: false)
            let interpolated = try targetFormat(source, level: level, interpolation: true)
            XCTAssertEqual(plain.size, interpolated.size)
        }
    }

    func testDownlinkBoundsRemainUnalignedUntilTargetSizeResolution() throws {
        let source = RealtimeVideoFormat(width: 1024, height: 1920, fps: 30)
        let bounds = QualityVideoFormat.resolveDownlinkMaximumSize(source, level: .l2)
        XCTAssertEqual(bounds.width, 921.6, accuracy: 0.0001)
        XCTAssertEqual(bounds.height, 1728, accuracy: 0.0001)
        XCTAssertEqual(try targetFormat(source, level: .l2, interpolation: false).size, CGSize(width: 896, height: 1680))
    }

    func testUplinkTiersPreserveMinimumAreaAndFourPixelAlignment() throws {
        let minimum = 200000
        XCTAssertEqual(RealtimeModel.x2_1.minimumInputPixels, minimum)
        for (width, height) in [(1024, 1920), (1920, 1024), (1000, 600), (640, 480), (448, 448), (500, 400)] {
            let baseline = RealtimeVideoFormat(width: width, height: height, fps: 30)
            for level in RealtimeQualityLevel.allCases {
                let uplink = QualityVideoFormat.resolve(baseline, level: level, downlink: false, minimumInputPixels: minimum)
                XCTAssertGreaterThanOrEqual(uplink.width * uplink.height, minimum)
                XCTAssertLessThanOrEqual(uplink.width, width)
                XCTAssertLessThanOrEqual(uplink.height, height)
                XCTAssertTrue(uplink.width.isMultiple(of: 4))
                XCTAssertTrue(uplink.height.isMultiple(of: 4))
            }
        }
        let baseline = RealtimeVideoFormat(width: 1024, height: 1920, fps: 30)
        let expected = [(1024, 1920, 30), (896, 1680, 24), (768, 1440, 24), (608, 1140, 20), (512, 960, 16)]
        for (index, size) in expected.enumerated() {
            let format = QualityVideoFormat.resolve(baseline, level: try XCTUnwrap(RealtimeQualityLevel(rawValue: index + 1)), downlink: false, minimumInputPixels: minimum)
            XCTAssertEqual(format.size, CGSize(width: size.0, height: size.1))
            XCTAssertEqual(format.fps, size.2)
        }
        let small = RealtimeVideoFormat(width: 640, height: 480, fps: 30)
        let downlink = QualityVideoFormat.resolve(small, level: .l5, downlink: true, minimumInputPixels: minimum)
        XCTAssertLessThan(downlink.width * downlink.height, minimum)
    }

    func testQualityControllerRetainsModelMinimumAfterDowngrading() throws {
        let name = "XmaxSizingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = QualityController(rtcManager: RtcManagingStub(), historyDefaults: defaults)
        for model in RealtimeModel.allCases {
            let initial = controller.prepareQuality(
                baseline: RealtimeVideoFormat(width: 640, height: 480, fps: 30), model: model.rawValue,
                minimumInputPixels: model.minimumInputPixels, isAdaptiveQualityEnabled: true
            )
            XCTAssertEqual(initial.minimumInputPixels, 200000)
            controller.completeQuality(downlink: false, level: .l5, success: true)
            controller.completeQuality(downlink: true, level: .l5, success: true)
            let configuration = try XCTUnwrap(controller.qualityConfiguration)
            XCTAssertEqual(configuration.minimumInputPixels, 200000)
            XCTAssertEqual(configuration.uplink.size, CGSize(width: 528, height: 396))
            XCTAssertEqual(configuration.downlinkLevel, .l5)
            let downlink = QualityVideoFormat.resolveDownlinkMaximumSize(configuration.baseline, level: configuration.downlinkLevel)
            XCTAssertLessThan(downlink.width * downlink.height, 200000)
        }
    }

    func testGenerationSizeDispatchesToCustomMediaService() throws {
        let expected = CGSize(width: 1280, height: 720)
        let service: any MediaServicing = MediaServicingStub(resolvedSize: expected, resolvedGenerationSize: expected)
        XCTAssertEqual(try service.resolveGenerationSize(CGSize(width: 1920, height: 1080)), expected)
    }

    private func targetFormat(_ baseline: RealtimeVideoFormat, level: RealtimeQualityLevel, interpolation: Bool) throws -> RealtimeVideoFormat {
        let maximumSize = QualityVideoFormat.resolveDownlinkMaximumSize(baseline, level: level)
        let target = try MediaService().resolveTargetSize(
            baseline.size,
            maximumSize: maximumSize,
            frameInterpolationEnabled: interpolation
        )
        return QualityVideoFormat.resolve(baseline, level: level, downlink: true)
            .resized(width: Int(target.width), height: Int(target.height))
    }

}
