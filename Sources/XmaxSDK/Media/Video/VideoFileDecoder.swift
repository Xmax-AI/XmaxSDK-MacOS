//
//  VideoFileDecoder.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

@preconcurrency import AVFoundation
import CoreVideo
import Foundation

/// Decodes a local video file into oriented video and PCM on a shared playback clock.
struct VideoFileDecoder: Sendable {

    /// The exact interval between successive RTC audio packets, in nanoseconds.
    private static let packetInterval =
        UInt64(AudioFrame.samplesPerFrame) * 1_000_000_000 / UInt64(AudioFrame.sampleRate)

    /// The readable source file.
    let fileURL: URL

    /// The oriented, model-sized video output.
    let videoFormat: RealtimeVideoFormat

    /// Whether file audio is enabled and available.
    let hasAudio: Bool

    /// The file duration on its original media timebase.
    private let duration: CMTime

    /// The transform from encoded pixels to the resolved output canvas.
    private let transform: CGAffineTransform

    /// The number of 10 ms packets covering one playback cycle, including its partial tail.
    private let packetsPerCycle: Int

    /// The loop duration in nanoseconds, aligned to whole packets when audio is enabled.
    private var cycleDuration: UInt64 {
        hasAudio ? UInt64(packetsPerCycle) * Self.packetInterval : UInt64((duration.seconds * 1e9).rounded())
    }

    /// Reads file metadata and resolves the model's output format.
    static func prepare(
        fileURL: URL,
        includeAudio: Bool,
        mediaService: any MediaServicing
    ) async throws -> VideoFileDecoder {
        guard fileURL.isFileURL, FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw failure("A readable local video file is required")
        }
        try Task.checkCancellation()

        let asset = AVURLAsset(url: fileURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw failure("The file does not contain a video track")
        }

        async let naturalSize = track.load(.naturalSize)
        async let preferredTransform = track.load(.preferredTransform)
        async let assetDuration = asset.load(.duration)
        async let audioTracks = asset.loadTracks(withMediaType: .audio)
        let size = try await naturalSize
        let orientation = try await preferredTransform
        let duration = try await assetDuration
        let seconds = duration.seconds
        let audio = try await audioTracks

        let bounds = CGRect(
            origin: .zero,
            size: size
        ).applying(orientation)
        guard bounds.width.isFinite, bounds.height.isFinite,
            bounds.width > 0, bounds.height > 0,
            bounds.width < Double(Int.max), bounds.height < Double(Int.max),
            seconds.isFinite, seconds > 0, seconds < Double(Int64.max) / 1_000_000_000
        else {
            throw failure("The video dimensions or duration are invalid")
        }

        let output = try mediaService.resolveMediaSize(
            CGSize(
                width: bounds.width.rounded(),
                height: bounds.height.rounded()
            ),
            source: .video
        )
        let format = RealtimeVideoFormat(
            width: Int(output.width),
            height: Int(output.height),
            fps: mediaService.model.defaultFrameRate
        )
        try format.validateForGeneration()
        try Task.checkCancellation()

        return VideoFileDecoder(
            fileURL: fileURL,
            videoFormat: format,
            hasAudio: includeAudio && !audio.isEmpty,
            duration: duration,
            transform: orientation
                .concatenating(
                    CGAffineTransform(
                        translationX: -bounds.minX,
                        y: -bounds.minY
                    )
                )
                .concatenating(
                    CGAffineTransform(
                        scaleX: output.width / bounds.width,
                        y: output.height / bounds.height
                    )
                ),
            packetsPerCycle: Int(
                CMTimeConvertScale(
                    duration,
                    timescale: CMTimeScale(AudioFrame.sampleRate / AudioFrame.samplesPerFrame),
                    method: .roundAwayFromZero
                ).value
            )
        )
    }

    /// Decodes the first displayable frame without starting playback.
    func firstFrame() async throws -> VideoFrame {
        let reader = try await makeReader(video: true)
        let sample: CMSampleBuffer?
        do {
            sample = try await reader.next()
        } catch {
            await reader.cancel()
            throw error
        }
        await reader.cancel()

        guard let sample, let pixels = CMSampleBufferGetImageBuffer(sample) else {
            throw Self.failure("The video file produced no frames")
        }
        try Task.checkCancellation()
        return try frame(
            pixels: pixels,
            timestamp: 0
        )
    }

    /// Plays file audio and video at their presentation times, optionally repeating both tracks.
    func play(
        loop: Bool,
        video: @escaping @Sendable (VideoFrame) -> Void,
        audio: @escaping MediaAudioFrameListener
    ) async throws {
        let videoReader = try await makeReader(video: true)
        do {
            let audioReader = hasAudio ? try await makeReader(video: false) : nil
            let origin = DispatchTime.now().uptimeNanoseconds

            try await withThrowingTaskGroup(of: Void.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    try await self.playVideo(
                        reader: videoReader,
                        origin: origin,
                        loop: loop,
                        handler: video
                    )
                }
                if let audioReader {
                    group.addTask {
                        try await self.playAudio(
                            reader: audioReader,
                            origin: origin,
                            loop: loop,
                            handler: audio
                        )
                    }
                }
                while try await group.next() != nil {}
            }
        } catch {
            await videoReader.cancel()
            throw error
        }
    }

    /// Wraps a composed pixel buffer and converts its host timestamp from nanoseconds to microseconds.
    private func frame(
        pixels: CVPixelBuffer,
        timestamp: UInt64
    ) throws -> VideoFrame {
        try VideoFrame(
            format: VideoFormat(
                width: videoFormat.width,
                height: videoFormat.height,
                pixelFormat: .bgra
            ),
            timestampUs: Int64(timestamp / 1_000),
            pixelBuffer: pixels
        )
    }

    /// Opens a reader whose blocking operations run on its decoding queue.
    private func makeReader(
        video: Bool
    ) async throws -> Reader {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: fileURL)
        guard let track = try await asset.loadTracks(withMediaType: video ? .video : .audio).first else {
            throw Self.failure("A required media track is unavailable")
        }

        let reader = try AVAssetReader(asset: asset)
        let output: AVAssetReaderOutput
        if video {
            let composition = AVMutableVideoComposition()
            composition.renderSize = CGSize(
                width: videoFormat.width,
                height: videoFormat.height
            )
            composition.frameDuration = CMTime(
                value: 1,
                timescale: CMTimeScale(videoFormat.fps)
            )

            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            layer.setTransform(
                transform,
                at: .zero
            )
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(
                start: .zero,
                duration: duration
            )
            instruction.layerInstructions = [layer]
            composition.instructions = [instruction]

            let decoded = AVAssetReaderVideoCompositionOutput(
                videoTracks: [track],
                videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
            )
            decoded.videoComposition = composition
            output = decoded
        } else {
            output = try await VideoFileAudio.output(for: track)
        }

        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Self.failure("The media track cannot be decoded") }
        reader.add(output)

        let handle = Reader(
            reader: reader,
            output: output
        )
        do {
            try await handle.start()
            return handle
        } catch {
            await handle.cancel()
            throw error
        }
    }

    /// Schedules composed video frames without accumulating delay across playback cycles.
    private func playVideo(
        reader firstReader: Reader,
        origin: UInt64,
        loop: Bool,
        handler: @escaping @Sendable (VideoFrame) -> Void
    ) async throws {
        var reader = firstReader
        var cycle = 0
        var nextFrame: UInt64 = 0
        let interval = UInt64(1_000_000_000 / videoFormat.fps)

        do {
            repeat {
                var decoded = false
                while let sample = try await reader.next() {
                    try Task.checkCancellation()
                    guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    guard seconds.isFinite, seconds >= 0, seconds < duration.seconds else { continue }
                    decoded = true

                    let target = timestamp(
                        origin: origin,
                        cycle: cycle,
                        seconds: seconds
                    )
                    guard target >= nextFrame else { continue }
                    let now = DispatchTime.now().uptimeNanoseconds
                    if now > target, now - target > interval { continue }

                    try await Self.wait(until: target)
                    try Task.checkCancellation()
                    handler(
                        try frame(
                            pixels: pixels,
                            timestamp: target
                        )
                    )
                    nextFrame = target + interval
                }

                guard decoded else { throw Self.failure("The video file produced no frames") }
                await reader.cancel()
                cycle += 1
                if !loop {
                    try await Self.wait(
                        until: timestamp(
                            origin: origin,
                            cycle: cycle,
                            seconds: 0
                        )
                    )
                    return
                }

                reader = try await makeReader(video: true)
                try await Self.wait(
                    until: timestamp(
                        origin: origin,
                        cycle: cycle,
                        seconds: 0
                    )
                )
            } while true
        } catch {
            await reader.cancel()
            throw error
        }
    }

    /// Positions decoded PCM on the video timeline and completes each cycle with silence.
    private func playAudio(
        reader firstReader: Reader,
        origin: UInt64,
        loop: Bool,
        handler: @escaping MediaAudioFrameListener
    ) async throws {
        var reader = firstReader
        var cycle = 0

        do {
            repeat {
                let start = timestamp(
                    origin: origin,
                    cycle: cycle,
                    seconds: 0
                )
                var packets = PCMFramePacketizer(
                    totalSamples: packetsPerCycle * AudioFrame.samplesPerFrame
                )

                while let sample = try await reader.next() {
                    let position = CMTimeConvertScale(
                        CMSampleBufferGetPresentationTimeStamp(sample),
                        timescale: CMTimeScale(AudioFrame.sampleRate),
                        method: .roundHalfAwayFromZero
                    )
                    guard position.isNumeric else { continue }

                    packets.append(
                        try VideoFileAudio.monoPCM(from: sample),
                        at: Int(position.value)
                    )
                    try await Self.sendAudio(
                        packets: &packets,
                        start: start,
                        handler: handler
                    )
                }
                await reader.cancel()

                packets.finishWithSilence()
                try await Self.sendAudio(
                    packets: &packets,
                    start: start,
                    handler: handler
                )
                if !loop { return }

                cycle += 1
                reader = try await makeReader(video: false)
            } while true
        } catch {
            await reader.cancel()
            throw error
        }
    }

    /// Schedules complete packets by sample position and skips audio more than 30 ms late.
    private static func sendAudio(
        packets: inout PCMFramePacketizer,
        start: UInt64,
        handler: MediaAudioFrameListener
    ) async throws {
        while let packet = packets.nextFrame() {
            try Task.checkCancellation()
            let target = start + UInt64(packet.sampleOffset / AudioFrame.samplesPerFrame) * packetInterval
            try await wait(until: target)
            let now = DispatchTime.now().uptimeNanoseconds
            if now > target, now - target > 30_000_000 { continue }

            try handler(
                AudioFrame(
                    data: packet.data,
                    timestampUs: Int64(target / 1_000)
                )
            )
        }
    }

    /// Maps a position in seconds within a playback cycle to a host timestamp in nanoseconds.
    private func timestamp(
        origin: UInt64,
        cycle: Int,
        seconds: Double
    ) -> UInt64 {
        origin + UInt64(cycle) * cycleDuration + UInt64((max(0, seconds) * 1e9).rounded())
    }

    /// Suspends until the target host time in nanoseconds or until cancellation.
    private static func wait(
        until target: UInt64
    ) async throws {
        let now = DispatchTime.now().uptimeNanoseconds
        if target > now { try await Task.sleep(nanoseconds: target - now) }
        try Task.checkCancellation()
    }

    /// Creates a file decoding error.
    private static func failure(
        _ message: String
    ) -> XmaxError {
        XmaxError(
            code: .mediaError,
            message: message
        )
    }

    /// Serializes blocking reader operations without blocking the calling task's executor.
    private final class Reader: @unchecked Sendable {

        /// Keeps blocking decoding and teardown on a dedicated Utility queue.
        private let queue = DispatchQueue(
            label: "ai.xmax.sdk.video-file-reader",
            qos: .utility
        )

        /// The reader controlling one media track.
        private let reader: AVAssetReader

        /// The decoded samples accessed only on the decoding queue.
        private let output: AVAssetReaderOutput

        /// The first sample, confined to the decoding queue until delivery.
        private var first: CMSampleBuffer?

        /// Creates an exclusive decoding handle.
        init(
            reader: AVAssetReader,
            output: AVAssetReaderOutput
        ) {
            self.reader = reader
            self.output = output
        }

        /// Starts and primes decoding before the shared playback clock begins.
        func start() async throws {
            try await perform {
                guard self.reader.startReading() else {
                    throw self.reader.error ?? VideoFileDecoder.failure("Media decoding could not start")
                }
                self.first = try self.copyNextSample()
            }
        }

        /// Returns the next sample or throws on a decoding failure.
        func next() async throws -> CMSampleBuffer? {
            let sample = try await perform {
                let buffer: CMSampleBuffer?
                if let first = self.first {
                    self.first = nil
                    buffer = first
                } else {
                    buffer = try self.copyNextSample()
                }
                return Sample(buffer: buffer)
            }
            return sample.buffer
        }

        /// Finishes queued reads and releases decoding resources before returning.
        func cancel() async {
            await withCheckedContinuation { continuation in
                queue.async(
                    qos: .utility,
                    flags: .enforceQoS
                ) {
                    self.first = nil
                    if self.reader.status == .reading { self.reader.cancelReading() }
                    continuation.resume()
                }
            }
        }

        /// Runs a blocking operation at the reader's priority while the caller suspends.
        private func perform<Value: Sendable>(
            _ operation: @escaping @Sendable () throws -> Value
        ) async throws -> Value {
            try Task.checkCancellation()
            let result: Value = try await withCheckedThrowingContinuation { continuation in
                queue.async(
                    qos: .utility,
                    flags: .enforceQoS
                ) {
                    do {
                        continuation.resume(returning: try operation())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            try Task.checkCancellation()
            return result
        }

        /// Reads an owned sample exclusively on the decoding queue.
        private func copyNextSample() throws -> CMSampleBuffer? {
            dispatchPrecondition(condition: .onQueue(queue))
            let sample = output.copyNextSampleBuffer()
            if reader.status == .failed {
                throw reader.error ?? VideoFileDecoder.failure("Media decoding failed")
            }
            return sample
        }

        /// Transfers an owned sample to one consumer without mutating its contents afterward.
        private struct Sample: @unchecked Sendable {

            /// The decoded buffer retained across the queue-to-task handoff.
            let buffer: CMSampleBuffer?
        }
    }
}
