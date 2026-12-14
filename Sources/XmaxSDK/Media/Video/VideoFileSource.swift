//
//  VideoFileSource.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import CoreVideo
import Foundation

/// Receives complete file audio packets alongside decoded video for the same binding.
protocol VideoFileFrameSink: RealtimeExternalFrameSink {

    /// Submits a timestamped 10 ms packet that is ready for RTC.
    func pushFileAudio(
        _ frame: AudioFrame
    ) throws
}

/// Owns local file playback and supplies decoded frames to the shared media pipeline.
@MainActor
final class VideoFileSource: RealtimeExternalVideoSource {

    /// The decoded video format shared by preview and generation.
    let videoFormat: RealtimeVideoFormat

    /// Whether the source publishes file audio.
    let hasAudio: Bool

    /// The decoder and file timing information.
    private let decoder: VideoFileDecoder

    /// Whether audio and video repeat at the end of the file.
    private let loop: Bool

    /// The first frame restored when a new generation starts.
    private let firstFrame: VideoFrame

    /// The latest decoded frame, retained for paused preview and publication.
    private let frames: FrameStore

    /// Keeps sandbox access alive until decoding and delivery have stopped.
    private let access: FileAccess

    /// The sink receiving this attachment's frames.
    private var sink: (any VideoFileFrameSink)?

    /// The current playback or still-frame delivery task.
    private var delivery: Task<Void, Never>?

    /// Invalidates playback transitions suspended during task cleanup.
    private var revision = UUID()

    /// Prepares an oriented first frame while retaining file access for playback.
    static func prepare(
        fileURL: URL,
        loop: Bool,
        includeAudio: Bool,
        mediaService: any MediaServicing
    ) async throws -> VideoFileSource {
        let access = FileAccess(fileURL: fileURL)
        do {
            let decoder = try await VideoFileDecoder.prepare(
                fileURL: fileURL,
                includeAudio: includeAudio,
                mediaService: mediaService
            )
            let first = try await decoder.firstFrame()
            try Task.checkCancellation()

            return VideoFileSource(
                decoder: decoder,
                loop: loop,
                firstFrame: first,
                access: access
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as XmaxError {
            throw error
        } catch {
            throw XmaxError(
                code: .mediaError,
                message: "The video file could not be prepared: \(error.localizedDescription)"
            )
        }
    }

    /// Creates a prepared file source without beginning playback.
    private init(
        decoder: VideoFileDecoder,
        loop: Bool,
        firstFrame: VideoFrame,
        access: FileAccess
    ) {
        self.decoder = decoder
        self.loop = loop
        self.firstFrame = firstFrame
        self.access = access
        videoFormat = decoder.videoFormat
        hasAudio = decoder.hasAudio
        frames = FrameStore(firstFrame)
    }

    /// Attaches the SDK's file frame sink and starts a paused preview.
    func start(
        sink: any RealtimeExternalFrameSink
    ) async throws {
        guard let sink = sink as? any VideoFileFrameSink else {
            throw XmaxError(
                code: .invalidConfiguration,
                message: "A file stream requires a file frame sink"
            )
        }
        guard self.sink == nil else {
            throw XmaxError(
                code: .invalidConfiguration,
                message: "The video file is already attached"
            )
        }
        try Task.checkCancellation()

        self.sink = sink
        delivery = stillFrames(to: sink)
    }

    /// Rewinds and starts file playback after generation signaling has been sent.
    func play() async throws {
        let current = UUID()
        revision = current
        await stopDelivery()
        guard revision == current, let sink, sink.isRequestingFrames else { throw CancellationError() }
        try Task.checkCancellation()

        let decoder = decoder
        let frames = frames
        let loop = loop
        frames.set(firstFrame)

        delivery = Task.detached(priority: .userInitiated) {
            do {
                try await decoder.play(
                    loop: loop,
                    video: { frame in
                        frames.set(frame)
                        Self.emit(
                            frame,
                            to: sink,
                            timestampUs: frame.timestampUs
                        )
                    },
                    audio: { try sink.pushFileAudio($0) }
                )

                try await Self.deliverStillFrames(
                    frames,
                    to: sink,
                    fps: decoder.videoFormat.fps
                )
            } catch {
                if !Task.isCancelled { sink.reportError(error) }
            }
        }
    }

    /// Pauses playback while retaining the last frame for preview and RTC publication.
    func pause() async {
        let current = UUID()
        revision = current
        await stopDelivery()
        guard revision == current, let sink, sink.isRequestingFrames else { return }
        delivery = stillFrames(to: sink)
    }

    /// Detaches the sink and waits for decoding and frame delivery to finish.
    func stop() async {
        revision = UUID()
        sink = nil
        await stopDelivery()
    }

    /// Cancels and drains the previous producer before a new playback transition.
    private func stopDelivery() async {
        let task = delivery
        delivery = nil
        task?.cancel()
        await task?.value
    }

    /// Creates a producer for a paused or ended file.
    private func stillFrames(
        to sink: any RealtimeExternalFrameSink
    ) -> Task<Void, Never> {
        let frames = frames
        let fps = videoFormat.fps
        return Task.detached(priority: .userInitiated) {
            try? await Self.deliverStillFrames(
                frames,
                to: sink,
                fps: fps
            )
        }
    }

    /// Keeps the last frame available with increasing timestamps while the file is paused.
    private nonisolated static func deliverStillFrames(
        _ frames: FrameStore,
        to sink: any RealtimeExternalFrameSink,
        fps: Int
    ) async throws {
        while sink.isRequestingFrames {
            try Task.checkCancellation()
            emit(
                frames.current,
                to: sink,
                timestampUs: Int64(DispatchTime.now().uptimeNanoseconds / 1_000)
            )
            try await Task.sleep(nanoseconds: UInt64(1_000_000_000 / fps))
        }
    }

    /// Submits an oriented frame with a monotonic host timestamp in microseconds.
    private nonisolated static func emit(
        _ frame: VideoFrame,
        to sink: any RealtimeExternalFrameSink,
        timestampUs: Int64
    ) {
        if case .pixelBuffer(let pixels) = frame.storage {
            sink.pushVideo(
                pixels,
                timestampUs: timestampUs
            )
        }
    }

    /// Protects the retained frame shared by decoding and paused delivery tasks.
    private final class FrameStore: @unchecked Sendable {

        /// Serializes frame replacement and snapshots.
        private let lock = NSLock()

        /// The most recently displayed frame.
        private var frame: VideoFrame

        /// The retained snapshot for still-frame delivery.
        var current: VideoFrame { lock.withLock { frame } }

        /// Retains the prepared first frame.
        init(
            _ frame: VideoFrame
        ) {
            self.frame = frame
        }

        /// Replaces the current snapshot after decoding a frame.
        func set(
            _ frame: VideoFrame
        ) {
            lock.withLock { self.frame = frame }
        }
    }

    /// Balances sandbox access for the entire lifetime of a selected file.
    private final class FileAccess: Sendable {

        /// The selected local file.
        private let fileURL: URL

        /// Whether the system granted scoped access.
        private let active: Bool

        /// Begins sandbox access when the URL carries a security scope.
        init(
            fileURL: URL
        ) {
            self.fileURL = fileURL
            active = fileURL.startAccessingSecurityScopedResource()
        }

        /// Releases scoped access after the source and its decoding tasks are gone.
        deinit {
            if active { fileURL.stopAccessingSecurityScopedResource() }
        }
    }
}
