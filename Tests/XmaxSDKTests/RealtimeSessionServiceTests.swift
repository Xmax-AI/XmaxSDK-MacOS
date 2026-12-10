//
//  RealtimeSessionServiceTests.swift
//  XmaxSDK
//  Repo: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/WengYuehTing
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import Foundation
import XCTest
@_spi(RTCAdapter) @testable import XmaxSDK

final class RealtimeSessionServiceTests: XCTestCase {
    func testCreateSessionSendsX22ModelIdentifiers() async throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "sessionUid": "session",
            "status": "ACTIVE",
            "modelUid": "instance",
            "modelExtra": [
                "room_id": "room", "room_token": "token", "rtc_user_id": "user",
                "rtc_bot_id": "bot", "rtc_app_id": RtcEngineManager.defaultAppID
            ]
        ])
        for model in [RealtimeModel.x2_2, .x2_2_flash] {
            let api = RealtimeApiServiceStub(responses: [.success(payload)])
            let service = RealtimeSessionService(apiService: api)

            let session = try await service.createSession(modelID: model.rawValue)

            XCTAssertEqual(session.id, "session")
            XCTAssertEqual(session.modelID, "instance")
            let request = try XCTUnwrap(api.requests.first)
            XCTAssertEqual(request.method, .post)
            XCTAssertEqual(request.path, "/session")
            let body = try XCTUnwrap(request.body)
            XCTAssertEqual(
                try JSONSerialization.jsonObject(with: body) as? [String: String],
                ["model": model.rawValue]
            )
        }
    }

    func testHeartbeatObserverReceivesFirstAndPeriodicSendsAndSupportsReplacementAndRemoval() async throws {
        let payload = Data(#"{"sessionUid":"session","status":"ACTIVE"}"#.utf8)
        let pending = PendingRealtimeApiResponse()
        let api = RealtimeApiServiceStub(responses: [.pending(pending), .success(payload), .success(payload)])
        let sleeper = ManualRealtimeHeartbeatSleeper()
        let service = RealtimeSessionService(apiService: api, heartbeatSleeper: sleeper.sleeper)
        defer { service.stopHeartbeat() }
        let first = HeartbeatRecorder()
        service.setHeartbeatListener { first.append($0) }
        XCTAssertTrue(first.sessionIDs.isEmpty)
        service.startHeartbeat(sessionID: "session", firstHeartbeatGraceSeconds: 7) { _, _ in
            XCTFail("Valid heartbeats must keep running")
        }
        await waitForRequest(api)
        XCTAssertEqual(first.sessionIDs, ["session"], "The HTTP response is still pending")
        let initial = try JSONSerialization.jsonObject(with: XCTUnwrap(api.requests.first?.body)) as? [String: Int]
        XCTAssertEqual(initial, ["firstHeartbeatGraceSeconds": 7])

        let replacement = HeartbeatRecorder()
        service.setHeartbeatListener { replacement.append($0) }
        XCTAssertTrue(replacement.sessionIDs.isEmpty)
        pending.resolve(.success(payload))
        sleeper.resume()
        await waitForRequest(api, count: 2)
        XCTAssertEqual(first.sessionIDs, ["session"])
        XCTAssertEqual(replacement.sessionIDs, ["session"])
        XCTAssertNil(api.requests[1].body)

        service.setHeartbeatListener(nil)
        sleeper.resume()
        await waitForRequest(api, count: 3)
        XCTAssertEqual(replacement.sessionIDs, ["session"])
    }

    func testHeartbeatObserverRunsBeforeARequestEventuallyFails() async {
        let pending = PendingRealtimeApiResponse()
        let api = RealtimeApiServiceStub(responses: [.pending(pending)])
        let service = RealtimeSessionService(apiService: api)
        defer { service.stopHeartbeat() }
        let sends = HeartbeatRecorder()
        let failed = expectation(description: "Heartbeat failure")
        service.setHeartbeatListener { sends.append($0) }
        service.startHeartbeat(sessionID: "failed-session", firstHeartbeatGraceSeconds: 0) { sessionID, error in
            XCTAssertEqual(sessionID, "failed-session")
            XCTAssertEqual(error.code, .networkError)
            failed.fulfill()
        }
        await waitForRequest(api)
        XCTAssertEqual(sends.sessionIDs, ["failed-session"])
        pending.resolve(.failure(XmaxError(code: .networkError, message: "Send failed")))
        await fulfillment(of: [failed], timeout: 1)
        XCTAssertEqual(sends.sessionIDs, ["failed-session"])
    }

    func testHeartbeatObserverCanStopTheHeartbeatWithoutDeadlocking() async {
        let api = RealtimeApiServiceStub(responses: [
            .success(Data(#"{"sessionUid":"session","status":"ACTIVE"}"#.utf8))
        ])
        let service = RealtimeSessionService(apiService: api)
        defer { service.setHeartbeatListener(nil) }
        let stopped = expectation(description: "Heartbeat stopped from observer")
        service.setHeartbeatListener { _ in
            service.stopHeartbeat()
            stopped.fulfill()
        }
        service.startHeartbeat(sessionID: "session", firstHeartbeatGraceSeconds: 0) { _, _ in
            XCTFail("Cancelled heartbeats must not report failures")
        }
        await fulfillment(of: [stopped], timeout: 1)
    }

    func testHeartbeatObserverRemainsRegisteredForANewSessionAfterStopping() async {
        let api = RealtimeApiServiceStub(responses: [
            .success(Data(#"{"sessionUid":"first","status":"ACTIVE"}"#.utf8)),
            .success(Data(#"{"sessionUid":"second","status":"ACTIVE"}"#.utf8))
        ])
        let service = RealtimeSessionService(apiService: api)
        defer { service.stopHeartbeat() }
        let sends = HeartbeatRecorder()
        service.setHeartbeatListener { sends.append($0) }
        for (index, sessionID) in ["first", "second"].enumerated() {
            service.startHeartbeat(sessionID: sessionID, firstHeartbeatGraceSeconds: 0) { _, _ in
                XCTFail("Valid heartbeats must not fail")
            }
            await waitForRequest(api, count: index + 1)
            service.stopHeartbeat()
        }
        XCTAssertEqual(sends.sessionIDs, ["first", "second"])
    }

    func testInvalidAgoraAppIDClosesCreatedSessionAndPreservesOriginalError() async throws {
        let payload = Data(#"{"sessionUid":"invalid-app","userUid":"user","modelExtra":{"room_id":"room","room_token":"token","rtc_user_id":"account","rtc_bot_id":"bot","rtc_app_id":"other-app"}}"#.utf8)
        let api = RealtimeApiServiceStub(responses: [.success(payload), .success(Data("{}".utf8))])
        let service = RealtimeSessionService(apiService: api)
        do {
            _ = try await service.createSession(modelID: "x2.1")
            XCTFail("Expected invalid Agora app ID")
        } catch {
            XCTAssertEqual((error as? XmaxError)?.code, .sessionError)
        }
        XCTAssertEqual(api.requests.map(\.path), ["/session", "/session/invalid-app"])
        XCTAssertEqual(api.requests.last?.method, .delete)
    }

    func testCreateSessionRetainsOptionalModelInstanceIdentifier() async throws {
        let cases: [(Any?, String?)] = [(nil, nil), (" instance ", "instance"), ("  ", nil), (7, nil)]
        for (modelUID, expected) in cases {
            var payload: [String: Any] = [
                "sessionUid": "session", "status": "ACTIVE",
                "modelExtra": [
                    "room_id": "room", "room_token": "token", "rtc_user_id": "user",
                    "rtc_bot_id": "bot", "rtc_app_id": RtcEngineManager.defaultAppID
                ]
            ]
            payload["modelUid"] = modelUID
            let api = RealtimeApiServiceStub(responses: [.success(try JSONSerialization.data(withJSONObject: payload))])
            let session = try await RealtimeSessionService(apiService: api).createSession(modelID: "x2.1")
            XCTAssertEqual(session.modelID, expected)
        }
    }

    func testMissingRTCAccountDoesNotFallBackToBusinessUserID() async throws {
        let payload = Data(#"{"sessionUid":"missing-account","userUid":"business-user","modelExtra":{"room_id":"room","room_token":"token","rtc_bot_id":"bot","rtc_app_id":"5588dfe2e7874bd08ea28f4968ec2d40"}}"#.utf8)
        let api = RealtimeApiServiceStub(responses: [.success(payload), .success(Data("{}".utf8))])
        do {
            _ = try await RealtimeSessionService(apiService: api).createSession(modelID: "x2.1")
            XCTFail("Expected missing RTC account")
        } catch {
            XCTAssertEqual((error as? XmaxError)?.code, .sessionError)
        }
        XCTAssertEqual(api.requests.last?.path, "/session/missing-account")
    }

    func testCreateSessionParsesObjectConnectionAndNormalizesValues() async throws {
        let payload = try JSONSerialization.data(
            withJSONObject: [
                "sessionUid": " session-1 ",
                "userUid": " user-1 ",
                "status": " ACTIVE ",
                "modelExtra": [
                    "room_id": " room-1 ",
                    "room_token": " token-1 ",
                    "rtc_user_id": " rtc-user-1 ",
                    "rtc_bot_id": " bot-1 ",
                    "rtc_app_id": RtcEngineManager.defaultAppID
                ]
            ]
        )
        let apiService = RealtimeApiServiceStub(
            responses: [.success(payload)]
        )
        let service = RealtimeSessionService(apiService: apiService)

        let session = try await service.createSession(modelID: "x2.1")

        XCTAssertEqual(
            session,
            RealtimeSession(
                id: "session-1",
                userID: "user-1",
                status: "ACTIVE",
                connection: RealtimeSessionConnection(
                    roomID: "room-1",
                    userID: "rtc-user-1",
                    token: "token-1",
                    botName: "bot-1"
                ),
                closeReason: nil
            )
        )
        let request = try XCTUnwrap(apiService.requests.first)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/session")
        let body = try XCTUnwrap(request.body)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: body) as? [String: String],
            ["model": "x2.1"]
        )
    }

    func testCreateSessionParsesJSONStringWithSeparateRTCAccount() async throws {
        let modelExtra = #"{"room_id":"room-2","room_token":"token-2","rtc_user_id":"rtc-user-2","rtc_bot_id":"bot-2","rtc_app_id":"5588dfe2e7874bd08ea28f4968ec2d40"}"#
        let payload = try JSONSerialization.data(
            withJSONObject: [
                "sessionUid": "session-2",
                "userUid": "user-2",
                "modelExtra": modelExtra
            ]
        )
        let apiService = RealtimeApiServiceStub(
            responses: [.success(payload)]
        )
        let service = RealtimeSessionService(apiService: apiService)

        let session = try await service.createSession(modelID: "x2.1")

        XCTAssertEqual(
            session.connection,
            RealtimeSessionConnection(
                roomID: "room-2",
                userID: "rtc-user-2",
                token: "token-2",
                botName: "bot-2"
            )
        )
    }

    func testCreateSessionRejectsMissingIdentifier() async {
        let apiService = RealtimeApiServiceStub(
            responses: [.success(Data(#"{"modelExtra":{}}"#.utf8))]
        )
        let service = RealtimeSessionService(apiService: apiService)

        do {
            _ = try await service.createSession(modelID: "x2.1")
            XCTFail("Expected invalid session data to fail")
        } catch {
            XCTAssertEqual(
                error as? XmaxError,
                XmaxError(
                    code: .sessionError,
                    message: "Invalid session response"
                )
            )
        }
    }

    func testCreateSessionRejectsInvalidConnectionAndClosesSession() async {
        for response in [
            #"{"sessionUid":"session-3","modelExtra":{"room_id":"room-3"}}"#,
            #"{"sessionUid":"session-3","modelExtra":"not-json"}"#,
            #"{"sessionUid":"session-3","modelExtra":42}"#
        ] {
            let apiService = RealtimeApiServiceStub(
                responses: [.success(Data(response.utf8)), .success(Data("{}".utf8))]
            )
            let service = RealtimeSessionService(apiService: apiService)

            do {
                _ = try await service.createSession(modelID: "x2.1")
                XCTFail("Expected invalid RTC information to fail")
            } catch {
                XCTAssertEqual(
                    error as? XmaxError,
                    XmaxError(
                        code: .sessionError,
                        message: "Session does not contain complete RTC join information"
                    )
                )
            }
            XCTAssertEqual(apiService.requests.map(\.path), ["/session", "/session/session-3"])
            XCTAssertEqual(apiService.requests.last?.method, .delete)
        }
    }

    func testCloseSessionUsesDeleteEndpoint() async throws {
        let apiService = RealtimeApiServiceStub(
            responses: [.success(Data("{}".utf8))]
        )
        let service = RealtimeSessionService(apiService: apiService)

        try await service.closeSession(sessionID: "session-4")

        XCTAssertEqual(
            apiService.requests,
            [
                RealtimeApiRequest(
                    method: .delete,
                    path: "/session/session-4",
                    body: nil
                )
            ]
        )
    }

    func testFirstHeartbeatIsImmediateAndOnlyItIncludesStartupGrace() async throws {
        let response = Data(#"{"sessionUid":"session-5","status":"ACTIVE"}"#.utf8)
        let api = RealtimeApiServiceStub(responses: [.success(response), .success(response)])
        let sleeper = ManualRealtimeHeartbeatSleeper()
        let service = RealtimeSessionService(apiService: api, heartbeatSleeper: sleeper.sleeper)
        service.startHeartbeat(sessionID: "session-5", firstHeartbeatGraceSeconds: 9) { _, _ in
            XCTFail("Valid heartbeats must keep the connection")
        }
        await waitForRequest(api)
        let body = try XCTUnwrap(api.requests.first?.body)
        let fields = try JSONSerialization.jsonObject(with: body) as? [String: Int]
        XCTAssertEqual(fields, ["firstHeartbeatGraceSeconds": 9])
        XCTAssertEqual(api.requests.count, 1)
        sleeper.resume()
        await waitForRequest(api, count: 2)
        XCTAssertNil(api.requests[1].body)
        service.stopHeartbeat()
    }

    func testHeartbeatReportsInactiveSessionAndStopsCycle() async {
        let apiService = RealtimeApiServiceStub(
            responses: [
                .success(
                    Data(
                        #"""
                        {
                            "sessionUid": "session-5",
                            "status": "CLOSED",
                            "closeReason": "generation ended"
                        }
                        """#.utf8
                    )
                )
            ]
        )
        let manualSleeper = ManualRealtimeHeartbeatSleeper()
        let service = RealtimeSessionService(
            apiService: apiService,
            heartbeatSleeper: manualSleeper.sleeper
        )
        let failure = expectation(description: "heartbeat failure")

        service.startHeartbeat(sessionID: "session-5", firstHeartbeatGraceSeconds: 0) { sessionID, error in
            XCTAssertEqual(sessionID, "session-5")
            XCTAssertEqual(
                error,
                XmaxError(
                    code: .sessionError,
                    message: "generation ended"
                )
            )
            failure.fulfill()
        }

        await fulfillment(of: [failure], timeout: 1)
        XCTAssertEqual(apiService.requests.count, 1)
        XCTAssertEqual(apiService.requests.first?.method, .put)
        XCTAssertEqual(
            apiService.requests.first?.path,
            "/session/session-5/heartbeat"
        )
    }

    func testStoppedHeartbeatIgnoresLateRequestFailure() async {
        let pendingResponse = PendingRealtimeApiResponse()
        let apiService = RealtimeApiServiceStub(
            responses: [.pending(pendingResponse)]
        )
        let manualSleeper = ManualRealtimeHeartbeatSleeper()
        let service = RealtimeSessionService(
            apiService: apiService,
            heartbeatSleeper: manualSleeper.sleeper
        )
        let failure = expectation(description: "stale failure ignored")
        failure.isInverted = true

        service.startHeartbeat(sessionID: "session-6", firstHeartbeatGraceSeconds: 0) { _, _ in
            failure.fulfill()
        }
        await waitForRequest(apiService)

        service.stopHeartbeat()
        pendingResponse.resolve(
            .failure(
                XmaxError(code: .networkError, message: "late failure")
            )
        )

        await fulfillment(of: [failure], timeout: 0.05)
        XCTAssertEqual(apiService.requests.count, 1)
    }
}

private extension RealtimeSessionServiceTests {
    func waitForRequest(_ apiService: RealtimeApiServiceStub, count: Int = 1) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while apiService.requests.count < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertGreaterThanOrEqual(apiService.requests.count, count)
    }
}

private final class HeartbeatRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSessionIDs: [String] = []

    var sessionIDs: [String] { lock.withLock { storedSessionIDs } }

    func append(_ sessionID: String) {
        lock.withLock { storedSessionIDs.append(sessionID) }
    }
}

private struct RealtimeApiRequest: Equatable, Sendable {
    let method: ApiMethod
    let path: String
    let body: Data?
}

private final class RealtimeApiServiceStub: ApiServicing, @unchecked Sendable {

    /// Concurrent state
    private let lock = NSLock()
    private var storedResponses: [RealtimeApiResponse]
    private var storedRequests: [RealtimeApiRequest] = []

    init(responses: [RealtimeApiResponse]) {
        storedResponses = responses
    }

    var requests: [RealtimeApiRequest] {
        lock.withLock { storedRequests }
    }

    func request<Response: Decodable & Sendable>(
        _ method: ApiMethod,
        path: String,
        body: Data?,
        as responseType: Response.Type,
        onSend: (@Sendable () -> Void)?
    ) async throws -> Response {
        try Task.checkCancellation()
        onSend?()
        let behavior: RealtimeApiResponse = try lock.withLock {
            storedRequests.append(
                RealtimeApiRequest(method: method, path: path, body: body)
            )
            guard !storedResponses.isEmpty else {
                throw XmaxError(
                    code: .internalError,
                    message: "Missing test API response"
                )
            }
            return storedResponses.removeFirst()
        }

        let data: Data
        switch behavior {
        case .success(let value):
            data = value
        case .failure(let error):
            throw error
        case .pending(let response):
            data = try await response.value()
        }
        return try JSONDecoder().decode(responseType, from: data)
    }
}

private enum RealtimeApiResponse: Sendable {
    case success(Data)
    case failure(XmaxError)
    case pending(PendingRealtimeApiResponse)
}

private final class PendingRealtimeApiResponse: @unchecked Sendable {

    /// Concurrent state
    private let lock = NSLock()
    private var continuation: CheckedContinuation<
        Result<Data, XmaxError>,
        Never
    >?
    private var resolvedValue: Result<Data, XmaxError>?

    func value() async throws -> Data {
        let result = await withCheckedContinuation { continuation in
            let immediateValue: Result<Data, XmaxError>? = lock.withLock {
                if let resolvedValue {
                    return resolvedValue
                }
                self.continuation = continuation
                return nil
            }
            if let immediateValue {
                continuation.resume(returning: immediateValue)
            }
        }
        return try result.get()
    }

    func resolve(_ result: Result<Data, XmaxError>) {
        let continuation: CheckedContinuation<
            Result<Data, XmaxError>,
            Never
        >? = lock.withLock {
            guard resolvedValue == nil else {
                return nil
            }
            resolvedValue = result
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        continuation?.resume(returning: result)
    }
}

private final class ManualRealtimeHeartbeatSleeper: @unchecked Sendable {

    /// Asynchronous event stream
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        var continuation: AsyncStream<Void>.Continuation?
        stream = AsyncStream { continuation = $0 }
        self.continuation = continuation!
    }

    var sleeper: HeartbeatSleeper {
        HeartbeatSleeper { [stream] in
            var iterator = stream.makeAsyncIterator()
            guard await iterator.next() != nil else {
                throw CancellationError()
            }
            try Task.checkCancellation()
        }
    }

    func resume() {
        continuation.yield()
    }
}
