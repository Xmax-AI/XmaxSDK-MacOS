//
//  VideoFileSourceTests.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import AVFoundation
import XCTest
@_spi(RTCAdapter) @testable import XmaxSDK

@MainActor
final class VideoFileSourceTests: XCTestCase {
    func testOriginalMediaTimebaseCoversTheEntireVideoComposition() async throws {
        let file = try await VideoFileFixture.make(
            frameCount: 6, audio: false,
            duration: CMTime(value: 11_521, timescale: 57_600)
        )
        defer { try? FileManager.default.removeItem(at: file) }
        let duration = try await AVURLAsset(url: file).load(.duration)
        let rounded = CMTime(seconds: duration.seconds, preferredTimescale: 600_000)
        XCTAssertLessThan(CMTimeCompare(rounded, duration), 0, "The fixture must expose truncation of the source timebase")
        let source = try await makeSource(file)
        let sink = FileFrameRecorder(format: source.videoFormat)
        try await source.start(sink: sink)
        try await waitUntil { !sink.videos.isEmpty }
        await source.stop()
        XCTAssertTrue(sink.errors.isEmpty)
    }

    func testShortAudioTrackPadsTheLastPacketAndKeepsLoopBoundariesContinuous() async throws {
        let file = try await VideoFileFixture.make(frameCount: 8, audioFrameCount: 5)
        defer { try? FileManager.default.removeItem(at: file) }
        let frames = try await recordFileAudio(file, count: 55).frames
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $1.timestampUs - $0.timestampUs == 10_000 })
        for start in [0, 27] {
            let data = frames[start..<(start + 27)].reduce(into: Data()) { $0.append($1.data) }
            let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            XCTAssertEqual(samples.count, 27 * 480)
            XCTAssertTrue(samples.prefix(8000).allSatisfy { $0 == 1000 })
            XCTAssertTrue(samples.dropFirst(8000).allSatisfy { $0 == 0 })
        }
    }

    func testIdenticalStereoChannelsRetainTheirLevelWithoutClipping() async throws {
        let file = try await VideoFileFixture.make(audioChannels: 2, audioValue: 26_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let frames = try await recordFileAudio(file, count: 5).frames
        let samples = frames[2].data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertEqual(try XCTUnwrap(samples.max()), 26_000, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(samples.min()), 26_000, accuracy: 2)
    }

    func testMP4AACAudioUsesCompletePacketsWithoutBurstingPlayback() async throws {
        let file = try await VideoFileFixture.make(fileType: .mp4)
        defer { try? FileManager.default.removeItem(at: file) }
        let audio = try await recordFileAudio(file, count: 21, loop: false)
        XCTAssertTrue(audio.frames.allSatisfy { $0.data.count == 960 })
        XCTAssertGreaterThan(audio.frames.last!.timestampUs - audio.frames.first!.timestampUs, 180_000)
        XCTAssertGreaterThan(audio.hostTimes.last! - audio.hostTimes.first!, 100_000_000)
    }

    func testHighFrameRateFileIsSampledAtTheModelDefaultFrameRate() async throws {
        let file = try await VideoFileFixture.make(frameCount: 30, audio: false, fps: 60)
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = try await VideoFileDecoder.prepare(
            fileURL: file, includeAudio: false,
            mediaService: MediaServicingStub(resolvedSize: CGSize(width: 64, height: 48))
        )
        XCTAssertEqual(decoder.videoFormat.fps, 30)
        let sink = FileFrameRecorder(format: decoder.videoFormat)
        try await decoder.play(loop: false, video: { frame in
            if case .pixelBuffer(let pixels) = frame.storage { sink.pushVideo(pixels, timestampUs: frame.timestampUs) }
        }, audio: { _ in XCTFail("Audio was disabled") })
        XCTAssertGreaterThan(sink.videos.count, 5)
        XCTAssertLessThanOrEqual(sink.videos.count, 16)
        XCTAssertTrue(zip(sink.videos, sink.videos.dropFirst()).allSatisfy { $1.timestamp - $0.timestamp >= 33_332 })
    }

    func testPreparationPausesFirstFrameAndPlaybackPauseAndRestartRetainTimeline() async throws {
        let file = try await VideoFileFixture.make(frameCount: 18)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try await makeSource(file, loop: false)
        let sink = FileFrameRecorder(format: source.videoFormat)
        try await source.start(sink: sink)
        try await waitUntil { sink.videos.count >= 4 }
        XCTAssertLessThan(sink.videos.map(\.red).max()! - sink.videos.map(\.red).min()!, 3)
        XCTAssertTrue(sink.audios.isEmpty)
        let initialRed = try XCTUnwrap(sink.videos.first).red

        try await source.play()
        try await waitUntil { sink.videos.contains { $0.red > initialRed + 50 } && sink.audios.count > 8 }
        await source.pause()
        let paused = try XCTUnwrap(sink.videos.last).red
        let pausedCount = sink.videos.count
        let audioCount = sink.audios.count
        try await waitUntil { sink.videos.count >= pausedCount + 3 }
        XCTAssertTrue(sink.videos.dropFirst(pausedCount).allSatisfy { abs($0.red - paused) < 3 })
        XCTAssertEqual(sink.audios.count, audioCount)

        let restarted = sink.videos.count
        try await source.play()
        try await waitUntil { sink.videos.count > restarted + 2 }
        XCTAssertEqual(sink.videos[restarted].red, initialRed, accuracy: 3)
        await source.stop()
        await source.stop()
        let stopped = sink.videos.count
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(sink.videos.count, stopped)
        assertTimeline(sink)
        XCTAssertTrue(sink.errors.isEmpty)
    }

    func testHighPriorityPlaybackCancellationDrainsBothReadersBeforeRestart() async throws {
        let file = try await VideoFileFixture.make(frameCount: 18)
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = try await VideoFileDecoder.prepare(
            fileURL: file, includeAudio: true,
            mediaService: MediaServicingStub(resolvedSize: CGSize(width: 64, height: 48))
        )

        for _ in 0..<3 {
            let sink = FileFrameRecorder(format: decoder.videoFormat)
            let playback = Task.detached(priority: .high) {
                try await decoder.play(loop: true, video: { frame in
                    if case .pixelBuffer(let pixels) = frame.storage {
                        sink.pushVideo(pixels, timestampUs: frame.timestampUs)
                    }
                }, audio: { sink.pushFileAudio($0) })
            }
            do {
                try await waitUntil { sink.videos.count >= 3 && sink.audios.count >= 6 }
            } catch {
                playback.cancel()
                _ = await playback.result
                throw error
            }
            playback.cancel()
            do {
                try await playback.value
                XCTFail("Expected playback cancellation")
            } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }

            let videos = sink.videos.count
            let audios = sink.audios.count
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(sink.videos.count, videos)
            XCTAssertEqual(sink.audios.count, audios)
            XCTAssertEqual(try XCTUnwrap(sink.videos.first).red, 20, accuracy: 3)
        }
    }

    func testLoopingUsesOneAudioVideoClockWithoutResettingTimestamps() async throws {
        let file = try await VideoFileFixture.make(frameCount: 9)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try await makeSource(file, loop: true)
        let sink = FileFrameRecorder(format: source.videoFormat)
        try await source.start(sink: sink)
        try await source.play()
        try await waitUntil {
            zip(sink.videos, sink.videos.dropFirst()).filter { $0.red > $1.red + 50 }.count >= 2
                && sink.audios.count > 45
        }
        await source.stop()
        assertTimeline(sink)
        let audio = try XCTUnwrap(sink.audios.first)
        let video = try XCTUnwrap(sink.videos.first)
        XCTAssertLessThan(abs(audio.timestamp - video.timestamp), 100_000)
        XCTAssertTrue(sink.audios.allSatisfy { $0.samples == 480 })
        XCTAssertLessThan(sink.audios.last!.timestamp - audio.timestamp, 2_500_000)
        XCTAssertTrue(sink.errors.isEmpty)
    }

    func testNonLoopingVideoRetainsLastFrameAndStopsFileAudio() async throws {
        let file = try await VideoFileFixture.make(frameCount: 6)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try await makeSource(file, loop: false)
        let sink = FileFrameRecorder(format: source.videoFormat)
        try await source.start(sink: sink)
        try await source.play()
        try await waitUntil { sink.videos.count >= 13 }
        let tail = sink.videos.suffix(4).map(\.red)
        XCTAssertGreaterThan(tail.min()!, 170)
        XCTAssertLessThan(tail.max()! - tail.min()!, 3)
        let count = sink.audios.count
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(sink.audios.count, count)
        await source.stop()
        XCTAssertTrue(sink.errors.isEmpty)
    }

    func testDisabledAndMissingAudioProduceVideoWithoutAudio() async throws {
        for (audio, includeAudio) in [(true, false), (false, true)] {
            let file = try await VideoFileFixture.make(frameCount: 6, audio: audio)
            let source = try await makeSource(file, loop: false, includeAudio: includeAudio)
            XCTAssertFalse(source.hasAudio)
            let sink = FileFrameRecorder(format: source.videoFormat)
            try await source.start(sink: sink)
            try await source.play()
            try await waitUntil { sink.videos.contains { $0.red > 100 } }
            await source.stop()
            XCTAssertTrue(sink.audios.isEmpty)
            XCTAssertTrue(sink.errors.isEmpty)
            try FileManager.default.removeItem(at: file)
        }
    }

    func testDisplayTransformAndModelSizingPreservePortraitOrientation() async throws {
        let file = try await VideoFileFixture.make(audio: false, transform: CGAffineTransform(
            a: 0, b: 1, c: -1, d: 0, tx: 48, ty: 0
        ))
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = try await VideoFileDecoder.prepare(fileURL: file, includeAudio: true, mediaService: MediaService(model: .x2_2))
        XCTAssertEqual(decoder.videoFormat.width * 4, decoder.videoFormat.height * 3)
        XCTAssertEqual(decoder.videoFormat.fps, 30)
        let first = try await decoder.firstFrame()
        XCTAssertEqual(first.format.width, decoder.videoFormat.width)
        XCTAssertEqual(first.format.height, decoder.videoFormat.height)
        XCTAssertFalse(decoder.hasAudio)
    }

    func testInvalidFilesAreRejectedAndCancellationDoesNotStartDelivery() async throws {
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("invalid-\(UUID()).mov")
        try Data("invalid video".utf8).write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }
        for file in [bad, bad.appendingPathExtension("missing"), URL(string: "https://example.com/video.mp4")!] {
            do {
                _ = try await makeSource(file)
                XCTFail("Expected invalid file rejection")
            } catch {
                XCTAssertEqual((error as? XmaxError)?.code, .mediaError)
            }
        }
        let file = try await VideoFileFixture.make()
        defer { try? FileManager.default.removeItem(at: file) }
        let task = Task { try await self.makeSource(file) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancelled file preparation")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    }

    func testDecodeFailureIsReportedOnceAndStopInvalidatesLatePlayback() async throws {
        let file = try await VideoFileFixture.make()
        let source = try await makeSource(file)
        let sink = FileFrameRecorder(format: source.videoFormat)
        try await source.start(sink: sink)
        try FileManager.default.removeItem(at: file)
        try await source.play()
        try await waitUntil { !sink.errors.isEmpty }
        XCTAssertEqual(sink.errors.count, 1)
        await source.stop()
        do {
            try await source.play()
            XCTFail("Stopped playback must not restart")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    }

    private func recordFileAudio(_ file: URL, count: Int, loop: Bool = true) async throws -> FileAudioRecorder {
        let source = try await makeSource(file, loop: loop)
        XCTAssertTrue(source.hasAudio)
        let audio = FileAudioRecorder()
        let controller = ExternalVideoController(
            rtcManager: RtcManagingStub(),
            mediaService: MediaServicingStub(resolvedSize: CGSize(width: 64, height: 48)),
            videoFrameListener: { _ in },
            audioFrameListener: { audio.append($0) },
            errorListener: { XCTFail("Unexpected file input error: \($0)") }
        )
        _ = try await controller.create(source: source)
        do {
            try await source.play()
            try await waitUntil { audio.frames.count >= count }
        } catch {
            await controller.stop()
            throw error
        }
        await controller.stop()
        return audio
    }

    private func makeSource(_ file: URL, loop: Bool = true, includeAudio: Bool = true) async throws -> VideoFileSource {
        try await VideoFileSource.prepare(
            fileURL: file, loop: loop, includeAudio: includeAudio,
            mediaService: MediaServicingStub(resolvedSize: CGSize(width: 64, height: 48))
        )
    }

    private func assertTimeline(_ sink: FileFrameRecorder, file: StaticString = #filePath, line: UInt = #line) {
        let videos = sink.videos.map(\.timestamp)
        XCTAssertTrue(zip(videos, videos.dropFirst()).allSatisfy { $0 < $1 }, file: file, line: line)
        let audios = sink.audios.map(\.timestamp)
        XCTAssertTrue(zip(audios, audios.dropFirst()).allSatisfy { $0 < $1 }, file: file, line: line)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw TestFailure.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private enum TestFailure: Error { case timeout }
}

private final class FileFrameRecorder: VideoFileFrameSink, @unchecked Sendable {
    struct Video { let timestamp: Int64; let red: Int }
    struct Audio { let timestamp: Int64; let samples: Int }
    let videoFormat: RealtimeVideoFormat
    private let lock = NSLock()
    private var recordedVideo: [Video] = []
    private var recordedAudio: [Audio] = []
    private var failures: [String] = []
    var videos: [Video] { lock.withLock { recordedVideo } }
    var audios: [Audio] { lock.withLock { recordedAudio } }
    var errors: [String] { lock.withLock { failures } }
    var isRequestingFrames: Bool { lock.withLock { failures.isEmpty } }
    init(format: RealtimeVideoFormat) { videoFormat = format }
    func pushVideo(_ pixels: CVPixelBuffer, timestamp: CMTime) {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let red = Int(bytes[CVPixelBufferGetBytesPerRow(pixels) * (CVPixelBufferGetHeight(pixels) / 2) + CVPixelBufferGetWidth(pixels) / 2 * 4 + 2])
        lock.withLock { recordedVideo.append(Video(timestamp: CMTimeConvertScale(timestamp, timescale: 1_000_000, method: .default).value, red: red)) }
    }
    func pushAudio(_ sample: CMSampleBuffer) {
        XCTFail("Decoded file packets must bypass external PCM conversion")
    }
    func pushFileAudio(_ frame: AudioFrame) {
        lock.withLock { recordedAudio.append(Audio(
            timestamp: frame.timestampUs,
            samples: frame.data.count / MemoryLayout<Int16>.size
        )) }
    }
    func reportError(_ error: any Error) { lock.withLock { failures.append(error.localizedDescription) } }
}

private final class FileAudioRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AudioFrame] = []
    private var times: [UInt64] = []
    var frames: [AudioFrame] { lock.withLock { recorded } }
    var hostTimes: [UInt64] { lock.withLock { times } }
    func append(_ frame: AudioFrame) {
        lock.withLock {
            recorded.append(frame)
            times.append(DispatchTime.now().uptimeNanoseconds)
        }
    }
}
