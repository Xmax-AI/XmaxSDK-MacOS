import Foundation
import XCTest
@_spi(RTCAdapter) @testable import XmaxSDK

@MainActor
final class RealtimeEventRelayServiceTests: XCTestCase {
    func testRelayPreservesCompleteCommandAndAcceptsNewAndDuplicateReceipts() async throws {
        let message =
            #"{"event":"start","xid":"command-1","uid":"task","params":{"prompt":"换装🙂","face_replace":true,"size":[1080,1920]}}"#
        for accepted in [true, false] {
            let response = try JSONSerialization.data(withJSONObject: [
                "xid": "command-1", "accepted": accepted,
            ])
            let api = RelayTestApiService { _ in response }
            let service = RealtimeEventRelayService(apiService: api)
            try await service.relay(sessionID: "session", modelID: "instance", message: message)
            XCTAssertEqual(api.requests.count, 1)
            let request = try XCTUnwrap(api.requests.first)
            XCTAssertEqual(request.method, .post)
            XCTAssertEqual(request.path, "/client-event/relay")
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: Any]
            )
            XCTAssertEqual(body["sessionId"] as? String, "session")
            XCTAssertEqual(body["modelId"] as? String, "instance")
            let original =
                try JSONSerialization.jsonObject(with: Data(message.utf8)) as? NSDictionary
            XCTAssertEqual(body["data"] as? NSDictionary, original)
        }
    }

    func testInvalidReceiptsAreRejectedWithoutRetrying() async {
        for response in [
            #"{}"#,
            #"{"xid":"other","accepted":true}"#,
            #"{"xid":7,"accepted":true}"#,
            #"{"xid":"command-1"}"#,
            #"{"xid":"command-1","accepted":"false"}"#,
            #"{"xid":"command-1","accepted":1}"#,
            #"{"xid":"command-1","accepted":null}"#,
        ] {
            let api = RelayTestApiService { _ in Data(response.utf8) }
            do {
                try await RealtimeEventRelayService(apiService: api).relay(
                    sessionID: "session",
                    modelID: "instance",
                    message: command
                )
                XCTFail("Expected invalid receipt rejection")
            } catch {
                XCTAssertEqual(XmaxError.from(error).code, .apiError)
            }
            XCTAssertEqual(api.requests.count, 1)
        }
    }

    func testInvalidCommandsReportInternalErrorWithoutStartingHTTPRequest() async {
        let api = RelayTestApiService { _ in Data() }
        let service = RealtimeEventRelayService(apiService: api)
        for message in [
            "{",
            "[]",
            #"{"xid":"command-1"}"#,
            #"{"event":"start"}"#,
            #"{"event":7,"xid":"command-1"}"#,
            #"{"event":"start","xid":7}"#
        ] {
            do {
                try await service.relay(sessionID: "session", modelID: "instance", message: message)
                XCTFail("Expected invalid command rejection")
            } catch {
                XCTAssertEqual(XmaxError.from(error).code, .internalError)
                XCTAssertTrue(api.requests.isEmpty)
            }
        }
    }

    func testRelayPreservesAPIFailuresWithoutRetrying() async {
        for error in [
            XmaxError(code: .apiError, message: "Rejected", apiCode: 1003, httpStatus: 403),
            XmaxError(code: .networkError, message: "Offline"),
        ] {
            let api = RelayTestApiService { _ in throw error }
            do {
                try await RealtimeEventRelayService(apiService: api).relay(
                    sessionID: "session",
                    modelID: "instance",
                    message: command
                )
                XCTFail("Expected relay failure")
            } catch let received {
                XCTAssertEqual(received as? XmaxError, error)
            }
            XCTAssertEqual(api.requests.count, 1)
        }
    }

    func testCancellationReachesInFlightRequest() async throws {
        let entered = expectation(description: "HTTP request entered")
        let cancelled = expectation(description: "HTTP request cancelled")
        let api = RelayTestApiService { _ in
            entered.fulfill()
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return Data()
            } catch {
                if Task.isCancelled { cancelled.fulfill() }
                throw error
            }
        }
        let service = RealtimeEventRelayService(apiService: api)
        let message = command
        let task = Task {
            try await service.relay(sessionID: "session", modelID: "instance", message: message)
        }
        await fulfillment(of: [entered], timeout: 1)
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError || XmaxError.from(error).code == .cancelled)
        }
        await fulfillment(of: [cancelled], timeout: 1)
        XCTAssertEqual(api.requests.count, 1)
    }

    func testFactoryUsesModelSignalingRulesAndRelaysOnlyWithAnInstanceID() async throws {
        var cases: [(RealtimeConfiguration, String?, Bool)] = RealtimeModel.allCases.flatMap { model in
            [(RealtimeConfiguration(model: model, isFrameInterpolationEnabled: false, isAdaptiveQualityEnabled: false), nil, true),
             (RealtimeConfiguration(model: model, isFrameInterpolationEnabled: false, isAdaptiveQualityEnabled: false), "instance", true)]
        }
        cases.append((try RealtimeConfiguration(model: "future-model", isFrameInterpolationEnabled: false, isAdaptiveQualityEnabled: false), "instance", false))
        for (options, modelID, usesRedundantSignaling) in cases {
            var payload: [String: Any] = [
                "sessionUid": "session", "status": "ACTIVE",
                "modelExtra": [
                    "room_id": "room", "room_token": "token", "rtc_user_id": "user",
                    "rtc_bot_id": "bot", "rtc_app_id": RtcEngineManager.defaultAppID,
                ],
            ]
            payload["modelUid"] = modelID
            let session = try JSONSerialization.data(withJSONObject: payload)
            let api = RelayTestApiService { request in
                if request.path == "/session" { return session }
                if request.path == "/client-event/relay" {
                    let body =
                        try JSONSerialization.jsonObject(with: XCTUnwrap(request.body))
                        as! [String: Any]
                    let data = body["data"] as! [String: Any]
                    return try JSONSerialization.data(withJSONObject: [
                        "xid": data["xid"]!, "accepted": false,
                    ])
                }
                return Data(#"{"sessionUid":"session","status":"ACTIVE"}"#.utf8)
            }
            let rtc = RtcManagingStub()
            let components = XmaxRealtimeFactory.make(
                options: options,
                apiService: api,
                rtcManager: rtc
            )
            let manager = XmaxRealtimeManager(options: options, components: components)
            let local = try await manager.createExternalVideoStream(
                source: RealtimeExternalVideoSourceStub()
            )
            let starting = Task {
                try await manager.startGeneration(
                    localStream: local,
                    context: RealtimeContext(prompt: "first")
                )
            }
            await eventually { self.messages(rtc).contains { $0.contains("\"start\"") } }
            rtc.emitRemoteVideoAvailable(stream: RemoteStream(roomID: "room", userID: "bot"))
            await eventually {
                rtc.calls.contains(
                    .setRemoteVideoFrameListener(
                        RemoteStream(roomID: "room", userID: "bot"),
                        enabled: true
                    )
                )
            }
            try rtc.emitRemoteVideoFrame()
            _ = try await starting.value
            let request = try XCTUnwrap(api.requests.first { $0.path == "/session" })
            let requestBody = try JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: String]
            XCTAssertEqual(requestBody, ["model": options.requestedModelID])
            try await manager.startGeneration(context: RealtimeContext(prompt: "second"))
            try await manager.setDownlinkQualityLevel(.l3)
            let expectsRelay = usesRedundantSignaling && modelID != nil
            if expectsRelay {
                await eventually {
                    api.requests.filter { $0.path == "/client-event/relay" }.count == 3
                }
                let controls = try messages(rtc).compactMap { message -> [String: Any]? in
                    let object =
                        try JSONSerialization.jsonObject(with: Data(message.utf8)) as! [String: Any]
                    return ["start", "change_condition", "change_target_size"].contains(
                        object["event"] as? String ?? ""
                    ) ? object : nil
                }
                XCTAssertEqual(controls.count, 3)
                for request in api.requests where request.path == "/client-event/relay" {
                    let body =
                        try JSONSerialization.jsonObject(with: XCTUnwrap(request.body))
                        as! [String: Any]
                    XCTAssertEqual(body["sessionId"] as? String, "session")
                    XCTAssertEqual(body["modelId"] as? String, modelID)
                    let data = body["data"] as! NSDictionary
                    let original = controls.first { $0["xid"] as? String == data["xid"] as? String }
                    XCTAssertEqual(data, original as NSDictionary?)
                }
            }
            if !usesRedundantSignaling {
                // Leave the first retry deadline behind while the room is still connected.
                try await Task.sleep(for: .milliseconds(400))
                let controls = try messages(rtc).compactMap { message -> String? in
                    let object = try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any]
                    return object?["event"] as? String
                }.filter { ["start", "change_condition", "change_target_size"].contains($0) }
                XCTAssertEqual(controls, ["start", "change_condition", "change_target_size"])
            }
            await manager.close()
            if !expectsRelay {
                XCTAssertFalse(api.requests.contains { $0.path == "/client-event/relay" })
            }
        }
    }

    func testDisconnectCancelsOldRelayAndReconnectRoutesToNewSession() async throws {
        let sequence = RelayTestSessionSequence()
        let entered = expectation(description: "First session relay entered")
        let cancelled = expectation(description: "First session relay cancelled")
        let api = RelayTestApiService { request in
            if request.path == "/session" {
                let index = sequence.next()
                return try JSONSerialization.data(withJSONObject: [
                    "sessionUid": "session-\(index)", "status": "ACTIVE", "modelUid": "instance-\(index)",
                    "modelExtra": [
                        "room_id": "room", "room_token": "token", "rtc_user_id": "user",
                        "rtc_bot_id": "bot", "rtc_app_id": RtcEngineManager.defaultAppID,
                    ],
                ])
            }
            if request.path == "/client-event/relay" {
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as! [String: Any]
                if body["sessionId"] as? String == "session-1" {
                    entered.fulfill()
                    do {
                        try await Task.sleep(nanoseconds: 30_000_000_000)
                    } catch {
                        if Task.isCancelled { cancelled.fulfill() }
                        throw error
                    }
                }
                let data = body["data"] as! [String: Any]
                return try JSONSerialization.data(withJSONObject: ["xid": data["xid"]!, "accepted": true])
            }
            let sessionID = request.path.split(separator: "/").dropFirst().first ?? "session"
            return Data("{\"sessionUid\":\"\(sessionID)\",\"status\":\"ACTIVE\"}".utf8)
        }
        let rtc = RtcManagingStub()
        let options = RealtimeConfiguration(
            model: .x2_1, isFrameInterpolationEnabled: false, isAdaptiveQualityEnabled: false
        )
        let components = XmaxRealtimeFactory.make(options: options, apiService: api, rtcManager: rtc)
        let manager = XmaxRealtimeManager(options: options, components: components)
        let local = try await manager.createExternalVideoStream(source: RealtimeExternalVideoSourceStub())
        let remote = RemoteStream(roomID: "room", userID: "bot")
        for index in 1...2 {
            _ = try await manager.connect(localStream: local)
            let messageCount = messages(rtc).count
            let subscriptionCount = rtc.calls.filter { $0 == .setRemoteVideoFrameListener(remote, enabled: true) }.count
            let starting = Task { try await manager.startGeneration(context: RealtimeContext(prompt: "session \(index)")) }
            await eventually {
                self.messages(rtc).dropFirst(messageCount).contains { $0.contains("\"start\"") }
            }
            rtc.emitRemoteVideoAvailable(stream: remote)
            await eventually {
                rtc.calls.filter { $0 == .setRemoteVideoFrameListener(remote, enabled: true) }.count > subscriptionCount
            }
            try rtc.emitRemoteVideoFrame()
            try await starting.value
            if index == 1 { await fulfillment(of: [entered], timeout: 2) }
            await eventually { api.requests.filter { $0.path == "/client-event/relay" }.count == index }
            await manager.disconnect()
            if index == 1 { await fulfillment(of: [cancelled], timeout: 2) }
        }
        let bodies = try api.requests.filter { $0.path == "/client-event/relay" }.map {
            try JSONSerialization.jsonObject(with: XCTUnwrap($0.body)) as! [String: Any]
        }
        XCTAssertEqual(bodies.compactMap { $0["sessionId"] as? String }, ["session-1", "session-2"])
        XCTAssertEqual(bodies.compactMap { $0["modelId"] as? String }, ["instance-1", "instance-2"])
        await manager.close()
    }

    private var command: String { #"{"event":"start","xid":"command-1","uid":"task"}"# }

    private func messages(_ rtc: RtcManagingStub) -> [String] {
        rtc.calls.compactMap {
            if case .sendRoomMessage(let message) = $0 { return message }
            return nil
        }
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<1_000 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(condition())
    }
}

private struct RelayTestRequest: Sendable {
    let method: ApiMethod
    let path: String
    let body: Data?
}

private final class RelayTestSessionSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock { value += 1; return value }
    }
}

private final class RelayTestApiService: ApiServicing, @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequests: [RelayTestRequest] = []
    private let response: @Sendable (RelayTestRequest) async throws -> Data

    init(response: @escaping @Sendable (RelayTestRequest) async throws -> Data) {
        self.response = response
    }

    var requests: [RelayTestRequest] { lock.withLock { storedRequests } }

    func request<Response: Decodable & Sendable>(
        _ method: ApiMethod,
        path: String,
        body: Data?,
        as responseType: Response.Type,
        onSend: (@Sendable () -> Void)?
    ) async throws -> Response {
        let request = RelayTestRequest(method: method, path: path, body: body)
        lock.withLock { storedRequests.append(request) }
        return try JSONDecoder().decode(responseType, from: await response(request))
    }
}
