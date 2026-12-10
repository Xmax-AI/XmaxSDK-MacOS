//
//  XmaxRealtimeGenerationManagerTests.swift
//  XmaxSDK
//  Repo: https://github.com/Xmax-AI/XmaxSDK-MacOS
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/WengYuehTing
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import XCTest
@_spi(RTCAdapter) @testable import XmaxSDK

@MainActor
final class XmaxRealtimeGenerationManagerTests: XCTestCase {
    func testStartWaitsForProcessedFrameBeforeActivatingResultAudio() async throws {
        let components = try await makeComponents(automaticallyDeliversFrame: false)
        var completed = false
        let generation = Task {
            let id = try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "first frame"),
                ensureCurrent: {}
            )
            completed = true
            return id
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
        for _ in 0..<1000 {
            if components.rtcManager.calls.contains(.setRemoteVideoFrameListener(remoteStream, enabled: true)) { break }
            await Task.yield()
        }
        XCTAssertFalse(completed)
        XCTAssertFalse(components.rtcManager.calls.contains(.subscribeRemoteAudio(userID: "bot-user", subscribe: true)))
        try components.rtcManager.emitRemoteVideoFrame(width: 4, height: 4)
        let taskID = try await generation.value
        XCTAssertTrue(completed)
        XCTAssertTrue(components.rtcManager.calls.contains(.subscribeRemoteAudio(userID: "bot-user", subscribe: true)))
        try await components.manager.stop(taskID: taskID)
        await components.roomController.leave()
    }

    func testCancellationBeforeFirstFrameStopsThePendingGeneration() async throws {
        let components = try await makeComponents(automaticallyDeliversFrame: false)
        let generation = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "cancel before frame"),
                ensureCurrent: {
                    guard !Task.isCancelled else {
                        throw XmaxError(code: .cancelled, message: "Generation operation was cancelled")
                    }
                }
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
        for _ in 0..<1000 {
            if components.rtcManager.calls.contains(.setRemoteVideoFrameListener(remoteStream, enabled: true)) { break }
            await Task.yield()
        }
        generation.cancel()
        do {
            _ = try await generation.value
            XCTFail("Expected cancelled first-frame confirmation")
        } catch {
            XCTAssertEqual((error as? XmaxError)?.code, .cancelled)
        }
        XCTAssertTrue(decodedEvents(components.rtcManager).contains { $0["event"] as? String == "stop" })
        XCTAssertFalse(components.rtcManager.calls.contains(.subscribeRemoteAudio(userID: "bot-user", subscribe: true)))
        await components.roomController.leave()
    }

    func testFirstFrameFailureDoesNotCacheConditions() async throws {
        let components = try await makeComponents(
            automaticallyDeliversFrame: false, firstFrameTimeout: 20_000_000
        )
        let start = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "must not be cached"),
                faceRestoration: true, ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
        do { _ = try await start.value; XCTFail("Expected first-frame timeout") }
        catch { XCTAssertEqual((error as? XmaxError)?.code, .timeout) }
        await assertNoCachedConditions(components.manager)
        XCTAssertTrue(decodedEvents(components.rtcManager).contains { $0["event"] as? String == "stop" })
        await components.roomController.leave()
    }

    func testAudioActivationFailureDoesNotCacheConditions() async throws {
        let failure = XmaxError(code: .rtcError, message: "Audio activation failed")
        let components = try await makeComponents(rtcManager: RtcManagingStub(subscribeRemoteAudioError: failure))
        let start = Task {
            try await components.manager.start(
                videoFormat: videoFormat, context: RealtimeContext(prompt: "failed audio"),
                faceRestoration: true, ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
        do { _ = try await start.value; XCTFail("Expected audio activation failure") }
        catch { XCTAssertEqual(error as? XmaxError, failure) }
        await assertNoCachedConditions(components.manager)
        await components.roomController.leave()
    }

    func testInvalidationAfterAudioActivationDoesNotCacheConditions() async throws {
        let components = try await makeComponents()
        let rtc = components.rtcManager
        let start = Task {
            try await components.manager.start(
                videoFormat: videoFormat, context: RealtimeContext(prompt: "invalidated at commit"),
                faceRestoration: true,
                ensureCurrent: {
                    if rtc.calls.contains(.subscribeRemoteAudio(userID: "bot-user", subscribe: true)) {
                        throw XmaxError(code: .cancelled, message: "Generation was invalidated")
                    }
                }
            )
        }
        await waitForEvent("start", rtcManager: rtc)
        rtc.emitRemoteVideoAvailable(stream: remoteStream)
        do { _ = try await start.value; XCTFail("Expected invalidation after audio activation") }
        catch { XCTAssertEqual((error as? XmaxError)?.code, .cancelled) }
        await assertNoCachedConditions(components.manager)
        await components.roomController.leave()
    }

    func testFirstFrameFailurePreservesLastSuccessfulContextAndFaceRestoration() async throws {
        let components = try await makeComponents(
            automaticallyDeliversFrame: false, firstFrameTimeout: 500_000_000
        )
        let first = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "successful prompt", referencePath: "successful.png"),
                faceRestoration: true, ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        try await deliverFirstFrame(components.rtcManager)
        try await components.manager.stop(taskID: first.value)

        let failing = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "failed replacement", referencePath: "failed.png"),
                faceRestoration: false, ensureCurrent: {}
            )
        }
        await waitForEventCount("start", count: 2, rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
        do { _ = try await failing.value; XCTFail("Expected replacement first-frame failure") }
        catch { XCTAssertEqual((error as? XmaxError)?.code, .timeout) }
        let restoration = await components.manager.cachedFaceRestoration
        XCTAssertTrue(restoration)
        let retry = Task {
            try await components.manager.start(
                videoFormat: videoFormat, context: nil,
                faceRestoration: restoration, ensureCurrent: {}
            )
        }
        await waitForEventCount("start", count: 3, rtcManager: components.rtcManager)
        try await deliverFirstFrame(components.rtcManager)
        let taskID = try await retry.value
        let event = try XCTUnwrap(decodedEvents(components.rtcManager).last { $0["event"] as? String == "start" })
        let parameters = try XCTUnwrap(event["params"] as? [String: Any])
        XCTAssertEqual(parameters["prompt"] as? String, "successful prompt")
        XCTAssertEqual(parameters["ref_image_path"] as? String, "successful.png")
        XCTAssertEqual(parameters["face_replace"] as? Bool, true)
        try await components.manager.stop(taskID: taskID)
        await components.roomController.leave()
    }

    func testAllMediaSourcesKeepTrajectoryBasisAcrossReturnSizeAndConditionChanges() async throws {
        for source in RealtimeMediaSource.allCases {
            let components = try await makeComponents()
            let contain = source != .camera
            let start = Task {
                try await components.manager.start(
                    videoFormat: videoFormat,
                    targetSize: CGSize(width: 684, height: 1216),
                    context: RealtimeContext(prompt: "initial"),
                    generationVideoFormat: RealtimeVideoFormat(width: 1024, height: 1920, fps: 30),
                    paddingContain: contain,
                    ensureCurrent: {}
                )
            }
            await waitForEvent("start", rtcManager: components.rtcManager)
            components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
            let taskID = try await start.value

            let displayedSizes = [CGSize(width: 684, height: 1216), CGSize(width: 360, height: 640), videoFormat.size]
            for (index, displayedSize) in displayedSizes.enumerated() {
                if index > 0 {
                    try await components.manager.update(
                        taskID: taskID,
                        videoFormat: videoFormat,
                        targetSize: displayedSize,
                        context: RealtimeContext(prompt: "updated"),
                        paddingContain: contain
                    )
                }
                await components.interactionController.submitInteraction(InteractionFrame(
                    points: [CGPoint(x: 90, y: 160)],
                    viewportSize: CGSize(width: 360, height: 640),
                    contentMode: .fit
                ))
                await waitForEventCount("tracks", count: index + 1, rtcManager: components.rtcManager)
                let event = try XCTUnwrap(decodedEvents(components.rtcManager).last { $0["event"] as? String == "tracks" })
                XCTAssertEqual(event["tracks"] as? [[Double]], [[0.25, 0.25]], "Source: \(source), displayed: \(displayedSize)")
            }
            try await components.manager.stop(taskID: taskID)
            await components.roomController.leave()
        }
    }

    func testFaceRestorationCanChangeWithCachedContextAndDefaultsBackToFalse() async throws {
        let components = try await makeComponents()
        let context = RealtimeContext(prompt: "cached", referencePath: "reference.png")
        let start = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: context,
                faceRestoration: true,
                ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
        let taskID = try await start.value
        let initiallyEnabled = await components.manager.cachedFaceRestoration
        XCTAssertTrue(initiallyEnabled)

        try await components.manager.update(
            taskID: taskID, videoFormat: videoFormat, context: nil,
            faceRestoration: true
        )
        try await components.manager.update(
            taskID: taskID, videoFormat: videoFormat, context: nil
        )
        let events = decodedEvents(components.rtcManager).filter {
            ["start", "change_condition"].contains($0["event"] as? String ?? "")
        }
        XCTAssertEqual(events.count, 3)
        let params = try events.map { try XCTUnwrap($0["params"] as? [String: Any]) }
        XCTAssertEqual(params.compactMap { $0["face_replace"] as? Bool }, [true, true, false])
        XCTAssertTrue(params.allSatisfy { $0["prompt"] as? String == "cached" })
        XCTAssertTrue(params.allSatisfy { $0["ref_image_path"] as? String == "reference.png" })
        let finallyEnabled = await components.manager.cachedFaceRestoration
        XCTAssertFalse(finallyEnabled)
        try await components.manager.reset(taskID: taskID)
        await components.roomController.leave()
    }

    func testFailedUpdateDoesNotOverwriteCachedFaceRestoration() async throws {
        let components = try await makeComponents()
        let start = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "first"),
                faceRestoration: true,
                ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(stream: remoteStream)
        let taskID = try await start.value

        do {
            try await components.manager.update(
                taskID: taskID, videoFormat: videoFormat, context: nil,
                faceRestoration: false,
                ensureCurrent: { throw CancellationError() }
            )
            XCTFail("Expected cancelled update")
        } catch is CancellationError {}
        let enabled = await components.manager.cachedFaceRestoration
        XCTAssertTrue(enabled)
        try await components.manager.reset(taskID: taskID)
        let resetEnabled = await components.manager.cachedFaceRestoration
        XCTAssertFalse(resetEnabled)
        await components.roomController.leave()
    }

    func testStartSendsSignalAndWaitsForRemotePublication() async throws {
        let components = try await makeComponents()
        let context = RealtimeContext(prompt: "first prompt")

        let startTask = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: context,
                ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(
            stream: remoteStream)

        let taskID = try await startTask.value

        XCTAssertEqual(taskID, "task-fixed")
        XCTAssertEqual(components.remoteStreams.values, [remoteStream])
        let startEvent = try XCTUnwrap(
            decodedEvents(components.rtcManager).first {
                $0["event"] as? String == "start"
            }
        )
        XCTAssertEqual(startEvent["uid"] as? String, "task-fixed")
        try await components.manager.stop(taskID: taskID)
        await components.roomController.leave()
    }

    func testStartTimeoutStopsTaskAndSendsStopSignal() async throws {
        let components = try await makeComponents(
            timing: StreamGenerationTiming(
                timeoutNanoseconds: 0
            )
        )

        do {
            _ = try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "prompt"),
                ensureCurrent: {}
            )
            XCTFail("Expected generation start to time out")
        } catch {
            XCTAssertEqual(
                error as? XmaxError,
                XmaxError(
                    code: .timeout,
                    message: "Realtime generation start timed out"
                )
            )
        }

        XCTAssertEqual(
            decodedEvents(components.rtcManager).compactMap {
                $0["event"] as? String
            },
            ["start", "stop"]
        )
        XCTAssertNil(components.remoteStreams.values.last ?? nil)
        await components.roomController.leave()
    }

    func testUpdateReusesTaskWithoutAddingUnspecifiedFields() async throws {
        let components = try await makeComponents()
        let startTask = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "first"),
                ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(
            stream: remoteStream)
        let taskID = try await startTask.value

        try await components.manager.update(
            taskID: taskID,
            videoFormat: videoFormat,
            context: RealtimeContext(prompt: "second")
        )
        try await components.manager.update(
            taskID: taskID,
            videoFormat: videoFormat,
            context: RealtimeContext(prompt: "third")
        )

        let changes = decodedEvents(components.rtcManager).filter {
            $0["event"] as? String == "change_condition"
        }
        XCTAssertTrue(changes.allSatisfy { $0["condition_version"] == nil })
        XCTAssertTrue(
            changes.allSatisfy { $0["uid"] as? String == taskID }
        )
        try await components.manager.stop(taskID: taskID)
        await components.roomController.leave()
    }

    func testStopClearsRemoteStreamAndSendsActualTaskID() async throws {
        let components = try await makeComponents()
        let startTask = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "prompt"),
                ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(
            stream: remoteStream)
        let taskID = try await startTask.value

        try await components.manager.stop(taskID: taskID)

        XCTAssertNil(components.remoteStreams.values.last ?? nil)
        let stopEvent = try XCTUnwrap(
            decodedEvents(components.rtcManager).last {
                $0["event"] as? String == "stop"
            }
        )
        XCTAssertEqual(stopEvent["uid"] as? String, taskID)
        await components.roomController.leave()
    }

    func testGenerationSendsMirroredMediaTracksAndStopDisablesThem() async throws {
        let components = try await makeComponents()
        let startTask = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "prompt"),
                ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(
            stream: remoteStream)
        let taskID = try await startTask.value
        let frame = InteractionFrame(
            points: [CGPoint(x: 72, y: 160)],
            viewportSize: CGSize(width: 360, height: 640),
            contentMode: .fit,
            isMirrored: true
        )

        await components.interactionController.submitInteraction(frame)
        await waitForEvent("tracks", rtcManager: components.rtcManager)

        let tracksEvent = try XCTUnwrap(
            decodedEvents(components.rtcManager).last {
                $0["event"] as? String == "tracks"
            }
        )
        XCTAssertEqual(tracksEvent["uid"] as? String, taskID)
        XCTAssertEqual(
            tracksEvent["tracks"] as? [[Double]],
            [[0.8, 0.25]]
        )

        try await components.manager.stop(taskID: taskID)
        await components.interactionController.submitInteraction(frame)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(
            decodedEvents(components.rtcManager).filter {
                $0["event"] as? String == "tracks"
            }.count,
            1
        )
        await components.roomController.leave()
    }

    func testFirstGenerationRequiresContext() async throws {
        let components = try await makeComponents()

        do {
            _ = try await components.manager.start(
                videoFormat: videoFormat,
                context: nil,
                ensureCurrent: {}
            )
            XCTFail("Expected first generation to require context")
        } catch {
            XCTAssertEqual(
                error as? XmaxError,
                XmaxError(
                    code: .invalidConfiguration,
                    message: "A realtime context is required for the first " +
                        "generation"
                )
            )
        }
        XCTAssertTrue(components.rtcManager.generationMessages.isEmpty)
        await components.roomController.leave()
    }

    func testStoppedGenerationReusesContextUntilReset() async throws {
        let components = try await makeComponents()
        let firstStart = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: RealtimeContext(prompt: "cached prompt"),
                faceRestoration: true,
                ensureCurrent: {}
            )
        }
        await waitForEvent("start", rtcManager: components.rtcManager)
        components.rtcManager.emitRemoteVideoAvailable(
            stream: remoteStream)
        let firstTaskID = try await firstStart.value
        try await components.manager.stop(taskID: firstTaskID)
        let cachedFaceRestoration = await components.manager.cachedFaceRestoration
        XCTAssertTrue(cachedFaceRestoration)

        let secondStart = Task {
            try await components.manager.start(
                videoFormat: videoFormat,
                context: nil,
                faceRestoration: cachedFaceRestoration,
                ensureCurrent: {}
            )
        }
        await waitForEventCount(
            "start",
            count: 2,
            rtcManager: components.rtcManager
        )
        components.rtcManager.emitRemoteVideoAvailable(
            stream: remoteStream)
        let secondTaskID = try await secondStart.value
        let starts = decodedEvents(components.rtcManager).filter { $0["event"] as? String == "start" }
        XCTAssertEqual(starts.compactMap { ($0["params"] as? [String: Any])?["face_replace"] as? Bool }, [true, true])
        try await components.manager.reset(taskID: secondTaskID)

        do {
            _ = try await components.manager.start(
                videoFormat: videoFormat,
                context: nil,
                ensureCurrent: {}
            )
            XCTFail("Expected reset to clear cached context")
        } catch {
            XCTAssertEqual(
                (error as? XmaxError)?.code,
                .invalidConfiguration
            )
        }
        await components.roomController.leave()
    }

    func testTaskIDUsesCompactBase64URLTokenAndOSSuffix() {
        let first = XmaxRealtimeGenerationManager.createTaskID()
        let second = XmaxRealtimeGenerationManager.createTaskID()
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ" +
                "abcdefghijklmnopqrstuvwxyz0123456789-_"
        )

        XCTAssertTrue(first.hasPrefix("task-"))
        XCTAssertTrue(first.hasSuffix("?os=macos"))
        XCTAssertEqual(first.count, 36)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(
            first.dropFirst(5).dropLast("?os=macos".count).unicodeScalars.allSatisfy {
                allowed.contains($0)
            }
        )
    }
}

private extension XmaxRealtimeGenerationManagerTests {
    struct Components {
        let manager: XmaxRealtimeGenerationManager
        let interactionController: InteractionController
        let roomController: RoomController
        let rtcManager: RtcManagingStub
        let remoteStreams: RemoteStreamRecorder
        let renderController: RenderController
        let timing: RealtimeTiming
    }

    var videoFormat: RealtimeVideoFormat {
        RealtimeVideoFormat(width: 720, height: 1280, fps: 24)
    }

    var remoteStream: RemoteStream {
        RemoteStream(roomID: "room-id", userID: "bot-user")
    }

    func makeComponents(
        timing: StreamGenerationTiming = StreamGenerationTiming(
            timeoutNanoseconds: 1_000_000_000
        ),
        automaticallyDeliversFrame: Bool = true,
        firstFrameTimeout: UInt64 = 10_000_000_000,
        rtcManager: RtcManagingStub = RtcManagingStub()
    ) async throws -> Components {
        let roomController = RoomController(rtcManager: rtcManager)
        try await roomController.join(
            connection: RealtimeSessionConnection(
                roomID: "room-id",
                userID: "user-id",
                token: "room-token",
                botName: "bot-user"
            ),
            ensureActive: {}
        )
        let remoteStreams = RemoteStreamRecorder()
        let renderController = RenderController(
            rtcManager: rtcManager, remoteFrameReadyTimeoutNanoseconds: firstFrameTimeout
        )
        let startupTiming = RealtimeTiming()
        startupTiming.begin()
        let streamController = StreamController(
            rtcManager: rtcManager,
            roomController: roomController,
            encodingController: EncodingController(rtcManager: rtcManager),
            qualityController: QualityController(rtcManager: rtcManager),
            remoteStreamListener: { stream in
                remoteStreams.append(stream)
                try renderController.setRemoteStream(stream)
                if stream != nil, automaticallyDeliversFrame {
                    try rtcManager.emitRemoteVideoFrame(width: 4, height: 4)
                }
            },
            generationTiming: timing
        )
        try streamController.configureRoom(
            roomID: "room-id",
            botName: "bot-user"
        )
        let interactionController = InteractionController {
            taskID,
            points in
            try await streamController.sendTracks(
                taskID: taskID,
                points: points
            )
        }
        return Components(
            manager: XmaxRealtimeGenerationManager(
                interactionController: interactionController,
                streamController: streamController,
                renderController: renderController,
                timing: startupTiming,
                taskIDGenerator: { "task-fixed" }
            ),
            interactionController: interactionController,
            roomController: roomController,
            rtcManager: rtcManager,
            remoteStreams: remoteStreams,
            renderController: renderController,
            timing: startupTiming
        )
    }

    func assertNoCachedConditions(_ manager: XmaxRealtimeGenerationManager) async {
        let restoration = await manager.cachedFaceRestoration
        XCTAssertFalse(restoration)
        do {
            _ = try await manager.resolveContext(nil)
            XCTFail("Failed generation must not cache conditions")
        } catch {
            XCTAssertEqual((error as? XmaxError)?.code, .invalidConfiguration)
        }
    }

    func deliverFirstFrame(_ rtc: RtcManagingStub) async throws {
        rtc.emitRemoteVideoAvailable(stream: remoteStream)
        let deadline = ContinuousClock.now + .seconds(2)
        while rtc.calls.last(where: {
            if case .setRemoteVideoFrameListener(let stream, _) = $0 { return stream == remoteStream }
            return false
        }) != .setRemoteVideoFrameListener(remoteStream, enabled: true) {
            guard ContinuousClock.now < deadline else {
                throw XmaxError(code: .timeout, message: "Remote frame listener was not installed")
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        try rtc.emitRemoteVideoFrame(width: 4, height: 4)
    }

    func waitForEvent(
        _ event: String,
        rtcManager: RtcManagingStub
    ) async {
        for _ in 0..<1_000 {
            if decodedEvents(rtcManager).contains(where: {
                $0["event"] as? String == event
            }) {
                return
            }
            await Task.yield()
        }
        XCTFail("Timed out waiting for room event: \(event)")
    }

    func waitForEventCount(
        _ event: String,
        count: Int,
        rtcManager: RtcManagingStub
    ) async {
        for _ in 0..<1_000 {
            let currentCount = decodedEvents(rtcManager).filter {
                $0["event"] as? String == event
            }.count
            if currentCount >= count {
                return
            }
            await Task.yield()
        }
        XCTFail("Timed out waiting for room event count: \(event)")
    }

    func decodedEvents(
        _ rtcManager: RtcManagingStub
    ) -> [[String: Any]] {
        rtcManager.generationMessages.compactMap { message in
            guard let data = message.data(using: .utf8) else {
                return nil
            }
            return try? JSONSerialization.jsonObject(with: data)
                as? [String: Any]
        }
    }
}

private final class RemoteStreamRecorder: @unchecked Sendable {

    /// Concurrent state
    private let lock = NSLock()
    private var storedValues: [RemoteStream?] = []

    var values: [RemoteStream?] {
        lock.withLock { storedValues }
    }

    func append(_ stream: RemoteStream?) {
        lock.withLock {
            storedValues.append(stream)
        }
    }
}

private extension RtcManagingStub {
    var generationMessages: [String] {
        calls.compactMap { call in
            guard case .sendRoomMessage(let message) = call else {
                return nil
            }
            return message
        }
    }
}
