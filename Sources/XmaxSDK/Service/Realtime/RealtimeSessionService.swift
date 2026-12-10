//
//  RealtimeSessionService.swift
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation

/// Manages realtime session creation, heartbeat maintenance, and closure.
final class RealtimeSessionService: RealtimeSessionServicing, @unchecked Sendable {

    /// The session API service.
    private let apiService: any ApiServicing

    /// The transport explicitly requested for new sessions.
    private let requestedProvider: RtcProvider?

    /// The heartbeat interval provider.
    private let heartbeatSleeper: HeartbeatSleeper

    /// The lock protecting heartbeat startup, cancellation, and listener replacement.
    private let heartbeatLock = NSLock()

    /// The revision rejecting stale heartbeat results.
    private let heartbeatVersion = HeartbeatVersion()

    /// The current session heartbeat task.
    private var heartbeatTask: Task<Void, Never>?

    /// The send observer retained across heartbeat cycles and disconnections.
    private var heartbeatListener: RealtimeHeartbeatListener?

    /// Creates a realtime session service with a periodic heartbeat wait strategy.
    init(
        apiService: any ApiServicing,
        requestedProvider: RtcProvider? = nil,
        heartbeatSleeper: HeartbeatSleeper = .live
    ) {
        self.apiService = apiService
        self.requestedProvider = requestedProvider
        self.heartbeatSleeper = heartbeatSleeper
    }

    /// Invalidates the current heartbeat and cancels unfinished periodic work.
    deinit {
        heartbeatVersion.advance()
        heartbeatTask?.cancel()
    }

    /// Creates a model session and parses RTC join information.
    ///
    /// - Parameter modelID: The service model identifier for this session.
    ///
    /// - Returns: The server-created session and RTC connection information.
    ///
    /// - Throws: An error on request failure, missing response fields, or cancellation.
    func createSession(
        modelID: String
    ) async throws -> RealtimeSession {
        let payload = try await apiService.post(
            "/session",
            body: CreateSessionRequest(
                model: modelID,
                provider: requestedProvider?.rawValue
            ),
            as: SessionPayload.self
        )
        do {
            return try Self.makeSession(
                from: payload,
                requiresConnection: true,
                requestedProvider: requestedProvider
            )
        } catch {
            if let sessionID = Self.nonEmpty(payload.sessionUID) {
                do {
                    try await closeSession(sessionID: sessionID)
                } catch {
                    XmaxLogger.realtime.error(
                        message: "关闭无效会话失败 (Failed to Close Invalid Session)\n└─ \(error.localizedDescription)"
                    )
                }
            }
            throw error
        }
    }

    /// Sends an immediate first heartbeat, then repeats periodically, replacing the previous task.
    ///
    /// - Parameters:
    ///   - sessionID: The session identifier to keep alive.
    ///   - firstHeartbeatGraceSeconds: The connection-to-generating time sent only with the first request.
    ///   - onFailure: The callback receiving session identity and error on heartbeat failure.
    func startHeartbeat(
        sessionID: String,
        firstHeartbeatGraceSeconds: Int,
        onFailure: @escaping RealtimeSessionHeartbeatFailureHandler
    ) {
        heartbeatLock.withLock {
            let version = heartbeatVersion.advance()
            heartbeatTask?.cancel()

            let context = HeartbeatContext(
                apiService: apiService,
                sleeper: heartbeatSleeper,
                versionState: heartbeatVersion,
                version: version,
                sessionID: sessionID,
                firstHeartbeatGraceSeconds: firstHeartbeatGraceSeconds,
                onFailure: onFailure,
                onSend: { [weak self] in
                    self?.notifyHeartbeat(
                        sessionID: sessionID,
                        version: version
                    )
                }
            )
            heartbeatTask = Task {
                await Self.runHeartbeat(context)
            }
        }
    }

    /// Replaces the observer for future heartbeat sends without replaying prior attempts.
    func setHeartbeatListener(
        _ listener: RealtimeHeartbeatListener?
    ) {
        heartbeatLock.withLock { heartbeatListener = listener }
    }

    /// Notifies the current listener outside the heartbeat lock for a still-active loop.
    private func notifyHeartbeat(
        sessionID: String,
        version: UInt64
    ) {
        let listener: RealtimeHeartbeatListener? = heartbeatLock.withLock {
            guard heartbeatVersion.isCurrent(version) else { return nil }
            return heartbeatListener
        }
        listener?(sessionID)
    }

    /// Stops the heartbeat and invalidates pending failure notifications.
    func stopHeartbeat() {
        heartbeatLock.withLock {
            heartbeatVersion.advance()
            heartbeatTask?.cancel()
            heartbeatTask = nil
        }
    }

    /// Closes the specified server session.
    ///
    /// - Parameter sessionID: The session identifier to close.
    ///
    /// - Throws: An error on close request failure or cancellation.
    func closeSession(
        sessionID: String
    ) async throws {
        do {
            _ = try await apiService.delete(
                "/session/\(sessionID)",
                as: EmptyResponse.self
            )
        } catch {
            throw XmaxError.from(error)
        }
    }
}

private extension RealtimeSessionService {

    /// The model information submitted during session creation.
    struct CreateSessionRequest: Encodable, Sendable {

        /// The model identifier for session creation.
        let model: String

        /// The explicitly requested transport; nil uses the default.
        let provider: String?
    }

    /// Receives successful responses without business fields.
    struct EmptyResponse: Decodable, Sendable {}

    /// The startup duration reported only by the first session heartbeat.
    struct HeartbeatRequest: Encodable, Sendable {

        /// The connection-to-generating duration rounded up to whole seconds.
        let firstHeartbeatGraceSeconds: Int
    }

    /// Stores the service, session, and validity information for one heartbeat loop.
    struct HeartbeatContext: Sendable {

        /// The session heartbeat API service.
        let apiService: any ApiServicing

        /// The wait for the next heartbeat interval.
        let sleeper: HeartbeatSleeper

        /// The current heartbeat validity check.
        let versionState: HeartbeatVersion

        /// The heartbeat loop revision.
        let version: UInt64

        /// The session kept alive by this heartbeat.
        let sessionID: String

        /// The startup duration included in the immediate first heartbeat.
        let firstHeartbeatGraceSeconds: Int

        /// The session heartbeat failure handler.
        let onFailure: RealtimeSessionHeartbeatFailureHandler

        /// Observes dispatch of a request from this heartbeat loop.
        let onSend: @Sendable () -> Void
    }

    /// Receives server session fields for business-layer validation.
    struct SessionPayload: Decodable, Sendable {

        /// The response session identifier.
        let sessionUID: String?

        /// The response user identifier.
        let userUID: String?

        /// The assigned model instance identifier.
        let modelUID: String?

        /// The server-reported session state.
        let status: String?

        /// The RTC connection payload.
        let connectionPayload: ConnectionPayload?

        /// The server session closure reason.
        let closeReason: String?

        /// Defines decoding mappings between server fields and local properties.
        enum CodingKeys: String, CodingKey {

            /// The session identifier field.
            case sessionUID = "sessionUid"

            /// The server user identifier field.
            case userUID = "userUid"

            /// The assigned model instance field.
            case modelUID = "modelUid"

            /// The session state field.
            case status

            /// The model connection payload field.
            case modelExtra

            /// The session closure reason field.
            case closeReason
        }

        /// Decodes a session response, setting unparseable optional fields to nil.
        ///
        /// - Parameter decoder: The decoder supplying session response data.
        ///
        /// - Throws: A decoding error if a keyed container cannot be created.
        init(
            from decoder: any Decoder
        ) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sessionUID = try? container.decode(
                String.self,
                forKey: .sessionUID
            )
            userUID = try? container.decode(
                String.self,
                forKey: .userUID
            )
            modelUID = try? container.decode(
                String.self,
                forKey: .modelUID
            )
            status = try? container.decode(
                String.self,
                forKey: .status
            )
            if let json = try? container.decode(String.self, forKey: .modelExtra) {
                connectionPayload = try? JSONDecoder().decode(
                    ConnectionPayload.self,
                    from: Data(json.utf8)
                )
            } else {
                connectionPayload = try? container.decode(
                    ConnectionPayload.self,
                    forKey: .modelExtra
                )
            }
            closeReason = try? container.decode(
                String.self,
                forKey: .closeReason
            )
        }
    }

    /// Receives RTC join fields and application identity.
    struct ConnectionPayload: Decodable, Sendable {

        /// The response RTC room identifier.
        let roomID: String?

        /// The RTC room token.
        let token: String?

        /// The local RTC user identifier.
        let userID: String?

        /// The remote user providing generated media.
        let botName: String?

        /// The RTC application identifier.
        let appID: String?

        /// The provider returned by session creation.
        let provider: String?

        /// The provider returned by legacy session payloads.
        let legacyProvider: String?

        /// The signature used to enter a TRTC room.
        let userSignature: String?

        /// The private permission key for a TRTC string room ID.
        let privateMapKey: String?

        /// The optional business identity used by room messages.
        let businessUserID: String?

        /// The result publisher in legacy payloads.
        let legacyBotName: String?

        /// The mapping from server fields to local properties.
        enum CodingKeys: String, CodingKey {

            /// The RTC room identifier field.
            case roomID = "room_id"

            /// The RTC token field.
            case token = "room_token"

            /// The local RTC user field.
            case userID = "rtc_user_id"

            /// The remote generation user field.
            case botName = "rtc_bot_id"

            /// The RTC application field.
            case appID = "rtc_app_id"

            /// The selected RTC provider field.
            case provider

            /// The provider field in legacy responses.
            case legacyProvider = "rtc_provider"

            /// The TRTC user signature field.
            case userSignature = "user_sig"

            /// The TRTC room permission field.
            case privateMapKey = "private_map_key_with_string_room_id"

            /// The business user identifier field.
            case businessUserID = "user_id"

            /// The result publisher field in legacy responses.
            case legacyBotName = "bot_name"
        }

        /// Decodes RTC credentials, allowing invalid optional fields to be absent.
        ///
        /// - Parameter decoder: The RTC credentials decoder.
        ///
        /// - Throws: A decoding error if a keyed container cannot be created.
        init(
            from decoder: any Decoder
        ) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            roomID = try? container.decode(
                String.self,
                forKey: .roomID
            )
            token = try? container.decode(
                String.self,
                forKey: .token
            )
            userID = try? container.decode(
                String.self,
                forKey: .userID
            )
            botName = try? container.decode(
                String.self,
                forKey: .botName
            )
            appID = (try? container.decode(
                String.self,
                forKey: .appID
            )) ?? (try? container.decode(Int.self, forKey: .appID)).map(String.init)
            provider = try? container.decode(String.self, forKey: .provider)
            legacyProvider = try? container.decode(String.self, forKey: .legacyProvider)
            userSignature = try? container.decode(String.self, forKey: .userSignature)
            privateMapKey = try? container.decode(String.self, forKey: .privateMapKey)
            businessUserID = try? container.decode(String.self, forKey: .businessUserID)
            legacyBotName = try? container.decode(String.self, forKey: .legacyBotName)
        }
    }

    /// Sends periodic heartbeats for valid sessions, notifying and ending the loop after the first valid failure.
    ///
    /// - Parameter context: The current heartbeat session, wait strategy, and validity information.
    static func runHeartbeat(
        _ context: HeartbeatContext
    ) async {
        var firstHeartbeatGraceSeconds: Int? = context.firstHeartbeatGraceSeconds
        while context.versionState.isCurrent(context.version) {
            do {
                if firstHeartbeatGraceSeconds == nil {
                    try await context.sleeper.sleep()
                }
                try Task.checkCancellation()
                guard context.versionState.isCurrent(context.version) else {
                    return
                }

                let session = try await heartbeatSession(
                    sessionID: context.sessionID,
                    firstHeartbeatGraceSeconds: firstHeartbeatGraceSeconds,
                    apiService: context.apiService,
                    onSend: context.onSend
                )
                firstHeartbeatGraceSeconds = nil
                guard context.versionState.isCurrent(context.version) else {
                    return
                }
                try ensureSessionActive(session)
            } catch {
                guard context.versionState.invalidate(context.version) else {
                    return
                }
                await context.onFailure(
                    context.sessionID,
                    XmaxError.from(error)
                )
                return
            }
        }
    }

    /// Sends one session heartbeat and parses the latest state.
    ///
    /// - Parameters:
    ///   - sessionID: The session identifier to keep alive.
    ///   - firstHeartbeatGraceSeconds: The first request's startup duration; nil omits its body.
    ///   - apiService: The API service sending heartbeat requests.
    ///   - onSend: The observer invoked immediately before starting the HTTP request.
    ///
    /// - Returns: The latest session state from the server.
    ///
    /// - Throws: An error on request failure, invalid response, or cancellation.
    static func heartbeatSession(
        sessionID: String,
        firstHeartbeatGraceSeconds: Int?,
        apiService: any ApiServicing,
        onSend: @escaping @Sendable () -> Void
    ) async throws -> RealtimeSession {
        let payload: SessionPayload
        if let firstHeartbeatGraceSeconds {
            payload = try await apiService.put(
                "/session/\(sessionID)/heartbeat",
                body: HeartbeatRequest(firstHeartbeatGraceSeconds: firstHeartbeatGraceSeconds),
                as: SessionPayload.self,
                onSend: onSend
            )
        } else {
            payload = try await apiService.put(
                "/session/\(sessionID)/heartbeat",
                as: SessionPayload.self,
                onSend: onSend
            )
        }
        return try makeSession(
            from: payload,
            requiresConnection: false
        )
    }

    /// Checks whether the server explicitly ended the session.
    ///
    /// - Parameter session: The session whose state should be checked.
    ///
    /// - Throws: A session error if its state is nonempty and not `ACTIVE`.
    static func ensureSessionActive(
        _ session: RealtimeSession
    ) throws {
        guard let status = session.status, status != "ACTIVE" else {
            return
        }
        throw XmaxError(
            code: .sessionError,
            message: session.closeReason
                ?? "Session is no longer active: \(status)"
        )
    }

    /// Validates required fields and converts the response to a realtime session.
    ///
    /// - Parameters:
    ///   - payload: The original server session fields.
    ///   - requiresConnection: Whether complete, valid RTC connection information is required.
    ///   - requestedProvider: The transport explicitly requested when opening the session.
    ///
    /// - Returns: The normalized and validated session.
    ///
    /// - Throws: A session error if identity is missing or required RTC connection information is invalid.
    static func makeSession(
        from payload: SessionPayload,
        requiresConnection: Bool,
        requestedProvider: RtcProvider? = nil
    ) throws -> RealtimeSession {
        guard let sessionID = nonEmpty(payload.sessionUID) else {
            throw XmaxError(
                code: .sessionError,
                message: "Invalid session response"
            )
        }

        let userID = nonEmpty(payload.userUID)
        let connection = try makeConnection(
            from: payload.connectionPayload,
            requestedProvider: requestedProvider,
            sessionUserID: userID
        )
        if requiresConnection, connection == nil {
            throw XmaxError(
                code: .sessionError,
                message: "Session does not contain complete RTC join information"
            )
        }

        return RealtimeSession(
            id: sessionID,
            userID: userID,
            status: nonEmpty(payload.status),
            connection: connection,
            closeReason: nonEmpty(payload.closeReason),
            modelID: nonEmpty(payload.modelUID)
        )
    }

    /// Resolves provider-specific RTC credentials and validates the requested transport.
    ///
    /// - Parameters:
    ///   - payload: The decoded RTC join fields.
    ///   - requestedProvider: The explicitly requested transport, or nil for the default.
    ///   - sessionUserID: The business identity used when RTC credentials omit it.
    ///
    /// - Returns: Valid connection parameters, or nil if required credentials are missing or invalid.
    ///
    /// - Throws: A session error if the response does not match an explicitly requested provider.
    static func makeConnection(
        from payload: ConnectionPayload?,
        requestedProvider: RtcProvider?,
        sessionUserID: String?
    ) throws -> RealtimeSessionConnection? {
        guard let payload else { return nil }
        let providerID = (payload.provider ?? (requestedProvider == nil ? payload.legacyProvider : nil))?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let requestedProvider, providerID != requestedProvider.rawValue {
            let receivedProvider = nonEmpty(providerID) ?? "<missing>"
            throw XmaxError(
                code: .sessionError,
                message: "RTC provider mismatch: requested \(requestedProvider.rawValue), received \(receivedProvider)"
            )
        }

        guard let roomID = nonEmpty(payload.roomID), let appID = nonEmpty(payload.appID) else {
            return nil
        }

        let credentials: RtcJoinCredentials
        let botName: String?
        let userID: String
        switch providerID {
        case RtcProvider.trtc.rawValue:
            guard requestedProvider == .trtc,
                let numericAppID = UInt32(appID), numericAppID > 0,
                let rtcUser = nonEmpty(payload.userID),
                let userSignature = nonEmpty(payload.userSignature),
                let privateMapKey = nonEmpty(payload.privateMapKey)
            else { return nil }
            credentials = .trtc(
                userSig: userSignature,
                privateMapKey: privateMapKey,
                businessUserID: nonEmpty(payload.businessUserID) ?? sessionUserID
            )
            botName = nonEmpty(payload.botName) ?? nonEmpty(payload.legacyBotName)
            userID = rtcUser
        case RtcProvider.vertc.rawValue:
            guard requestedProvider == .vertc,
                let rtcUser = nonEmpty(payload.businessUserID) ?? sessionUserID,
                let token = nonEmpty(payload.token)
            else { return nil }
            credentials = .vertc(token: token)
            botName = nonEmpty(payload.legacyBotName) ?? nonEmpty(payload.botName)
            userID = rtcUser
        case RtcProvider.agora.rawValue, nil:
            guard appID == RtcEngineManager.defaultAppID,
                let rtcUser = nonEmpty(payload.userID),
                let token = nonEmpty(payload.token),
                let resultUserID = nonEmpty(payload.botName)
            else { return nil }
            credentials = .agora(token: token)
            botName = resultUserID
            userID = rtcUser
        default:
            return nil
        }

        return RealtimeSessionConnection(
            room: RoomJoinConfiguration(
                roomID: roomID,
                userID: userID,
                appID: appID,
                credentials: credentials
            ),
            botName: botName
        )
    }

    /// Trims strings and rejects empty content.
    ///
    /// - Parameter value: The optional string to normalize.
    ///
    /// - Returns: The nonempty normalized string, or `nil` without valid content.
    static func nonEmpty(
        _ value: String?
    ) -> String? {
        let normalized = value?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return normalized?.isEmpty == false ? normalized : nil
    }
}
