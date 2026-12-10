//
//  CameraCaptureControlling.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation

/// Owns video capture for a local camera stream.
protocol CameraCaptureControlling: Sendable {

    /// Lists currently available camera devices.
    ///
    /// - Returns: Devices with their identifiers, names, and default status.
    func listCameraDevices() -> [CameraDevice]

    /// Starts the specified device using the configured dimensions and frame rate.
    ///
    /// - Parameters:
    ///   - videoFormat: The output pixel format and dimensions.
    ///   - frameRate: The target output frame rate.

    ///   - deviceID: The capture device identifier.
    ///   - rotation: Clockwise rotation applied before mirroring.
    ///   - mirror: Whether to reflect the shared output pixels horizontally.
    ///   - frameListener: Receives processed frames on the serial capture queue.
    ///   - previewReadyListener: Reports the first successfully processed frame.
    ///   - errorListener: Receives capture runtime errors.
    ///
    /// - Throws: An error on invalid devices or formats, or capture startup failure.
    func start(
        videoFormat: VideoFormat,
        frameRate: Int,
        deviceID: String,
        rotation: RealtimeCameraRotation,
        mirror: Bool,
        frameListener: @escaping MediaVideoFrameListener,
        previewReadyListener: @escaping @Sendable () -> Void,
        errorListener: @escaping XmaxErrorListener
    ) async throws

    /// Switches cameras while retaining output dimensions and frame rate.
    ///
    /// - Parameters:
    ///   - deviceID: The target device identifier.
    ///   - mirror: The mirror policy resolved for the replacement camera.
    ///
    /// - Throws: An error if the device is unavailable or switching fails.
    func switchCamera(
        to deviceID: String,
        mirror: Bool
    ) async throws

    /// Updates output dimensions and frame rate while retaining the camera device and callbacks.
    func updateFormat(
        _ videoFormat: VideoFormat,
        frameRate: Int
    ) async throws

    /// Updates rotation without replacing capture or its callbacks.
    func setRotation(
        _ rotation: RealtimeCameraRotation
    ) async throws

    /// Stops capture and clears capture callbacks.
    func stop() async
}
