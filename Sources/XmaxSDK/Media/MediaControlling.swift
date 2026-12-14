//
//  MediaControlling.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation

/// Defines unified media capabilities exposed to Core.
protocol MediaControlling: Actor, InteractionControlling {

    /// The active local video track.
    var currentTrack: RealtimeVideoTrack? { get }

    /// The current local video format.
    var currentVideoFormat: RealtimeVideoFormat? { get }

    /// Whether the current local source is caller-owned external video.
    var isExternalVideo: Bool { get }

    /// Whether the current source includes SDK-managed local audio.
    var hasAudio: Bool { get }

    /// Lists available camera devices without starting capture.
    ///
    /// - Returns: Devices with their identifiers, names, and default status.
    func listCameraDevices() -> [CameraDevice]

    /// Lists microphone inputs without starting capture or initializing RTC.
    func listMicrophoneDevices() -> [MicrophoneDevice]

    /// Observes selected tracks from the SDK-owned camera and microphone.
    func setLocalMediaFrameListener(
        tracks: Set<RealtimeMediaTrack>,
        _ listener: RealtimeMediaFrameListener?
    )

    /// Observes microphone input strength without changing local media ownership or capture intent.
    func setMicrophoneLevelListener(
        _ listener: RealtimeMicrophoneLevelListener?
    ) async

    /// Sets a one-time internal readiness handler for the current camera stream.
    ///
    /// - Parameter handler: Called after capture is ready and preview is bound; an empty value clears it.
    func setCameraPreviewReadyHandler(
        _ handler: CameraPreviewReadyHandler?
    )

    /// Creates camera capture with shared output processing.
    ///
    /// - Throws: An error on invalid options, denied permission, conflicting media, or capture failure.
    func createLocalCameraStream(
        videoFormat: RealtimeVideoFormat,
        camera: RealtimeCamera?,
        microphone: RealtimeMicrophone,
        rotation: RealtimeCameraRotation,
        mirror: Bool?,
        warmupMs: Int64
    ) async throws -> RealtimeMediaStream

    /// Waits for the configured camera warmup before publishing, rejecting cancellation or replaced capture.
    func waitForCameraWarmup() async throws

    /// Prepares a paused video file for generation with optional audio.
    func createLocalVideoStream(
        fileURL: URL,
        loop: Bool,
        includeAudio: Bool
    ) async throws -> RealtimeMediaStream

    /// Plays the active video file from the beginning when a new generation starts.
    func startLocalVideo() async throws

    /// Pauses file playback while retaining the local preview.
    func pauseLocalVideo() async

    /// Stops playback and releases the local video file.
    func stopLocalVideoStream() async

    /// Binds caller-owned video input without acquiring camera permissions or capture resources.
    func createExternalVideoStream(
        source: any RealtimeExternalVideoSource,
        videoFormat: RealtimeVideoFormat?
    ) async throws -> RealtimeMediaStream

    /// Unbinds external video input and releases its SDK resources.
    func stopExternalVideoStream() async

    /// Prepares the camera stream's audio track and starts microphone capture if enabled.
    ///
    /// - Throws: An error on cancellation, audio track creation, or microphone startup failure.
    func startMicrophoneCapture() throws

    /// Stops microphone capture while retaining camera preview and microphone configuration.
    func stopMicrophoneCapture()

    /// Changes input selection for the active camera stream without starting capture.
    func switchMicrophone(
        to deviceID: String?
    ) throws

    /// Updates camera microphone intent and starts capture only when the caller is connected.
    func setMicrophoneEnabled(
        _ enabled: Bool,
        capture: Bool,
        ensureCurrent: @escaping @Sendable () throws -> Void
    ) async throws

    /// Stops SDK-owned camera capture or pauses file playback before remote cleanup.
    ///
    /// RTC resources remain alive until the connection has been disconnected.
    func stopLocalCapture() async

    /// Stops and releases the local camera stream, preview binding, and RTC resources;
    /// does nothing if the current source is not a camera.
    func stopLocalCameraStream() async

    /// Switches to the specified camera device while retaining the current video track.
    ///
    /// - Returns: The local media stream with the updated camera position.
    ///
    /// - Throws: An error if the current source is not a camera, another media operation exists, or switching fails.
    func switchCamera(
        to deviceID: String
    ) async throws -> RealtimeMediaStream

    /// Stops and releases the local media stream, preview binding, and RTC engine;
    /// does nothing without an active source.
    func stopLocalStream() async

    /// Changes active camera rotation while preserving its track and preview binding.
    func setCameraRotation(
        rotation: RealtimeCameraRotation
    ) async throws

    /// Updates the active camera format.
    func updateCameraFormat(
        _ videoFormat: RealtimeVideoFormat
    ) async throws

    /// Checks whether the active media source owns the specified stream.
    ///
    /// - Parameter stream: The media stream whose ownership is being validated.
    ///
    /// - Returns: `true` if the active source owns the stream's video track;
    ///   otherwise returns `false`.
    func owns(
        _ stream: RealtimeMediaStream
    ) -> Bool
}
