//
//  IOSAlignmentTests.swift
//  XmaxSDK
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation
import XCTest
@_spi(RTCAdapter) @testable import XmaxSDK

@MainActor
final class IOSAlignmentTests: XCTestCase {
    func testStringModelIDsKeepLocalRulesAndRequestedIdentifiers() throws {
        for model in RealtimeModel.allCases {
            let configuration = try RealtimeConfiguration(model: model.rawValue, provider: .agora)
            XCTAssertEqual(configuration.model, model)
            XCTAssertEqual(configuration.requestedModelID, model.rawValue)
            XCTAssertTrue(configuration.redundantSignalingEnabled)
            XCTAssertEqual(configuration.provider, .agora)
        }
        let future = try RealtimeConfiguration(model: "future-model")
        XCTAssertEqual(future.model, .x2_1)
        XCTAssertEqual(future.requestedModelID, "future-model")
        XCTAssertFalse(future.redundantSignalingEnabled)
        XCTAssertNotEqual(future, try RealtimeConfiguration(model: "another-model"))
        for value in ["", " \t\n", "\u{2003}"] {
            XCTAssertThrowsError(try RealtimeConfiguration(model: value)) { error in
                XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
            }
        }
    }

    func testSessionRequestsPreserveModelIDAndProviderCredentials() async throws {
        for provider in [RtcProvider.agora, .trtc, .vertc] {
            let api = AlignmentAPIStub(payload: try payload(provider: provider))
            let service = RealtimeSessionService(apiService: api, requestedProvider: provider)
            let session = try await service.createSession(modelID: "future-model")
            let request = try XCTUnwrap(api.requests.first)
            XCTAssertEqual(request.0, .post)
            XCTAssertEqual(request.1, "/session")
            let body = try XCTUnwrap(request.2)
            XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], [
                "model": "future-model", "provider": provider.rawValue
            ])
            let room = try XCTUnwrap(session.connection?.room)
            XCTAssertEqual(room.provider, provider)
            XCTAssertEqual(room.roomID, "room")
            switch room.credentials {
            case .agora(let token): XCTAssertEqual(token, "token")
            case .trtc(let signature, let mapKey, let businessID):
                XCTAssertEqual(signature, "signature")
                XCTAssertEqual(mapKey, "map-key")
                XCTAssertEqual(businessID, "business-user")
            case .vertc(let token):
                XCTAssertEqual(token, "token")
                XCTAssertEqual(room.userID, "business-user")
            }
        }
    }

    func testProviderMismatchClosesTheNewSession() async throws {
        let api = AlignmentAPIStub(payload: try payload(provider: .agora))
        let service = RealtimeSessionService(apiService: api, requestedProvider: .trtc)
        do {
            _ = try await service.createSession(modelID: "x2.2")
            XCTFail("Expected the provider mismatch to fail")
        } catch {
            XCTAssertEqual((error as? XmaxError)?.code, .sessionError)
        }
        XCTAssertEqual(api.requests.map { $0.1 }, ["/session", "/session/session"])
        XCTAssertEqual(api.requests.last?.0, .delete)
    }

    func testIncompleteProviderCredentialsCloseTheNewSession() async throws {
        for (provider, missingKey) in [
            (RtcProvider.agora, "provider"), (.trtc, "user_sig"),
            (.trtc, "private_map_key_with_string_room_id"), (.vertc, "room_token")
        ] {
            var body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload(provider: provider)) as? [String: Any])
            var extra = try XCTUnwrap(body["modelExtra"] as? [String: Any])
            extra.removeValue(forKey: missingKey)
            body["modelExtra"] = extra
            let api = AlignmentAPIStub(payload: try JSONSerialization.data(withJSONObject: body))
            let service = RealtimeSessionService(apiService: api, requestedProvider: provider)
            do {
                _ = try await service.createSession(modelID: "x2.2")
                XCTFail("Expected incomplete credentials to fail: \(missingKey)")
            } catch {
                XCTAssertEqual((error as? XmaxError)?.code, .sessionError)
            }
            XCTAssertEqual(api.requests.last?.0, .delete)
            XCTAssertEqual(api.requests.last?.1, "/session/session")
        }
    }

    func testProviderCredentialsAcceptNumericAppIDsAndBusinessIdentityFallbacks() async throws {
        for provider in [RtcProvider.trtc, .vertc] {
            var body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload(provider: provider)) as? [String: Any])
            var extra = try XCTUnwrap(body["modelExtra"] as? [String: Any])
            extra["rtc_app_id"] = 12345
            extra["bot_name"] = "result-bot"
            extra.removeValue(forKey: "rtc_bot_id")
            extra.removeValue(forKey: "user_id")
            body["modelExtra"] = extra
            let service = RealtimeSessionService(
                apiService: AlignmentAPIStub(payload: try JSONSerialization.data(withJSONObject: body)),
                requestedProvider: provider
            )
            let session = try await service.createSession(modelID: "x2.2")
            let connection = try XCTUnwrap(session.connection)
            XCTAssertEqual(connection.room.appID, "12345")
            XCTAssertEqual(connection.botName, "result-bot")
            if case .trtc(_, _, let businessID) = connection.room.credentials {
                XCTAssertEqual(connection.room.userID, "rtc-user")
                XCTAssertEqual(businessID, "business-user")
            } else {
                XCTAssertEqual(connection.room.userID, "business-user")
            }
        }
    }

    func testOptionalProviderEnginesUseTheirOwnFactoriesAndDestructors() async throws {
        for provider in [RtcProvider.trtc, .vertc] {
            let engine = RtcPlatformStub()
            let count = AlignmentCounter()
            let previous = RtcAdapterRegistry.replace(nil, for: provider)
            defer { RtcAdapterRegistry.replace(previous, for: provider) }
            RtcAdapterRegistry.register(provider: provider, makeEngine: { engine }, destroyEngine: { count.increment() })
            let manager = RtcEngineManager(makeEngine: { _ in
                XCTFail("An optional provider must not fall back to Agora")
                return nil
            })
            let lease = try await manager.acquire(provider: provider)
            XCTAssertTrue(lease.engine === engine)
            await manager.release(lease)
            XCTAssertEqual(count.value, 1)
        }
    }

    func testUnavailableProviderFailsWithoutFallingBackToAgora() async {
        let previous = RtcAdapterRegistry.replace(nil, for: .trtc)
        defer { RtcAdapterRegistry.replace(previous, for: .trtc) }
        let manager = RtcEngineManager(makeEngine: { _ in
            XCTFail("Missing adapters must not fall back to Agora")
            return nil
        })
        do {
            _ = try await manager.acquire(provider: .trtc)
            XCTFail("Expected the missing adapter to fail")
        } catch {
            XCTAssertEqual((error as? XmaxError)?.code, .rtcError)
        }
    }

    func testRtcManagerRejectsRoomCredentialsForAnotherProvider() async {
        let manager = RtcManager(provider: .trtc)
        do {
            try await manager.joinRoom(configuration: RoomJoinConfiguration(roomID: "room", userID: "user", token: "token"))
            XCTFail("Expected mismatched room credentials to fail")
        } catch {
            XCTAssertEqual((error as? XmaxError)?.code, .sessionError)
        }
    }

    func testGenerationInputFrameRateLimitDoesNotRestrictNonInputFormats() throws {
        XCTAssertNoThrow(try RealtimeVideoFormat(width: 1280, height: 704, fps: 30).validateForGeneration())
        let faster = RealtimeVideoFormat(width: 1280, height: 704, fps: 60)
        XCTAssertNoThrow(try faster.validate())
        XCTAssertThrowsError(try faster.validateForGeneration()) { error in
            XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
        }
    }

    func testCameraCreationRejectsInvalidInputBeforeInitializingRTC() async throws {
        for (fps, warmup) in [(60, Int64(0)), (30, Int64(-1))] {
            let rtc = RtcManagingStub()
            let configuration = RealtimeConfiguration(model: .x2_2)
            let manager = XmaxRealtimeManager(
                options: configuration,
                components: XmaxRealtimeFactory.make(
                    options: configuration,
                    apiService: AlignmentAPIStub(payload: Data()),
                    rtcManager: rtc
                )
            )
            do {
                _ = try await manager.createLocalCameraStream(
                    videoFormat: RealtimeVideoFormat(width: 1920, height: 1080, fps: fps),
                    warmupMs: warmup
                )
                XCTFail("Expected invalid camera input to fail")
            } catch {
                XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
            }
            XCTAssertTrue(rtc.calls.isEmpty)
            await manager.close()
        }
    }

    private func payload(provider: RtcProvider) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "sessionUid": "session", "status": "ACTIVE", "userUid": "business-user",
            "modelExtra": [
                "provider": provider.rawValue, "room_id": "room", "rtc_user_id": "rtc-user",
                "rtc_app_id": provider == .agora ? RtcEngineManager.defaultAppID : "12345",
                "room_token": "token", "rtc_bot_id": "bot", "user_sig": "signature",
                "private_map_key_with_string_room_id": "map-key", "user_id": "business-user"
            ]
        ])
    }
}

private final class AlignmentCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class AlignmentAPIStub: ApiServicing, @unchecked Sendable {
    private let payload: Data
    private let lock = NSLock()
    private var recorded: [(ApiMethod, String, Data?)] = []
    var requests: [(ApiMethod, String, Data?)] { lock.withLock { recorded } }
    init(payload: Data) { self.payload = payload }
    func request<Response: Decodable & Sendable>(
        _ method: ApiMethod, path: String, body: Data?, as responseType: Response.Type,
        onSend: (@Sendable () -> Void)?
    ) async throws -> Response {
        lock.withLock { recorded.append((method, path, body)) }
        onSend?()
        return try JSONDecoder().decode(responseType, from: method == .delete ? Data("{}".utf8) : payload)
    }
}
