//
//  RealtimeCameraRotation.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

/// Clockwise camera rotation applied before horizontal mirroring.
public enum RealtimeCameraRotation: Int, CaseIterable, Sendable {

    /// Preserves the upright camera orientation.
    case rotation0 = 0

    /// Rotates clockwise by a quarter turn.
    case rotation90 = 90

    /// Rotates by a half turn.
    case rotation180 = 180

    /// Rotates clockwise by three quarter turns.
    case rotation270 = 270

    /// The correction angle, in degrees.
    public var degrees: Int { rawValue }

    /// Whether rotation exchanges the input width and height.
    var swapsDimensions: Bool {
        self == .rotation90 || self == .rotation270
    }
}
