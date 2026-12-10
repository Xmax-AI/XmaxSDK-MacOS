//
//  RealtimeSessionServicingStub.swift
//  XmaxSDK
//  Repo: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/WengYuehTing
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation
@_spi(RTCAdapter) @testable import XmaxSDK

enum RealtimeSessionServicingCall: Equatable {
    case createSession(String)
    case startHeartbeat(String, firstHeartbeatGraceSeconds: Int)
    case stopHeartbeat
    case closeSession(String)
}

final class RealtimeSessionServicingStub: RealtimeSessionServicing,
    @unchecked Sendable {

    /// Test configuration
    private let session: RealtimeSession
    private let createError: (any Error)?
    private let closeError: (any Error)?
    private let createHandler: (@Sendable () async throws -> Void)?
    private let closeHandler: (@Sendable () async throws -> Void)?

    /// Concurrent state
    private let lock = NSLock()
    private var storedCalls: [RealtimeSessionServicingCall] = []
    private var heartbeatFailureHandler:
        RealtimeSessionHeartbeatFailureHandler?
    private var heartbeatListener: RealtimeHeartbeatListener?

    init(
        session: RealtimeSession,
        createError: (any Error)? = nil,
        closeError: (any Error)? = nil,
        createHandler: (@Sendable () async throws -> Void)? = nil,
        closeHandler: (@Sendable () async throws -> Void)? = nil
    ) {
        self.session = session
        self.createError = createError
        self.closeError = closeError
        self.createHandler = createHandler
        self.closeHandler = closeHandler
    }

    var calls: [RealtimeSessionServicingCall] {
        lock.withLock { storedCalls }
    }

    var hasHeartbeatListener: Bool {
        lock.withLock { heartbeatListener != nil }
    }

    func setHeartbeatListener(_ listener: RealtimeHeartbeatListener?) {
        lock.withLock { heartbeatListener = listener }
    }

    func emitHeartbeat(sessionID: String) {
        let listener = lock.withLock { heartbeatListener }
        listener?(sessionID)
    }

    func createSession(modelID: String) async throws -> RealtimeSession {
        let result = try lock.withLock {
            storedCalls.append(.createSession(modelID))
            if let createError {
                throw createError
            }
            return session
        }
        try await createHandler?()
        return result
    }

    func startHeartbeat(
        sessionID: String,
        firstHeartbeatGraceSeconds: Int,
        onFailure: @escaping RealtimeSessionHeartbeatFailureHandler
    ) {
        lock.withLock {
            storedCalls.append(.startHeartbeat(sessionID, firstHeartbeatGraceSeconds: firstHeartbeatGraceSeconds))
            heartbeatFailureHandler = onFailure
        }
    }

    func stopHeartbeat() {
        lock.withLock {
            storedCalls.append(.stopHeartbeat)
            heartbeatFailureHandler = nil
        }
    }

    func closeSession(sessionID: String) async throws {
        try lock.withLock {
            storedCalls.append(.closeSession(sessionID))
            if let closeError {
                throw closeError
            }
        }
        try await closeHandler?()
    }

    func failHeartbeat(
        sessionID: String,
        error: XmaxError
    ) async {
        let handler = lock.withLock { heartbeatFailureHandler }
        await handler?(sessionID, error)
    }
}
