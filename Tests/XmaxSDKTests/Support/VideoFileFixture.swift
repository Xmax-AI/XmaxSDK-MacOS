//
//  VideoFileFixture.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import AVFoundation
import CoreVideo
import XCTest

/// Generates small changing-color videos with optional PCM for native decoding tests.
@MainActor
enum VideoFileFixture {
    static func make(
        frameCount: Int = 12,
        audio: Bool = true,
        audioFrameCount: Int? = nil,
        audioChannels: AVAudioChannelCount = 1,
        audioValue: Int16 = 1000,
        transform: CGAffineTransform = .identity,
        fps: Int = 30,
        fileType: AVFileType = .mov,
        duration: CMTime? = nil
    ) async throws -> URL {
        let suffix = fileType == .mp4 ? "mp4" : "mov"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xmax-video-\(UUID().uuidString).\(suffix)")
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        if let duration { writer.movieTimeScale = duration.timescale }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48
        ])
        video.transform = transform
        if let duration { video.mediaTimeScale = duration.timescale }
        writer.add(video)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48
        ])
        let audioSettings: [String: Any] = fileType == .mp4 ? [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: Int(audioChannels), AVEncoderBitRateKey: 64_000
        ] : [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: Int(audioChannels),
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let sound = audio ? AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings) : nil
        if let sound { writer.add(sound) }
        guard writer.startWriting() else { throw try XCTUnwrap(writer.error) }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<frameCount {
            try await ready(video, writer: writer)
            let pixels = try pixel(red: UInt8(20 + index * 200 / max(1, frameCount - 1)))
            XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(index), timescale: CMTimeScale(fps))))
            if let sound, index < (audioFrameCount ?? frameCount) {
                try await ready(sound, writer: writer)
                let sample = try AudioSampleBufferFactory.make(
                    count: 48_000 / fps,
                    timestamp: CMTime(value: Int64(index * (48_000 / fps)), timescale: 48_000),
                    channels: audioChannels,
                    value: audioValue
                )
                XCTAssertTrue(sound.append(sample))
            }
        }
        writer.endSession(atSourceTime: duration ?? CMTime(value: Int64(frameCount), timescale: CMTimeScale(fps)))
        video.markAsFinished()
        sound?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw try XCTUnwrap(writer.error) }
        return url
    }

    private static func ready(_ input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw try XCTUnwrap(writer.error) }
            guard ContinuousClock.now < deadline else { throw FixtureError.timeout }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private static func pixel(red: UInt8) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &result), kCVReturnSuccess)
        let pixels = try XCTUnwrap(result)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        for y in 0..<48 {
            for x in 0..<64 {
                let position = y * CVPixelBufferGetBytesPerRow(pixels) + x * 4
                base[position] = 5
                base[position + 1] = 10
                base[position + 2] = red
                base[position + 3] = 255
            }
        }
        return pixels
    }

    private enum FixtureError: Error { case timeout }
}
