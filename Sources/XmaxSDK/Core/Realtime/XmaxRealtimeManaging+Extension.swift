//
//  XmaxRealtimeManaging+Extension.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation

/// Provides common defaults for local stream creation and generation calls.
public extension XmaxRealtimeManaging {

    /// Provides empty observation for custom managers without a local capture implementation.
    func setLocalMediaFrameListener(
        tracks: Set<RealtimeMediaTrack>,
        _ listener: RealtimeMediaFrameListener?
    ) async {}

    /// Observes both tracks of the local camera stream, or removes the listener when nil.
    func setLocalMediaFrameListener(
        _ listener: RealtimeMediaFrameListener?
    ) async {
        await setLocalMediaFrameListener(tracks: [.audio, .video], listener)
    }

    /// Binds external video retaining the source's frame rate and encoding settings.
    ///
    /// - Parameter source: The caller-owned video source.
    ///
    /// - Returns: The bound local video stream.
    ///
    /// - Throws: An error on invalid media state, unsupported dimensions, or binding failure.
    func createExternalVideoStream(
        source: any RealtimeExternalVideoSource
    ) async throws -> RealtimeMediaStream {
        try await createExternalVideoStream(
            source: source,
            videoFormat: nil
        )
    }

    /// Creates a camera stream using the model's default format when omitted.
    ///
    /// - Parameters:
    ///   - videoFormat: The target format after rotation, including frame rate up to 30 fps and encoding settings.
    ///   - camera: The camera selection; nil prefers a front-facing camera, then the system default.
    ///   - microphone: The microphone used while connected; disabled by default.
    ///   - rotation: Clockwise rotation before mirroring; zero by default.
    ///   - mirror: Whether to mirror the shared pixels; nil mirrors front-facing cameras.
    ///   - warmupMs: Additional warmup before publication, in milliseconds; nonnegative and zero by default.
    ///
    /// - Returns: The local stream shared by preview, frame observation, and RTC.
    ///
    /// - Throws: An error on invalid configuration, denied permission, conflicting operations, or capture failure.
    func createLocalCameraStream(
        videoFormat: RealtimeVideoFormat? = nil,
        camera: RealtimeCamera? = nil,
        microphone: RealtimeMicrophone = .disabled,
        rotation: RealtimeCameraRotation = .rotation0,
        mirror: Bool? = nil,
        warmupMs: Int64 = 0
    ) async throws -> RealtimeMediaStream {
        try await createLocalCameraStream(
            videoFormat: videoFormat ?? configuration.model.defaultCameraVideoFormat,
            camera: camera,
            microphone: microphone,
            rotation: rotation,
            mirror: mirror,
            warmupMs: warmupMs
        )
    }

    /// Creates a camera stream using the selected model's dimensions for the requested ratio.
    ///
    /// Other options have the same behavior as the custom-video-format overload.
    ///
    /// - Throws: An error if the model does not support the ratio or capture cannot start.
    func createLocalCameraStream(
        videoFormat ratio: RealtimeCameraRatio,
        camera: RealtimeCamera? = nil,
        microphone: RealtimeMicrophone = .disabled,
        rotation: RealtimeCameraRotation = .rotation0,
        mirror: Bool? = nil,
        warmupMs: Int64 = 0
    ) async throws -> RealtimeMediaStream {
        let format = try configuration.model.resolveCameraFormat(ratio)
        return try await createLocalCameraStream(
            videoFormat: format,
            camera: camera,
            microphone: microphone,
            rotation: rotation,
            mirror: mirror,
            warmupMs: warmupMs
        )
    }

    /// Creates a local video stream from a file and includes its audio track if available.
    ///
    /// Playback loops by default. Set `loop` to `false` to hold the last frame when the file ends.
    func createLocalVideoStream(
        fileURL: URL,
        loop: Bool = true
    ) async throws -> RealtimeMediaStream {
        try await createLocalVideoStream(
            fileURL: fileURL,
            loop: loop,
            includeAudio: true
        )
    }

    /// Creates a looping video stream from a local file with optional audio.
    func createLocalVideoStream(
        fileURL: URL,
        includeAudio: Bool
    ) async throws -> RealtimeMediaStream {
        try await createLocalVideoStream(
            fileURL: fileURL,
            loop: true,
            includeAudio: includeAudio
        )
    }

    /// Starts or updates generation using cached conditions.
    ///
    /// Initial generation has no cached conditions; use the overload accepting `context` first.
    ///
    /// - Parameter faceRestoration: Whether to restore the original face; disabled by default.
    ///
    /// - Throws: An error if no reusable conditions exist or generation startup or update fails.
    func startGeneration(
        faceRestoration: Bool = false
    ) async throws {
        try await startGeneration(
            context: nil,
            faceRestoration: faceRestoration
        )
    }

    /// Starts or updates generation with face restoration disabled by default.
    ///
    /// - Parameter context: The generation conditions; `nil` reuses cached conditions.
    ///
    /// - Throws: An error if conditions are invalid or generation startup or update fails.
    func startGeneration(
        context: RealtimeContext?
    ) async throws {
        try await startGeneration(
            context: context,
            faceRestoration: false
        )
    }

    /// Connects with the current local stream when needed and starts generation with face restoration disabled.
    ///
    /// - Parameters:
    ///   - localStream: The local media stream created and owned by this manager.
    ///   - context: The generation conditions; required for initial generation.
    ///
    /// - Returns: The remote media stream for the current connection.
    ///
    /// - Throws: An error on invalid local stream, connection failure, or generation startup failure.
    func startGeneration(
        localStream: RealtimeMediaStream,
        context: RealtimeContext?
    ) async throws -> RealtimeMediaStream {
        try await startGeneration(
            localStream: localStream,
            context: context,
            faceRestoration: false
        )
    }

    /// Connects when needed and starts generation with the current local stream and cached conditions.
    ///
    /// Initial generation has no cached conditions; use the overload accepting `context` first.
    ///
    /// - Parameters:
    ///   - localStream: The local media stream created and owned by this manager.
    ///   - faceRestoration: Whether to restore the original face; disabled by default.
    ///
    /// - Returns: The remote media stream for the current RTC connection.
    ///
    /// - Throws: An error on missing reusable conditions, invalid local stream, or connection or generation startup
    ///   failure.
    func startGeneration(
        localStream: RealtimeMediaStream,
        faceRestoration: Bool = false
    ) async throws -> RealtimeMediaStream {
        try await startGeneration(
            localStream: localStream,
            context: nil,
            faceRestoration: faceRestoration
        )
    }
}
