//
//  RealtimeSessionConnection.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

/// The RTC credentials for a realtime session.
struct RealtimeSessionConnection: Equatable, Sendable {

    /// The selected provider and its join credentials.
    let room: RoomJoinConfiguration

    /// The remote user providing generated media.
    let botName: String?

    /// Creates a session connection for the selected RTC provider.
    init(
        room: RoomJoinConfiguration,
        botName: String?
    ) {
        self.room = room
        self.botName = botName
    }

    /// Creates a session connection for the built-in Agora application.
    init(
        roomID: String,
        userID: String,
        token: String,
        botName: String?
    ) {
        self.init(
            room: RoomJoinConfiguration(
                roomID: roomID,
                userID: userID,
                token: token
            ),
            botName: botName
        )
    }
}

/// A handler for realtime session heartbeat failure.
typealias RealtimeSessionHeartbeatFailureHandler =
    @Sendable (
        _ sessionID: String,
        _ error: XmaxError
    ) async -> Void
