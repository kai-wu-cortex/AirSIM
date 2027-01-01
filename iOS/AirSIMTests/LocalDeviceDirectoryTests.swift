import XCTest
import AVFoundation
import CallKit
import Foundation
import Network
import CryptoKit
import WatchConnectivity
@testable import AirSIM

@MainActor
final class LocalDeviceDirectoryTests: XCTestCase {

    func testDisplayGraceNeverAuthorizesCommandsAndTrustFailureRevokesIt() async throws {
        let id = "display-grace-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); VoWLANPairingRecordStore.remove(agentID: id) }
        let endpoint = try await peer.start(), boundary = DisplayHealthBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            healthTransport: { try await boundary.send($0) })
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
        let boundRoute = try XCTUnwrap(directory.api(for: id)).route
        for mode in [DisplayHealthBoundary.Mode.timeout, .unavailable] {
            await boundary.set(mode)
            do { try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential); XCTFail("must fail") }
            catch { XCTAssertTrue(LocalDeviceDisplayPolicy.isTransient(error)) }
            XCTAssertNil(directory.api(for: id), "Display grace cannot authorize a call")
            XCTAssertTrue(directory.retainsCallRoute(boundRoute, agentID: id))
            XCTAssertNil(directory.routes(for: id)?.vowlan)
            XCTAssertNotNil(directory.presentationRoute(for: id))
            let observation = try XCTUnwrap(directory.lastObservation(for: id))
            XCTAssertFalse(directory.isOnlineForDisplay(id, at: observation.addingTimeInterval(91)))
        }
        await boundary.set(.invalidProof)
        do { try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential); XCTFail("must reject proof") }
        catch { XCTAssertFalse(LocalDeviceDisplayPolicy.isTransient(error)) }
        XCTAssertNil(directory.presentationMetadata(for: id))
        await boundary.set(.timeout)
        do { try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential) } catch {}
        XCTAssertNil(directory.presentationRoute(for: id), "A timeout cannot restore lost trust")
        XCTAssertFalse(directory.retainsCallRoute(boundRoute, agentID: id))
        await boundary.set(.valid)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
        XCTAssertNotNil(directory.api(for: id))
        XCTAssertNotNil(directory.presentationMetadata(for: id))
    }

    func testPeriodicSIMTelemetryUpdatesEveryPeerWithoutDelayingCalls() async throws {
        let aID = "signal-a-" + UUID().uuidString, bID = "signal-b-" + UUID().uuidString
        let a = try AuthenticatedHealthPeer(agentID: aID, secret: aSecret)
        let b = try AuthenticatedHealthPeer(agentID: bID, secret: aSecret)
        defer {
            a.stop(); b.stop()
            VoWLANPairingRecordStore.remove(agentID: aID); VoWLANPairingRecordStore.remove(agentID: bID)
        }
        a.setSIMLevel(1); b.setSIMLevel(2)
        let ae = try await a.start(), be = try await b.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            telemetryInterval: .milliseconds(30), healthTransport: AuthenticatedHealthPeer.transport)
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: aID, endpoint: ae, credential: credential)
        try await directory.verifyPairing(agentID: bID, endpoint: be, credential: credential)
        a.setSIMLevel(3); b.setSIMLevel(4)
        var callers = Set<String>()
        directory.onCallEvent = { callers.insert($0.agentID) }
        directory.start(); defer { directory.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            if directory.simTelemetry(for: aID)?.slots.first?.signal?.level == 3,
               directory.simTelemetry(for: bID)?.slots.first?.signal?.level == 4,
               callers == Set([aID, bID]) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(directory.simTelemetry(for: aID)?.slots.first?.signal?.level, 3)
        XCTAssertEqual(directory.simTelemetry(for: bID)?.slots.first?.signal?.level, 4)
        XCTAssertEqual(callers, Set([aID, bID]))
    }

    func testSlowSIMTelemetryDoesNotBlockCallEventsAndStopsWithDirectory() async throws {
        let id = "signal-call-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); VoWLANPairingRecordStore.remove(agentID: id) }
        peer.setCallState(nil); peer.setSIMLevel(1)
        let endpoint = try await peer.start(), boundary = TelemetryHealthBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            telemetryInterval: .milliseconds(30), healthTransport: { try await boundary.send($0) })
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let held = expectation(description: "telemetry blocked"), incoming = expectation(description: "call delivered")
        let gate = ResponseGate()
        boundary.holdNext(held, gate: gate)
        peer.setSIMLevel(4)
        var delivered = false
        directory.onCallEvent = { event in
            if event.state == .ringing && !delivered { delivered = true; incoming.fulfill() }
        }
        directory.start(); defer { directory.stop() }
        await fulfillment(of: [held], timeout: 2)
        peer.setCallState("incoming")
        await fulfillment(of: [incoming], timeout: 2)
        directory.stop()
        await gate.release()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(directory.simTelemetry(for: id)?.slots.first?.signal?.level, 1,
            "A cancelled telemetry request cannot publish after shutdown")
    }

    func testSIMTelemetryDistinguishesRemovalFromUnsupportedAndFailure() async throws {
        let id = "signal-removal-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); VoWLANPairingRecordStore.remove(agentID: id) }
        peer.setSIMLevel(3)
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        peer.setSIMSlots([])
        await directory.refreshSIMTelemetry(agentID: id)
        XCTAssertEqual(directory.simTelemetry(for: id)?.slots.count, 0)
        let receivedAt = directory.simTelemetry(for: id)?.receivedAt
        peer.setSIMSlots(nil)
        await directory.refreshSIMTelemetry(agentID: id)
        XCTAssertEqual(directory.simTelemetry(for: id)?.receivedAt, receivedAt)
        await peer.stopAndWait()
        await directory.refreshSIMTelemetry(agentID: id)
        XCTAssertEqual(directory.simTelemetry(for: id)?.receivedAt, receivedAt)
        XCTAssertNotNil(directory.api(for: id), "A supplemental telemetry failure cannot drop the call route")
    }

    func testLateSIMTelemetryCannotOverwriteReverificationOrRestoreForgottenDevice() async throws {
        let id = "signal-late-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); VoWLANPairingRecordStore.remove(agentID: id) }
        peer.setSIMLevel(1)
        let endpoint = try await peer.start()
        let boundary = TelemetryHealthBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            healthTransport: { try await boundary.send($0) })
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
        for forget in [false, true] {
            let held = expectation(description: "old telemetry held"), gate = ResponseGate()
            boundary.holdNext(held, gate: gate)
            let pending = Task { await directory.refreshSIMTelemetry(agentID: id) }
            await fulfillment(of: [held], timeout: 2)
            if forget {
                try await directory.forget(agentID: id)
            } else {
                peer.setSIMLevel(4)
                try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
            }
            await gate.release()
            await pending.value
            if forget {
                XCTAssertNil(directory.simTelemetry(for: id)); XCTAssertNil(directory.api(for: id))
            } else {
                XCTAssertEqual(directory.simTelemetry(for: id)?.slots.first?.signal?.level, 4)
            }
        }
    }

    func testPushAnswerCannotTargetAnotherCallOnSameAndroid() async throws {
        let mode = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.vowlan); AndroidAgentBindingPreference.set("A")
        defer { ConnectionModePreference.set(mode); AndroidAgentBindingPreference.set(binding) }
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "different-call")
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let controller = CallKitController(observesSystemCallbacks: false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, callKitController: controller)
        defer { model.stop() }
        directory.stop()
        let call = IncomingVoIPCall(bluetoothCallID: "original-call", uuid: UUID(), generation: 1, number: nil, agentID: "A")
        let reported = expectation(description: "system push")
        controller.reportIncomingPush(call, systemReport: { _, _, done in done(nil) }) { _ in reported.fulfill() }
        await fulfillment(of: [reported], timeout: 2)
        do { try await model.callKitAnswer(uuid: call.uuid, origin: .system); XCTFail("answered a replacement call") }
        catch { XCTAssertEqual(error as? DeviceCallRoutingError, .stale) }
        XCTAssertFalse(peer.commands.contains { $0.path == "/api/calls/answer" })
        XCTAssertNil(model.deviceCalls.active)
    }

    func testSystemAnswerUsesPublishedBackendIDInsteadOfTelecomID() async throws {
        let previousMode = ConnectionModePreference.selected()
        let previousBinding = AndroidAgentBindingPreference.selected()
        defer {
            ConnectionModePreference.set(previousMode)
            AndroidAgentBindingPreference.set(previousBinding)
        }
        ConnectionModePreference.set(.cloud)
        AndroidAgentBindingPreference.set(nil)

        let publishedID = "android-1700000000000"
        let telecomID = UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret,
                                               callID: telecomID, backendCallID: publishedID)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))

        let controller = CallKitController(observesSystemCallbacks: false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
                             localDirectory: directory, callKitController: controller)
        defer { model.stop() }
        let push = try IncomingVoIPCall(userInfo: ["event": "incoming_call", "call_id": "independent-cloud-id",
            "call_uuid": UUID().uuidString, "generation": 1, "agent_id": "A"])
        peer.cloudIdentity = push
        peer.emptyStatus = true
        let reported = expectation(description: "incoming system call reported")
        controller.reportIncomingPush(push, systemReport: { _, _, completion in completion(nil) }) { error in
            XCTAssertNil(error)
            reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        model.activeCall = CallRecord(id: publishedID, index: 1, direction: "incoming", state: "incoming",
            number: nil, startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false, androidID: telecomID)
        ConnectionModePreference.set(.vowlan)

        try await model.callKitAnswer(uuid: push.uuid, origin: .system)
        XCTAssertEqual(peer.commands.filter { $0.path == "/api/calls/answer" }.map(\.callID), [publishedID])
    }

    func testSameAddressReverificationRejectsLateVPNPollFailure() async throws {
        let id = "vpn-reverify-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); PairedAndroidDeviceStore.forget(id); PairedAndroidDeviceStore.allowPairing(id) }
        let endpoint = try await peer.start()
        let boundary = DelayedNetworkLossTransport(held: expectation(description: "VPN poll held"))
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: boundary) },
            healthTransport: AuthenticatedHealthPeer.transport)
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
        directory.start(); defer { directory.stop() }
        await fulfillment(of: [boundary.held], timeout: 2)
        let epoch = directory.transportEpoch(for: id)
        // Same 192.x endpoint, but the proof now travelled over direct Wi-Fi.
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
        await boundary.gate.release()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNotNil(directory.api(for: id), "The old VPN request must not invalidate the new Wi-Fi proof")
        XCTAssertEqual(directory.transportEpoch(for: id), epoch)
        XCTAssertGreaterThan(boundary.requests, 1, "A fresh subscription must replace the old long poll")
    }

    func testNetworkRecoveryReauthenticatesAndDiscardsOldPollFailure() async throws {
        let id = "vpn-recovery-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); PairedAndroidDeviceStore.forget(id); PairedAndroidDeviceStore.allowPairing(id) }
        let endpoint = try await peer.start()
        let boundary = DelayedNetworkLossTransport(held: expectation(description: "old network poll held"))
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: boundary) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        directory.start(); defer { directory.stop() }
        await fulfillment(of: [boundary.held], timeout: 2)
        let epoch = directory.transportEpoch(for: id)
        let reauthenticated = expectation(description: "fresh authenticated proof after route recovery")
        directory.onVerified = { _ in reauthenticated.fulfill() }
        directory.refreshAfterNetworkRecovery()
        XCTAssertNil(directory.api(for: id), "Old network liveness is not proof of new network reachability")
        XCTAssertNil(directory.presentationRoute(for: id), "Display grace cannot span a network change")
        await fulfillment(of: [reauthenticated], timeout: 2)
        await boundary.gate.release()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNotNil(directory.api(for: id))
        XCTAssertEqual(directory.transportEpoch(for: id), epoch)
        XCTAssertGreaterThan(boundary.requests, 1)
    }

    func testAutomaticWiFiLossImmediatelyDropsOldRouteAndRechecksRelayForSamePhone() async throws {
        let id = "switch-" + UUID().uuidString
        let previousMode = ConnectionModePreference.selected()
        let previousBinding = AndroidAgentBindingPreference.selected()
        let previousTarget = CloudAgentTargetStore.last()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer {
            peer.stop()
            defaults.removePersistentDomain(forName: id)
            VoWLANPairingRecordStore.remove(agentID: id)
            ConnectionModePreference.set(previousMode)
            AndroidAgentBindingPreference.set(previousBinding)
            if let previousTarget { CloudAgentTargetStore.remember(previousTarget) }
            else { CloudAgentTargetStore.forget() }
        }
        ConnectionModePreference.set(.automatic)
        AndroidAgentBindingPreference.set(id)
        let endpoint = try await peer.start()
        let health = DisplayHealthBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: CursorHTTPBoundary()) },
            healthTransport: { try await health.send($0) })
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
        var requests = 0
        let renewed = expectation(description: "one fresh Relay request on Wi-Fi loss")
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, pairedDeviceDefaults: defaults, cloudStatusFetcher: {
                requests += 1
                if requests == 2 { renewed.fulfill() }
                return try JSONDecoder().decode(CloudAgentStatus.self, from: Data("""
                {"cloud_online":\(requests > 1),"active_agent_id":"\(id)","cellular_state":"registered",
                 "capabilities":{"agent_command_routing":1},"agents":[{"agent_id":"\(id)",
                 "device_name":"Fixture","agent_kind":"standalone","cloud_online":\(requests > 1),
                 "command_routing_version":1}]}
                """.utf8))
            })
        defer { model.vowlan.stopBrowsing(); model.stop() }
        directory.onVerified = nil
        model.vowlan.networkChanged(wifiAvailable: true, route: "wifi-A")
        _ = await model.refreshCloudStatusForDiagnostics()
        XCTAssertEqual(model.connectionModePresentation.mode, .vowlan)
        model.isOnline = true
        await health.set(.timeout)
        model.vowlan.networkChanged(wifiAvailable: false, route: "")
        model.vowlan.networkChanged(wifiAvailable: false, route: "")
        XCTAssertNil(directory.api(for: id))
        XCTAssertNil(directory.presentationRoute(for: id))
        XCTAssertFalse(model.isOnline)
        XCTAssertEqual(model.dialPadTransportPresentation?.transport, .cloud)
        XCTAssertEqual(model.connectionModePresentation.status, "不可达", "A known dial target isn't a heartbeat")
        await fulfillment(of: [renewed], timeout: 3)
        XCTAssertEqual(model.currentAndroidAgent?.id, id)
        XCTAssertEqual(model.currentAndroidAgent?.cloudOnline, true)
        XCTAssertEqual(model.currentAndroidAgent?.vowlanOnline, false)
        XCTAssertEqual(model.connectionModePresentation.mode, .cloud)
        XCTAssertEqual(model.connectionModePresentation.status, "已连接")
        XCTAssertEqual(ConnectionModePreference.selected(), .automatic)
        XCTAssertEqual(AndroidAgentBindingPreference.selected(), id)
        XCTAssertEqual(requests, 2)
        await health.set(.valid)
        model.vowlan.networkChanged(wifiAvailable: true, route: "wifi-B")
        try await directory.verify(agentID: id, endpoint: endpoint)
        XCTAssertEqual(model.connectionModePresentation.mode, .vowlan)
        await health.set(.timeout)
        model.vowlan.networkChanged(wifiAvailable: false, route: "")
        XCTAssertEqual(model.dialPadTransportPresentation?.transport, .cloud)
        XCTAssertNil(directory.presentationRoute(for: id))
        XCTAssertTrue(peer.commands.isEmpty, "Changing networks must never issue a carrier command")
    }

    func testFirstVerificationReturningAfterPathChangeCannotPublishAnOldPeer() async throws {
        let id = "pending-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); VoWLANPairingRecordStore.remove(agentID: id) }
        let endpoint = try await peer.start()
        let held = expectation(description: "health proof issued on the old path")
        let gate = ResponseGate()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), healthTransport: { request in
            let response = try await AuthenticatedHealthPeer.transport(request)
            held.fulfill()
            await gate.wait()
            return response
        })
        directory.start()
        defer { directory.stop() }
        let credential = try VoWLANCredential(secret: aSecret)
        let proof = Task {
            try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: credential)
        }
        await fulfillment(of: [held], timeout: 2)
        directory.refreshAfterNetworkRecovery()
        await gate.release()
        do {
            try await proof.value
            XCTFail("A proof from the old network must not publish a new route")
        } catch is CancellationError {}
        XCTAssertNil(directory.api(for: id))
        XCTAssertNil(directory.presentationRoute(for: id))
    }

    func testOfflinePeerCannotDelayAnotherPeersAuthentication() async throws {
        let slowID = "slow-" + UUID().uuidString, fastID = "fast-" + UUID().uuidString
        let fast = try AuthenticatedHealthPeer(agentID: fastID, secret: aSecret)
        defer { fast.stop() }
        let fastEndpoint = try await fast.start()
        let slowEndpoint = try VoWLANEndpoint(host: "10.0.0.2", controlPort: 39002, pcmPort: 39003)
        let store = MemoryWLANCredentials()
        let credential = try VoWLANCredential(secret: aSecret)
        try store.save(credential, agentID: slowID)
        try store.save(credential, agentID: fastID)
        let gate = ResponseGate()
        let slowWaiting = expectation(description: "offline peer probe pending")
        let fastVerified = expectation(description: "healthy peer verified independently")
        let directory = LocalDeviceDirectory(credentials: store, healthTransport: { request in
            if request.url?.host == slowEndpoint.host {
                slowWaiting.fulfill()
                await gate.wait()
                throw URLError(.timedOut)
            }
            return try await AuthenticatedHealthPeer.transport(request)
        })
        directory.onVerified = { _ in fastVerified.fulfill() }
        let candidates = [(slowID, slowEndpoint), (fastID, fastEndpoint)].map { id, endpoint in
            VoWLANDiscoveredAgent(id: id, endpoint: endpoint, deviceName: "fixture",
                manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        }
        let verification = Task { await directory.verifyCandidates(candidates) }
        await fulfillment(of: [slowWaiting, fastVerified], timeout: 2)
        XCTAssertNotNil(directory.api(for: fastID))
        XCTAssertNil(directory.api(for: slowID))
        await gate.release()
        await verification.value
    }

    func testForegroundRefreshRequestsSnapshotWithoutWaitingForOldCursor() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "wake-peer", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let oldPoll = expectation(description: "old cursor request is suspended")
        let freshSnapshot = expectation(description: "foreground snapshot starts before old request completes")
        let gate = ResponseGate()
        let cursor = CursorHTTPBoundary { after, count in
            if count == 2 { oldPoll.fulfill(); await gate.wait() }
            if count == 3, after == AgentEventCursor.initial { freshSnapshot.fulfill() }
        }
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: cursor) }, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "wake-peer", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        directory.start(); defer { directory.stop() }
        await fulfillment(of: [oldPoll], timeout: 3)
        directory.refreshAfterForeground()
        await fulfillment(of: [freshSnapshot], timeout: 3)
        await gate.release()
        XCTAssertEqual(Array(cursor.afterValues.prefix(3)), [AgentEventCursor.initial, 8, AgentEventCursor.initial])
    }

    func testPushRegistrationCallbackOnlyReceivesAuthenticatedGateways() async throws {
        let id = "push-sync-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), healthTransport: AuthenticatedHealthPeer.transport)
        var routes: [LocalAgentRoute] = []
        directory.onVerified = { routes.append($0.route) }
        XCTAssertTrue(routes.isEmpty)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        XCTAssertEqual(routes, [directory.api(for: id)!.route])
        try await directory.forget(agentID: id)
        XCTAssertNil(directory.api(for: id))
        XCTAssertEqual(routes.count, 1)
    }

    func testHealthWithoutDeviceNameCannotPersistSpoofedBonjourName() async throws {
        let id = "nameless-" + UUID().uuidString
        defer { PairedAndroidDeviceStore.forget(id); PairedAndroidDeviceStore.allowPairing(id) }
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret, deviceName: nil)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), healthTransport: AuthenticatedHealthPeer.transport)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        defer { model.stop() }
        let candidate = VoWLANDiscoveredAgent(id: id, endpoint: endpoint, deviceName: "Spoofed TXT name",
            manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        model.rememberVerifiedLocalDevice(candidate)
        XCTAssertFalse(PairedAndroidDeviceStore.records().contains { $0.id == id })
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        model.rememberVerifiedLocalDevice(candidate)
        XCTAssertEqual(PairedAndroidDeviceStore.records().first { $0.id == id }?.deviceName, "Android 手机")
        PairedAndroidDeviceStore.remember(.init(id: id, deviceName: "Previously paired phone", agentKind: nil))
        model.rememberVerifiedLocalDevice(candidate)
        XCTAssertEqual(PairedAndroidDeviceStore.records().first { $0.id == id }?.deviceName, "Previously paired phone")
    }

    func testUnauthenticatedDiscoveryNeverAppearsAsPairedOrOverridesVerifiedIdentity() async throws {
        let id = "discovery-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), healthTransport: AuthenticatedHealthPeer.transport)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        defer { model.stop() }
        let advertisement = VoWLANDiscoveredAgent(id: id, endpoint: endpoint, deviceName: "Unauthenticated name",
            manufacturer: nil, model: nil, phoneNumber: "untrusted-number", agentKind: "untrusted-kind")
        XCTAssertFalse(model.androidAgentPresentations(discoveredAgents: [advertisement]).contains { $0.id == id })
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let verified = try XCTUnwrap(model.androidAgentPresentations(discoveredAgents: [advertisement]).first { $0.id == id })
        XCTAssertTrue(verified.vowlanOnline)
        XCTAssertNotEqual(verified.deviceName, "Unauthenticated name")
        XCTAssertNotEqual(verified.phoneNumber, "untrusted-number")
        XCTAssertNotEqual(verified.agentKind, "untrusted-kind")
    }

    private let aSecret = Data(repeating: 0x41, count: 32)
    private let bSecret = Data(repeating: 0x42, count: 32)
    func testLegacyPollingRestartsBeforePushBindingDoNotBlockDirectoryAnswer() async throws {
        try await verifyPreboundAnswer(replaceEndpoint: false)
    }

    func testPreboundAnswerUsesReplacementEndpointAfterNewRingingSnapshot() async throws {
        try await verifyPreboundAnswer(replaceEndpoint: true)
    }

    private func verifyPreboundAnswer(replaceEndpoint: Bool) async throws {
        let agentID = "prebound-" + UUID().uuidString
        defer { VoWLANPairingRecordStore.remove(agentID: agentID) }
        let old = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.automatic); AndroidAgentBindingPreference.set(agentID)
        defer {
            ConnectionModePreference.set(old); AndroidAgentBindingPreference.set(binding)
            IPhoneCloudCallSession.shared.stop()
        }
        let peer = try AuthenticatedHealthPeer(agentID: agentID, secret: aSecret, callID: "call-191")
        peer.setCallState(nil)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let offline = RecoveryHealthGate()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: { request in
                try await offline.check()
                return try await AuthenticatedHealthPeer.transport(request)
            })
        let controller = CallKitController(observesSystemCallbacks: false)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let audioStarted = expectation(description: "phone audio activation reached microphone access")
        let audio = AudioSessionController(toneOutput: FixtureToneOutput(), microphoneAccess: {
            audioStarted.fulfill()
            return false // Stop before requesting permission or starting hardware.
        })
        let model = AppModel(audioController: audio,
            localDirectory: directory, callKitController: controller,
            historyStore: LocalHistoryStore(directoryURL: path))
        controller.setEnabled(true)
        defer { model.stop() }
        directory.stop()
        let pushed = try IncomingVoIPCall(userInfo: ["event": "incoming_call", "agent_id": agentID,
            "call_id": "call-191", "call_uuid": UUID().uuidString, "generation": 7])
        let reported = expectation(description: "APNs system call reported")
        controller.reportIncomingPush(pushed, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        // Legacy polling sees the call before the first directory verification.
        ConnectionModePreference.set(.bluetooth)
        model.restartPolling()
        model.restartPolling()
        ConnectionModePreference.set(.automatic)
        let ringing = CallRecord(id: "call-191", index: 1, direction: "incoming", state: "incoming",
            number: nil, startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false)
        _ = model.applyAgentCallRecord(ringing, agentID: agentID)
        try await directory.verifyPairing(agentID: agentID, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        var epoch = directory.transportEpoch(for: agentID)
        _ = model.receiveOwnedCallEvent(.init(agentID: agentID, callID: "call-191", state: .ringing,
            transport: .vowlan, transportEpoch: epoch, backendCallID: "call-191"))
        peer.setCallState("incoming")
        let api = try XCTUnwrap(directory.api(for: agentID))
        let status = try await api.callStatus()
        let key = try XCTUnwrap(model.deviceCalls.key(agentID: agentID, callID: "call-191"))
        XCTAssertTrue(model.reconcileResolvedPushedCall(pushed, status: status, key: key, api: api))
        await offline.setOffline(true)
        do {
            try await directory.verifyPairing(agentID: agentID, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
            XCTFail("Expected transient health failure")
        } catch URLError.networkConnectionLost {}
        XCTAssertNil(directory.api(for: agentID))
        var replacement: AuthenticatedHealthPeer?
        defer { replacement?.stop() }
        if replaceEndpoint {
            let next = try AuthenticatedHealthPeer(agentID: agentID, secret: aSecret, callID: "call-191")
            replacement = next
            await offline.setOffline(false)
            let nextEndpoint = try await next.start()
            try await directory.verifyPairing(agentID: agentID, endpoint: nextEndpoint, credential: VoWLANCredential(secret: aSecret))
            let nextEpoch = directory.transportEpoch(for: agentID)
            XCTAssertGreaterThan(nextEpoch, epoch)
            epoch = nextEpoch
            model.receiveOwnedCallEvent(.init(agentID: agentID, callID: "call-191", state: .ringing,
                transport: .vowlan, transportEpoch: epoch, backendCallID: "call-191"))
        }
        try await model.callKitAnswer(uuid: pushed.uuid, origin: .system)
        XCTAssertEqual(peer.commands.filter { $0.path == "/api/calls/answer" }.count, replaceEndpoint ? 0 : 1)
        if let replacement {
            XCTAssertEqual(replacement.commands.filter { $0.path == "/api/calls/answer" }.map(\.callID), ["call-191"])
        }
        let provider = CXProvider(configuration: CXProviderConfiguration())
        defer { provider.invalidate() }
        controller.provider(provider, didActivate: AVAudioSession.sharedInstance())
        for _ in 0..<100 where !controller.audioSessionIsActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.audioSessionIsActive)
        XCTAssertEqual(model.callLifecycleSnapshot.state, .connecting)
        _ = model.receiveOwnedCallEvent(.init(agentID: agentID, callID: "call-191", state: .active,
            transport: .vowlan, transportEpoch: epoch, backendCallID: "call-191"))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .active)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, pushed.uuid)
        await fulfillment(of: [audioStarted], timeout: 2)
        _ = model.receiveOwnedCallEvent(.init(agentID: agentID, callID: "call-191", state: .ended,
            transport: .vowlan, transportEpoch: epoch, backendCallID: "call-191"))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
    }

    func testPushedVoWLANRemoteEndClosesOriginalSystemCall() async throws {
        let old = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.automatic); AndroidAgentBindingPreference.set("A")
        defer {
            ConnectionModePreference.set(old); AndroidAgentBindingPreference.set(binding)
            IPhoneCloudCallSession.shared.stop()
        }
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "call-191")
        peer.setCallState(nil)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let controller = CallKitController(observesSystemCallbacks: false)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, callKitController: controller,
            historyStore: LocalHistoryStore(directoryURL: path))
        defer { model.stop() }
        directory.stop()
        let pushed = try IncomingVoIPCall(userInfo: ["event": "incoming_call", "agent_id": "A",
            "call_id": "call-191", "call_uuid": UUID().uuidString, "generation": 7])
        let reported = expectation(description: "APNs system call reported")
        controller.reportIncomingPush(pushed, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        let epoch = directory.transportEpoch(for: "A")
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "call-191", state: .ringing,
            transport: .vowlan, transportEpoch: epoch, backendCallID: "call-191"))
        peer.setCallState("incoming")
        try await model.callKitAnswer(uuid: pushed.uuid, origin: .system)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "call-191", state: .active,
            transport: .vowlan, transportEpoch: epoch, backendCallID: "call-191"))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .active)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, pushed.uuid)
        let startupInvalidation = model.makeLocalAudioStartupInvalidationCheck()
        XCTAssertNil(startupInvalidation())
        // BLE and Relay counters are independent; only compare BLE's own history.
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "call-191", state: .active,
            transport: .bluetooth, transportEpoch: 5, backendGeneration: 11))
        let active = model.callLifecycleSnapshot
        for event in [
            DeviceCallEvent(agentID: "B", callID: "call-191", state: .ended, transport: .vowlan, transportEpoch: epoch),
            DeviceCallEvent(agentID: "A", callID: "other-call", state: .ended, transport: .vowlan, transportEpoch: epoch),
            DeviceCallEvent(agentID: "A", callID: "call-191", state: .ended, transport: .vowlan, transportEpoch: epoch - 1),
            DeviceCallEvent(agentID: "A", callID: "call-191", state: .ended, transport: .bluetooth,
                transportEpoch: 5, backendGeneration: 10),
            DeviceCallEvent(agentID: "A", callID: "call-191", state: .ended, transport: .bluetooth,
                transportEpoch: 4, backendGeneration: 11)
        ] {
            _ = model.receiveOwnedCallEvent(event)
            XCTAssertEqual(model.callLifecycleSnapshot, active)
            XCTAssertEqual(controller.currentSystemCallUUID, pushed.uuid)
        }

        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "call-191", state: .ended,
            transport: .vowlan, transportEpoch: epoch, backendCallID: "call-191"))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        XCTAssertEqual(model.callLifecycleSnapshot.callID, pushed.callID)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, pushed.uuid)
        XCTAssertEqual(model.callLifecycleSnapshot.generation, pushed.generation)
        XCTAssertNil(controller.currentSystemCallUUID)
        XCTAssertNil(model.remoteCall)
        XCTAssertNotNil(startupInvalidation(), "An in-flight audio startup must not revive the ended APNs call")
        XCTAssertFalse(peer.commands.contains { ["/api/calls/hangup", "/api/calls/reject"].contains($0.path) })
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "call-191", state: .active,
            transport: .vowlan, transportEpoch: epoch + 1))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended, "A late active event cannot revive the call")
        let next = IncomingVoIPCall(bluetoothCallID: "next-call", uuid: UUID(), generation: 1, number: nil, agentID: "A")
        let nextReported = expectation(description: "next call reported")
        controller.reportIncomingPush(next, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); nextReported.fulfill()
        }
        await fulfillment(of: [nextReported], timeout: 2)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "call-191", state: .ended,
            transport: .vowlan, transportEpoch: epoch + 1))
        XCTAssertEqual(controller.currentSystemCallUUID, next.uuid)
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ringing)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "next-call", state: .ended,
            transport: .vowlan, transportEpoch: epoch + 1))
        XCTAssertNil(controller.currentSystemCallUUID)
    }

    func testPushedRemoteEndDuringAnswerCannotRelockOrRestartAudio() async throws {
        let old = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.automatic); AndroidAgentBindingPreference.set("A")
        defer {
            ConnectionModePreference.set(old); AndroidAgentBindingPreference.set(binding)
            IPhoneCloudCallSession.shared.stop()
        }
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "answer-in-flight")
        peer.setCallState(nil)
        defer { peer.stop() }
        let endpoint = try await peer.start(), gate = ResponseGate()
        let held = expectation(description: "answer response pending")
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { route in
            AirSIMAPI(route: route, transport: GatedPeerHTTPTransport(gate: gate, held: held, heldPath: "/api/calls/answer"))
        }, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let controller = CallKitController(observesSystemCallbacks: false)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, callKitController: controller,
            historyStore: LocalHistoryStore(directoryURL: path))
        defer { model.stop() }
        directory.stop()
        let pushed = IncomingVoIPCall(bluetoothCallID: "answer-in-flight", uuid: UUID(),
            generation: 7, number: nil, agentID: "A")
        let reported = expectation(description: "APNs system call reported")
        controller.reportIncomingPush(pushed, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        peer.setCallState("incoming")
        let answer = Task { try await model.callKitAnswer(uuid: pushed.uuid, origin: .system) }
        await fulfillment(of: [held], timeout: 2)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "answer-in-flight", state: .ended,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A")))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        await gate.release()
        do { try await answer.value; XCTFail("The ended call must invalidate the pending answer") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        XCTAssertNil(controller.currentSystemCallUUID)
        XCTAssertNil(model.remoteCall)
        XCTAssertNotNil(model.makeLocalAudioStartupInvalidationCheck()())
        XCTAssertFalse(peer.commands.contains { $0.path == "/api/calls/audio/host/register" })
    }

    func testMappedVoWLANEndAfterBLEEndClosesPushedCall() async throws {
        for answered in [false, true] {
            for legacyIngress in [false, true] {
                try await assertMappedVoWLANEndAfterBLEEnd(answered: answered, legacyIngress: legacyIngress)
            }
        }
    }

    private func assertMappedVoWLANEndAfterBLEEnd(answered: Bool, legacyIngress: Bool) async throws {
        let old = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.automatic); AndroidAgentBindingPreference.set("A")
        defer {
            ConnectionModePreference.set(old); AndroidAgentBindingPreference.set(binding)
            IPhoneCloudCallSession.shared.stop()
        }
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret,
            callID: "telecom-A", backendCallID: "backend-A")
        peer.setCallState(nil)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let controller = CallKitController(observesSystemCallbacks: false)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, callKitController: controller,
            historyStore: LocalHistoryStore(directoryURL: path))
        defer { model.stop() }
        directory.stop()
        let pushed = IncomingVoIPCall(bluetoothCallID: "backend-A", uuid: UUID(), generation: 7, number: nil, agentID: "A")
        let reported = expectation(description: "pushed call reported")
        controller.reportIncomingPush(pushed, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        let epoch = directory.transportEpoch(for: "A")
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .ringing,
            transport: .vowlan, transportEpoch: epoch, backendCallID: "backend-A"))
        peer.setCallState("incoming")
        if answered {
            try await model.callKitAnswer(uuid: pushed.uuid, origin: .system)
            XCTAssertEqual(model.callLifecycleSnapshot.state, .connecting)
            _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .active,
                transport: .vowlan, transportEpoch: epoch, backendCallID: "backend-A"))
        }
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .ended,
            transport: .bluetooth, transportEpoch: 5, backendGeneration: 11))
        let before = model.callLifecycleSnapshot
        XCTAssertEqual(before.state, answered ? .active : .ringing)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .ended,
            transport: .vowlan, transportEpoch: epoch - 1, backendCallID: "backend-A"))
        XCTAssertEqual(model.callLifecycleSnapshot, before, "The tombstone must retain the WLAN epoch watermark")
        peer.setCallState("ended")
        let api = try XCTUnwrap(directory.api(for: "A"))
        let status = try await api.waitForCallEvent(after: 0, timeout: 1)
        let terminal = try XCTUnwrap(status.history?.first)
        if legacyIngress {
            _ = model.receiveDeviceCallEvent(.init(agentID: "A", callID: try XCTUnwrap(terminal.androidID),
                state: .ended, transport: .vowlan, transportEpoch: epoch, backendCallID: terminal.id))
        } else {
            _ = model.applyAgentCallRecord(terminal, forcedState: .ended, agentID: "A")
        }
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        XCTAssertEqual(model.callLifecycleSnapshot.callID, pushed.callID)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, pushed.uuid)
        XCTAssertEqual(model.callLifecycleSnapshot.generation, pushed.generation)
        XCTAssertNil(controller.currentSystemCallUUID)
        XCTAssertFalse(peer.commands.contains { ["/api/calls/hangup", "/api/calls/reject"].contains($0.path) })
    }

    func testAcceptedCloudHandoffRetainsIdentityAndWaitsForAgentBeforeActive() async throws {
        let old = ConnectionModePreference.selected()
        ConnectionModePreference.set(.automatic)
        defer { ConnectionModePreference.set(old) }
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        let push = IncomingVoIPCall(bluetoothCallID: "cloud-handoff", uuid: UUID(),
                                   generation: 7, number: nil, agentID: "A")
        let reported = expectation(description: "cold push")
        controller.reportIncomingPush(push, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: LocalDeviceDirectory(credentials: MemoryWLANCredentials()),
            callKitController: controller, historyStore: LocalHistoryStore(directoryURL: path))
        defer { model.stop() }
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ringing)
        let waiting = CloudCallAudioState.connecting(attempt: 1, maximumAttempts: 5)
        XCTAssertTrue(model.reconcileAcceptedCloudCall(push, state: .connecting, audioState: waiting))
        model.presentCurrentCallInApp()
        XCTAssertEqual(model.callLifecycleSnapshot.state, .connecting)
        XCTAssertEqual(model.remoteCall?.state, "dialing")
        XCTAssertNil(model.callConnectedAt, "CallKit UI acceptance is not Agent confirmation")
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, push.uuid)
        XCTAssertEqual(model.callLifecycleSnapshot.generation, 7)
        XCTAssertEqual(model.callPresentationSurface, .app)
        _ = model.receiveDeviceCallEvent(.init(agentID: "A", callID: push.callID,
            state: .ringing, transport: .vowlan, transportEpoch: 1))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .connecting, "Late LAN discovery cannot restore accept UI")
        XCTAssertTrue(model.reconcileAcceptedCloudCall(push, state: .active, audioState: .connected, source: .agent))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .active)
        XCTAssertNotNil(model.callConnectedAt)
        XCTAssertTrue(model.reconcileAcceptedCloudCall(push, state: .connecting, audioState: waiting))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .active, "A delayed snapshot cannot regress active")
        let stale = IncomingVoIPCall(bluetoothCallID: push.callID, uuid: push.uuid,
                                    generation: 6, number: nil, agentID: "A")
        XCTAssertFalse(model.reconcileAcceptedCloudCall(stale, state: .connecting, audioState: waiting))
        let other = IncomingVoIPCall(bluetoothCallID: push.callID, uuid: UUID(),
                                    generation: 7, number: nil, agentID: "A")
        XCTAssertFalse(model.reconcileAcceptedCloudCall(other, state: .active, audioState: .connected))
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        XCTAssertFalse(model.reconcileAcceptedCloudCall(push, state: .active, audioState: .connected))
    }

    func testColdLaunchPushIsAdoptedBeforeVoWLANAnswer() async throws {
        try await verifyColdLaunchAnswer(registryAlreadyActive: false)
    }

    func testRepeatedActiveSnapshotRepairsConnectingLifecycle() async throws {
        try await verifyColdLaunchAnswer(registryAlreadyActive: true)
    }

    func testHangupWhileAnswerConfirmationIsPendingIgnoresLateActive() async throws {
        try await verifyColdLaunchAnswer(registryAlreadyActive: false, endDuringConfirmation: true)
    }

    private func verifyColdLaunchAnswer(registryAlreadyActive: Bool, endDuringConfirmation: Bool = false) async throws {
        let old = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.automatic); AndroidAgentBindingPreference.set("A")
        defer {
            ConnectionModePreference.set(old); AndroidAgentBindingPreference.set(binding)
            IPhoneCloudCallSession.shared.stop()
        }
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "cold-call")
        peer.setCallState(nil)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let gate = ResponseGate()
        let held = endDuringConfirmation ? expectation(description: "active status response") : nil
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { route in
                guard let held else { return AirSIMAPI(route: route, transport: PeerHTTPTransport()) }
                return AirSIMAPI(route: route, transport: GatedPeerHTTPTransport(gate: gate, held: held,
                    heldPath: "/api/calls/status", activeOnly: true))
            },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let controller = CallKitController(observesSystemCallbacks: false); controller.setEnabled(true)
        let pushed = IncomingVoIPCall(bluetoothCallID: "cold-call", uuid: UUID(), generation: 7, number: nil, agentID: "A")
        let reported = expectation(description: "push reported before AppModel exists")
        controller.reportIncomingPush(pushed, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, callKitController: controller,
            historyStore: LocalHistoryStore(directoryURL: path))
        defer { model.stop() }
        directory.stop()
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ringing)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, pushed.uuid)
        peer.setCallState("incoming")
        try await model.callKitAnswer(uuid: pushed.uuid, origin: .system)
        XCTAssertEqual(model.callLifecycleSnapshot.state, .connecting)
        XCTAssertNil(model.callConnectedAt)
        // With the directory stopped, the status check must recover both a
        // missing event and an event that only made it into the registry.
        if registryAlreadyActive {
            let epoch = directory.transportEpoch(for: "A")
            _ = model.deviceCalls.apply(.init(agentID: "A", callID: "cold-call", state: .active,
                transport: .vowlan, transportEpoch: epoch, backendCallID: "cold-call"))
            _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "cold-call", state: .active,
                transport: .vowlan, transportEpoch: epoch - 1, backendCallID: "cold-call"))
            XCTAssertEqual(model.callLifecycleSnapshot.state, .connecting)
        }
        peer.setCallState("active")
        if let held {
            await fulfillment(of: [held], timeout: 3)
            try await model.callKitEnd(uuid: pushed.uuid)
            await gate.release()
            await Task.yield()
            XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
            XCTAssertNil(model.deviceCalls.active)
            XCTAssertNil(controller.currentSystemCallUUID)
            return
        }
        for _ in 0..<100 where model.callLifecycleSnapshot.state == .connecting {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(model.callLifecycleSnapshot.state, .active)
        XCTAssertTrue(peer.commands.contains { $0.path == "/api/calls/answer" })
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        XCTAssertTrue(model.callLifecycleSnapshot.state.isTerminal)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "cold-call", state: .ended,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A")))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, pushed.uuid)
        XCTAssertNil(controller.currentSystemCallUUID)
    }

    private func smsPollResult(_ api: AirSIMAPI, agentID: String?) -> AppModel.AgentPollResult {
        .init(
            call: .init(active: nil, history: [], polling: true, eventDriven: true,
                pollIntervalSeconds: 1, lastPollError: "", revision: 1),
            smsChanged: true, api: api, agentID: agentID
        )
    }

    func testSMSIngestionUsesPolledProducerWhenDirectoryIsCold() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let boundary = SMSProducerBoundary()
        let endpoint = try VoWLANEndpoint(host: "10.0.0.1", controlPort: 8575, pcmPort: 39001)
        let api = AirSIMAPI(
            route: .vowlan(endpoint: endpoint, credential: try VoWLANCredential(secret: aSecret)),
            transport: boundary
        )
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { _ in api })
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = LocalHistoryStore(directoryURL: path)
        let pushed = SMSMessage(
            sender: "fixture", content: "same", code: nil, timestamp: Date(),
            deliveryID: "same-wire-id", direction: .incoming, sourceAgentID: "A"
        )
        XCTAssertTrue(store.saveMessages([pushed]))
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, historyStore: store)
        defer { model.stop() }
        model.reloadMessagesFromLocalStore()
        XCTAssertTrue(directory.agentIDs.isEmpty, "the verified directory is still cold")

        await model.synchronizeSMS(from: smsPollResult(api, agentID: "A"))

        XCTAssertEqual(model.messages.count, 1)
        XCTAssertEqual(model.messages.first?.sourceAgentID, "A")
        XCTAssertEqual(model.messages.first?.simSlot, "中国联通 — Club")
        XCTAssertEqual(boundary.acks, [["same-wire-id"]])
    }

    func testLegacyUnscopedPushDoesNotSplitWhenOnlyProducerIsKnown() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let boundary = SMSProducerBoundary()
        let endpoint = try VoWLANEndpoint(host: "10.0.0.1", controlPort: 8575, pcmPort: 39001)
        let api = AirSIMAPI(
            route: .vowlan(endpoint: endpoint, credential: try VoWLANCredential(secret: aSecret)),
            transport: boundary
        )
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { _ in api })
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let suite = "AirSIMTests.single-sms-producer.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        PairedAndroidDeviceStore.remember(.init(id: "A", deviceName: "A", agentKind: "avf"), defaults: defaults)
        let store = LocalHistoryStore(directoryURL: path)
        let pushed = SMSMessage(
            sender: "fixture", content: "same", code: nil, timestamp: Date(),
            deliveryID: "same-wire-id", direction: .incoming
        )
        XCTAssertTrue(store.saveMessages([pushed]))
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, historyStore: store, pairedDeviceDefaults: defaults)
        defer { model.stop() }
        model.reloadMessagesFromLocalStore()

        await model.synchronizeSMS(from: smsPollResult(api, agentID: "A"))

        XCTAssertEqual(model.messages.count, 1)
        XCTAssertEqual(model.messages.first?.sourceAgentID, "A")
        // Review regression: the authenticated pull must remain usable by the
        // current develop Watch device-scoped conversation feature.
        XCTAssertTrue(WatchSMSPolicy.permits(sourceAgentID: model.messages.first?.sourceAgentID,
            selectedAgentID: "A", pairedIDs: ["A"]), "authenticated delivery disappears from Watch")
        XCTAssertEqual(model.messages.first?.simSlot, "中国联通 — Club")
        XCTAssertEqual(boundary.acks, [["same-wire-id"]])
    }

    func testPR32PairingChangesDuringInboxFetchMustNotAliasAnotherProducer() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let boundary = SMSProducerBoundary()
        let endpoint = try VoWLANEndpoint(host: "10.0.0.1", controlPort: 8575, pcmPort: 39001)
        let api = AirSIMAPI(
            route: .vowlan(endpoint: endpoint, credential: try VoWLANCredential(secret: aSecret)),
            transport: boundary
        )
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { _ in api })
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let suite = "AirSIMTests.single-sms-producer.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        PairedAndroidDeviceStore.remember(.init(id: "A", deviceName: "A", agentKind: "avf"), defaults: defaults)
        let store = LocalHistoryStore(directoryURL: path)
        let pushed = SMSMessage(
            sender: "fixture", content: "same", code: nil, timestamp: Date(),
            deliveryID: "same-wire-id", direction: .incoming
        )
        XCTAssertTrue(store.saveMessages([]))
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, historyStore: store, pairedDeviceDefaults: defaults)
        defer { model.stop() }
        model.reloadMessagesFromLocalStore()

        boundary.beforeInbox = { @MainActor in
            PairedAndroidDeviceStore.remember(.init(id: "B", deviceName: "B", agentKind: "avf"), defaults: defaults)
            // Legacy APNs from newly added B arrives while A's inbox is in flight.
            XCTAssertTrue(store.saveMessages([pushed]))
            model.reloadMessagesFromLocalStore()
        }
        await model.synchronizeSMS(from: smsPollResult(api, agentID: "A"))

        XCTAssertEqual(model.messages.count, 2, "pairing changed: A and unknown/B must remain distinct")
        XCTAssertEqual(Set(model.messages.map(\.sourceAgentID)), [nil, "A"])
        XCTAssertEqual(boundary.acks, [["same-wire-id"]])
    }

    func testSMSIngestionPrefersFullRouteWhenEndpointIsReused() async throws {
        let aID = "A-route-\(UUID().uuidString)", bID = "B-route-\(UUID().uuidString)"
        let a = try AuthenticatedHealthPeer(agentID: aID, secret: aSecret)
        defer { a.stop() }
        let boundary = SMSProducerBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { route in
            AirSIMAPI(route: route, transport: boundary)
        }, healthTransport: AuthenticatedHealthPeer.transport)
        let endpoint = try await a.start()
        try await directory.verifyPairing(agentID: aID, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        await a.stopAndWait()
        let b = try AuthenticatedHealthPeer(agentID: bID, secret: bSecret, requestedPort: endpoint.controlPort)
        defer { b.stop() }
        let reused = try await b.start()
        defer {
            VoWLANPairingRecordStore.remove(agentID: aID)
            VoWLANPairingRecordStore.remove(agentID: bID)
        }
        XCTAssertEqual(reused, endpoint)
        try await directory.verifyPairing(agentID: bID, endpoint: reused, credential: VoWLANCredential(secret: bSecret))
        XCTAssertEqual(Set(directory.agentIDs), [aID, bID])
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(bID)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, historyStore: LocalHistoryStore(directoryURL: path))
        defer { model.stop() }

        await model.loadMessagesFromAgent(silently: true, reportingAgent: directory.api(for: bID))

        XCTAssertEqual(model.messages.count, 1)
        XCTAssertEqual(model.messages.first?.sourceAgentID, bID)
    }

    func testSMSIngestionCapturesAuthenticatedProducerAndAcknowledgesRawDeliveryIDs() async throws {
        let a = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        let b = try AuthenticatedHealthPeer(agentID: "B", secret: bSecret)
        defer { a.stop(); b.stop() }
        let ae = try await a.start(), be = try await b.start()
        let aBoundary = SMSProducerBoundary(), bBoundary = SMSProducerBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { route in
            AirSIMAPI(route: route, transport: route.baseURL.port == Int(ae.controlPort) ? aBoundary : bBoundary)
        }, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: VoWLANCredential(secret: aSecret))
        try await directory.verifyPairing(agentID: "B", endpoint: be, credential: VoWLANCredential(secret: bSecret))
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.vowlan); AndroidAgentBindingPreference.set("B")
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let store = LocalHistoryStore(directoryURL: path)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, historyStore: store)
        defer { model.stop() }
        await model.loadMessagesFromAgent(silently: true, reportingAgent: directory.api(for: "A"))
        await model.loadMessagesFromAgent(silently: true, reportingAgent: directory.api(for: "B"))
        XCTAssertEqual(model.messages.count, 2)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(store.loadMessages())) as? [[String:Any]])
        XCTAssertEqual(Set(rows.compactMap { $0["source_agent_id"] as? String }), ["A","B"])
        XCTAssertEqual(aBoundary.acks, [["same-wire-id"]])
        XCTAssertEqual(bBoundary.acks, [["same-wire-id"]])
    }
    func testUnboundLegacyPairingMigratesOnlyWithFreshIdentityProof() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let store = MemoryWLANCredentials(legacy: try VoWLANCredential(secret: aSecret))
        let directory = LocalDeviceDirectory(credentials: store, legacyBinding: { nil },
            healthTransport: AuthenticatedHealthPeer.transport)
        do { try await directory.verify(agentID: "B", endpoint: endpoint); XCTFail("wrong advertised identity") } catch {}
        XCTAssertNil(store.load(agentID: "B"))
        try await directory.verify(agentID: "A", endpoint: endpoint)
        XCTAssertEqual(store.load(agentID: "A")?.secret, aSecret)
        XCTAssertNotNil(directory.api(for: "A"))
    }

    func testVerifiedDirectoryDrivesModePresentationAndAudioRouteWithoutLegacyBrowser() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        peer.setCallState(nil)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) }, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let old = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.vowlan); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(old); AndroidAgentBindingPreference.set(binding) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        defer { model.stop() }
        XCTAssertEqual(model.pairedAndroidAgents.first { $0.id == "A" }?.vowlanOnline, true)
        XCTAssertEqual(model.connectionModePresentation.status, "已连接")
        XCTAssertTrue(model.canStartOutgoingCommand)
        XCTAssertEqual(model.dialPadTransportPresentation?.transport, .vowlan)
        XCTAssertEqual(model.currentAndroidAgent?.id, "A")
        let route = await model.readyVoWLANRoute()
        XCTAssertEqual(route?.0.route, .vowlan(endpoint: endpoint, credential: try VoWLANCredential(secret: aSecret)))
    }
    func testHistoryAckCannotDelayCurrentIncomingEvent() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start(), gate = ResponseGate()
        let held = expectation(description: "history ack pending"), incoming = expectation(description: "incoming delivered")
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: HistoryAckGateTransport(gate: gate, held: held)) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        directory.onHistory = { _, _ in true }
        var seen = false
        directory.onCallEvent = { event in if event.state == .ringing && !seen { seen = true; incoming.fulfill() } }
        directory.start(); defer { directory.stop() }
        await fulfillment(of: [held], timeout: 2)
        await fulfillment(of: [incoming], timeout: 0.3)
        await gate.release()
    }
    func testRestartedPeerResetsEventCursorInsteadOfPollingOldHighRevision() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let cursor = CursorHTTPBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: cursor) }, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        directory.start(); defer { directory.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while cursor.afterValues.count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(Array(cursor.afterValues.prefix(3)), [AgentEventCursor.initial, 8, 2])
    }

    func testWatchDialOwnsSourceAndBlocksSecondPhoneDial() async throws {
        let a = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        let b = try AuthenticatedHealthPeer(agentID: "B", secret: bSecret)
        defer { a.stop(); b.stop() }
        a.setCallState(nil); b.setCallState(nil)
        let ae = try await a.start(), be = try await b.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: VoWLANCredential(secret: aSecret))
        try await directory.verifyPairing(agentID: "B", endpoint: be, credential: VoWLANCredential(secret: bSecret))
        let old = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.vowlan)
        defer { ConnectionModePreference.set(old); AndroidAgentBindingPreference.set(binding) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        model.bindAndroidAgent("A")
        let replied = expectation(description: "Watch dial reply")
        var reply: [String: Any] = [:]
        WatchCallCoordinator.shared.session(WCSession.default, didReceiveMessage: ["action": "dial",
            "number": "123", "request_id": UUID().uuidString]) { value in reply = value; replied.fulfill() }
        await fulfillment(of: [replied], timeout: 5)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        guard reply["ok"] as? Bool == true else { model.stop(); return }
        XCTAssertEqual(model.deviceCalls.active?.agentID, "A")
        XCTAssertEqual(model.deviceCallContext.media.owner?.agentID, "A")
        model.bindAndroidAgent("B")
        do { try await model.callKitStart(number: "123"); XCTFail("second phone dial must be rejected") }
        catch { XCTAssertEqual(error as? DeviceCallRoutingError, .busy) }
        XCTAssertFalse(b.commands.contains { $0.path == "/api/calls/dial" })
        let ended = expectation(description: "Watch end reply")
        WatchCallCoordinator.shared.session(WCSession.default, didReceiveMessage: ["action": "watch_local_end",
            "call_id": reply["call_id"] ?? "", "call_uuid": reply["call_uuid"] ?? ""]) { value in
                XCTAssertEqual(value["ok"] as? Bool, true); ended.fulfill()
            }
        await fulfillment(of: [ended], timeout: 3)
        // The Watch reply acknowledges admission before the captured HTTP
        // hangup finishes. Observe backend completion before stopping the fixture.
        let endDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (model.deviceCallRouter.hasPendingTermination
            || !a.commands.contains { $0.path == "/api/calls/hangup" && $0.callID == "backend-A" }),
              ContinuousClock.now < endDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertFalse(model.deviceCallRouter.hasPendingTermination)
        XCTAssertTrue(a.commands.contains { $0.path == "/api/calls/hangup" && $0.callID == "backend-A" })
        XCTAssertFalse(b.commands.contains { $0.path == "/api/calls/hangup" })
        model.stop()
    }

    func testTwoPeerHistoryKeepsLegacyAndAcknowledgesEachProducer() async throws {
        let a = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "same", backendCallID: "same")
        let b = try AuthenticatedHealthPeer(agentID: "B", secret: bSecret, callID: "same", backendCallID: "same")
        defer { a.stop(); b.stop() }
        a.setCallState("ended"); b.setCallState("ended")
        let ae = try await a.start(), be = try await b.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: VoWLANCredential(secret: aSecret))
        try await directory.verifyPairing(agentID: "B", endpoint: be, credential: VoWLANCredential(secret: bSecret))
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(old) }
        let historyDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: historyDirectory) }
        let history = LocalHistoryStore(directoryURL: historyDirectory)
        let now = Date()
        XCTAssertTrue(history.saveCallHistory([.init(id: "same", index: 0, direction: "incoming", state: "ended", number: nil,
            startedAt: now, updatedAt: now, endedAt: now, missed: true)]))
        let controller = CallKitController(observesSystemCallbacks: false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory,
            callKitController: controller, historyStore: history)
        defer { model.stop() }
        model.reloadMessagesFromLocalStore()
        directory.start(); defer { directory.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (model.callHistory.count < 3 || a.commands.filter { $0.path == "/api/calls/history/ack" }.isEmpty
            || b.commands.filter { $0.path == "/api/calls/history/ack" }.isEmpty), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.callHistory.count, 3)
        XCTAssertEqual(Set(model.callHistory.compactMap(\.sourceAgentID)), ["A", "B"])
        XCTAssertEqual(a.commands.filter { $0.path == "/api/calls/history/ack" }.count, 1)
        XCTAssertEqual(b.commands.filter { $0.path == "/api/calls/history/ack" }.count, 1)
    }

    func testRecoveryCannotRestoreTrustFromStatusAfterInvalidHealthProof() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let boundary = RecoveryHTTPBoundary()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { route in AirSIMAPI(route: route, transport: RecoveryTransport(boundary: boundary)) }, healthTransport: { request in
                if boundary.firstHealth() { return try await AuthenticatedHealthPeer.transport(request) }
                return WiredHTTPResponse(statusCode: 200, body: Data(#"{"ok":true,"agent_id":"A"}"#.utf8))
            })
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        var events = 0
        directory.onCallEvent = { _ in events += 1 }
        directory.start(); defer { directory.stop() }
        try await Task.sleep(for: .milliseconds(2400))
        XCTAssertNil(directory.api(for: "A"))
        XCTAssertEqual(events, 0)
    }

    func testBearerReleaseRedialsOnceOnOriginalDeviceAndRefusesSIMReplacement() async throws {
        let id = "redial-" + UUID().uuidString
        let mode = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        let keys = ["airsim.paired-android-devices.v1", "airsim.forgotten-android-devices.v1",
                    "airsim.vowlan.pairing-records.v1", "airsim.vowlan.excluded-endpoints.v1",
                    "airsim.sms-pairing-revision.v1", "airsim.sim-account." + id]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
            ConnectionModePreference.set(mode)
            AndroidAgentBindingPreference.set(binding)
            try? FileManager.default.removeItem(at: folder)
        }
        ConnectionModePreference.set(.vowlan)
        PairedAndroidDeviceStore.allowPairing(id)
        PairedAndroidDeviceStore.remember(.init(id: id, deviceName: "Fixture", agentKind: "android"))
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop() }
        peer.setCallState(nil)
        peer.setSIMSlots([["id": "sim1", "label": "A", "slot_index": 0],
                          ["id": "sim2", "label": "B", "slot_index": 1, "sub_id": 10]])
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let roster = try XCTUnwrap(directory.metadata(for: id)?.simSlots)
        let backend = RedialProbeBackend()
        let controller = CallKitController(observesSystemCallbacks: false)
        let history = LocalHistoryStore(directoryURL: folder)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { agent, transport in agent == id && transport == .vowlan ? backend : nil },
            localDirectory: directory, callKitController: controller, historyStore: history)
        defer { model.stop() }
        controller.setEnabled(false)
        let route = try await model.deviceCallRouter.dial(agentID: id, number: "10000", mode: .vowlan,
                                                         simAccount: "sim2", simSlots: roster)
        func interrupt(_ index: Int) {
            _ = model.receiveOwnedCallEvent(.init(agentID: id, callID: "native-\(index)", state: .active,
                transport: .vowlan, transportEpoch: 1, number: "10000", direction: "outgoing",
                backendCallID: "backend-\(index)", slotIndex: 1))
            let stale = DeviceCallEvent(agentID: id, callID: "native-\(index)", state: .ended, transport: .vowlan,
                transportEpoch: 1, number: nil, direction: "outgoing", backendCallID: "stale",
                slotIndex: 1, bearerFailure: true)
            _ = model.receiveOwnedCallEvent(stale)
            XCTAssertNil(model.carrierInterruption)
            XCTAssertEqual(model.callLifecycleSnapshot.state, .active)
            let now = Date()
            let end = CallRecord(id: "backend-\(index)", index: 0, direction: "outgoing",
                state: "ended", number: nil, startedAt: now.addingTimeInterval(-28), updatedAt: now,
                endedAt: now, missed: false, connectedAt: now.addingTimeInterval(-21),
                androidID: "native-\(index)", slotIndex: 1, carrierResourceUnavailable: true)
            _ = model.applyAgentCallRecord(end, agentID: id)
            _ = model.applyAgentCallRecord(end, agentID: id)
        }
        interrupt(1)
        XCTAssertEqual(backend.dials.count, 1, "receiving a release must never dial")
        XCTAssertEqual(model.carrierInterruption?.id, route.systemUUID)
        XCTAssertEqual(history.loadCallHistory().first?.endedWithBearerFailure, true)
        model.numberInput = "10086"
        model.selectSIMSlot("sim1", for: id)
        AndroidAgentBindingPreference.set("another-device")
        await model.retryCarrierCall(route.systemUUID)
        await model.retryCarrierCall(route.systemUUID)
        XCTAssertEqual(backend.dials.map(\.account), ["sim2", "sim2"])
        XCTAssertEqual(backend.dials.map(\.number), ["10000", "10000"])
        XCTAssertEqual(Set(backend.dials.map(\.operation)).count, 2)
        XCTAssertEqual(model.numberInput, "10086")
        XCTAssertNil(model.carrierInterruption)

        interrupt(2)
        let next = try XCTUnwrap(model.carrierInterruption)
        peer.setSIMSlots([["id": "replacement", "label": "C", "slot_index": 1]])
        await model.retryCarrierCall(next.id)
        XCTAssertEqual(backend.dials.count, 2)
        XCTAssertNil(model.pendingOutgoingCall)
        XCTAssertNil(model.carrierInterruption)
        XCTAssertNotNil(model.errorMessage)
    }

    func testOwnedWLANKeepsSameCallAcrossControlLossAndRetiresItWhenPeerReportsEnd() async throws {
        let a = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "telecom-A", backendCallID: "backend-A")
        let b = try AuthenticatedHealthPeer(agentID: "B", secret: bSecret)
        defer { a.stop(); b.stop() }
        let ae = try await a.start(), be = try await b.start()
        let offline = RecoveryHealthGate()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: { request in
                try await offline.check()
                return try await AuthenticatedHealthPeer.transport(request)
            })
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: credential)
        try await directory.verifyPairing(agentID: "B", endpoint: be, credential: VoWLANCredential(secret: bSecret))
        let oldMode = ConnectionModePreference.selected()
        ConnectionModePreference.set(.bluetooth) // Recovery observes the locked source without standby subscriptions.
        defer { ConnectionModePreference.set(oldMode) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        defer { model.stop() }
        let route = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        a.setCallState("active")
        model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .active,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A"),
            direction: "outgoing", backendCallID: "backend-A"))
        let original = model.callLifecycleSnapshot
        XCTAssertEqual(original.state, .active)
        XCTAssertFalse(model.isVoWLANCallReconnecting)

        await offline.setOffline(true)
        do { try await directory.verifyPairing(agentID: "B", endpoint: be, credential: credential) }
        catch {}
        XCTAssertNotNil(directory.api(for: "A"))
        do { try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: credential) }
        catch {}
        XCTAssertNil(directory.api(for: "A"))
        try await Task.sleep(for: .seconds(16))
        XCTAssertEqual(model.deviceCalls.active, route.key)
        XCTAssertEqual(model.callLifecycleSnapshot, original)
        XCTAssertTrue(model.isVoWLANCallReconnecting)

        let requestsBeforeRecovery = a.requests
        await offline.setOffline(false)
        for _ in 0..<100 where model.isVoWLANCallReconnecting {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(a.requests, requestsBeforeRecovery + 2)
        XCTAssertEqual(model.callLifecycleSnapshot, original)
        XCTAssertFalse(model.isVoWLANCallReconnecting)

        // A later outage must verify again. An authenticated terminal response
        // must retire the original session, even without the long poll.
        try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: credential)
        a.setCallState("ended")
        do { try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: VoWLANCredential(secret: bSecret)) }
        catch {}
        for _ in 0..<40 where model.deviceCalls.active != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, route.systemUUID)
        XCTAssertFalse(a.commands.contains { $0.path == "/api/calls/hangup" })
        XCTAssertTrue(b.commands.isEmpty)
    }

    func testExplicitVoWLANHangupWhileOfflineStopsRecovery() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "telecom-A", backendCallID: "backend-A")
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let offline = RecoveryHealthGate()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: { request in
                try await offline.check()
                return try await AuthenticatedHealthPeer.transport(request)
            })
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: credential)
        let oldMode = ConnectionModePreference.selected()
        ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(oldMode) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        defer { model.stop() }

        let route = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .active,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A"),
            direction: "outgoing", backendCallID: "backend-A"))

        await offline.setOffline(true)
        do { try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: credential) }
        catch {}
        for _ in 0..<40 where await offline.failedAttempts < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        let attemptsBeforeHangup = await offline.failedAttempts
        XCTAssertGreaterThanOrEqual(attemptsBeforeHangup, 2)
        XCTAssertEqual(model.deviceCalls.active, route.key)
        XCTAssertTrue(model.isVoWLANCallReconnecting)

        await model.hangup()
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        XCTAssertFalse(model.isVoWLANCallReconnecting)
        XCTAssertTrue(peer.commands.contains { $0.path == "/api/calls/hangup" && $0.callID == "backend-A" })
        let attemptsAfterHangup = await offline.failedAttempts
        try await Task.sleep(for: .milliseconds(1300))
        let finalAttempts = await offline.failedAttempts
        XCTAssertEqual(finalAttempts, attemptsAfterHangup)
    }

    func testCallPCMPreparationUsesReceiptAliasAndRejectsReplacedNativeInstance() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "telecom-A", backendCallID: "backend-A")
        peer.callScopedPCMVersion = 2
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) }, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let oldMode = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(oldMode) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        defer { model.stop() }
        let route = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan, operationID: "dial-operation")
        peer.setCallState("active")
        model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .active,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A"), direction: "outgoing", backendCallID: "backend-A"))
        XCTAssertEqual(route.key.callID, "dial-operation", "registry key intentionally retains the provisional alias")
        let api = try XCTUnwrap(directory.api(for: "A"))
        let binding = try await model.callPCMBinding(api: api)
        XCTAssertEqual(binding, .init(agentID: "A", backendID: "backend-A", androidID: "telecom-A"))
        peer.setNativeOverride("replacement-instance")
        do { _ = try await model.callPCMBinding(api: api); XCTFail("replacement native instance was accepted") }
        catch { XCTAssertTrue(error is DeviceCallRoutingError) }
    }

    func testVoWLANRecoveryExpiresWhenPeerReturnsNoCallAfterRestart() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "telecom-A", backendCallID: "backend-A")
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let offline = RecoveryHealthGate()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: { request in try await offline.check(); return try await AuthenticatedHealthPeer.transport(request) })
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: credential)
        let oldMode = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(oldMode) }
        var now = 0.0
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, voWLANRecoveryNow: { now })
        defer { model.stop() }
        let route = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        peer.setCallState("active")
        model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .active,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A"), direction: "outgoing", backendCallID: "backend-A"))
        await offline.setOffline(true)
        do { try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: credential) } catch {}
        for _ in 0..<40 where !model.isVoWLANCallReconnecting { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(model.isVoWLANCallReconnecting)
        // Rebooted peer is reachable but has neither the old active call nor its history.
        peer.setCallState(nil); await offline.setOffline(false)
        now = VoWLANCallRecoveryPolicy.window + 1
        for _ in 0..<100 where model.deviceCalls.active != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, route.systemUUID)
        XCTAssertTrue(model.callLifecycleSnapshot.state.isTerminal)
        XCTAssertFalse(model.isVoWLANCallReconnecting)
        XCTAssertTrue(model.errorMessage?.contains("恢复超时") == true)
        for _ in 0..<40 where peer.commands.filter({ $0.path == "/api/calls/hangup" }).isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(peer.commands.contains { $0.path == "/api/calls/hangup" && $0.callID == "backend-A" })
    }

    func testEmptyAuthenticatedSnapshotStartsBoundedRecoveryWithoutNetworkError() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "telecom-A", backendCallID: "backend-A")
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) }, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: VoWLANCredential(secret: aSecret))
        let oldMode = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(oldMode) }
        var now: TimeInterval = 0
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory,
                             voWLANRecoveryNow: { now })
        defer { model.stop() }
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .active,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A"), direction: "outgoing", backendCallID: "backend-A"))
        peer.setCallState(nil)
        directory.start()
        for _ in 0..<80 where !model.isVoWLANCallReconnecting { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(model.isVoWLANCallReconnecting, "empty HTTP 200 must start a budget, not leave a ghost call")
        now = VoWLANCallRecoveryPolicy.window + 1
        for _ in 0..<100 where model.deviceCalls.active != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertTrue(model.callLifecycleSnapshot.state.isTerminal)
        XCTAssertFalse(model.isVoWLANCallReconnecting)
    }

    func testVoWLANRecoveryStopsImmediatelyOnAuthenticationFailure() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "telecom-A", backendCallID: "backend-A")
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let offline = RecoveryHealthGate()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: { request in try await offline.check(); return try await AuthenticatedHealthPeer.transport(request) })
        let credential = try VoWLANCredential(secret: aSecret)
        try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: credential)
        let oldMode = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(oldMode) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), localDirectory: directory)
        defer { model.stop() }
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        peer.setCallState("active")
        model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-A", state: .active,
            transport: .vowlan, transportEpoch: directory.transportEpoch(for: "A"), direction: "outgoing", backendCallID: "backend-A"))
        await offline.setAuthenticationFailed()
        do { try await directory.verifyPairing(agentID: "A", endpoint: endpoint, credential: credential) } catch {}
        for _ in 0..<80 where model.deviceCalls.active != nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertFalse(model.isVoWLANCallReconnecting)
        XCTAssertTrue(model.errorMessage?.contains("认证") == true)
        XCTAssertFalse(peer.commands.contains { $0.path == "/api/calls/hangup" }, "never command a peer with failed identity")
    }

    func testProductionTwoDeviceChainUsesAuthenticatedAPIsAndNeverRetargetsA() async throws {
        let previousMode = ConnectionModePreference.selected()
        ConnectionModePreference.set(.vowlan)
        defer { ConnectionModePreference.set(previousMode) }
        let historyURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: historyURL) }
        let a = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "telecom-A", backendCallID: "backend-A")
        let b = try AuthenticatedHealthPeer(agentID: "B", secret: bSecret, callID: "telecom-B", backendCallID: "backend-B", dialSuffix: "-next")
        a.setCallState(nil); b.setCallState(nil)
        defer { a.stop(); b.stop() }
        let ae = try await a.start(), be = try await b.start()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(),
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verifyPairing(agentID: "A", endpoint: ae, credential: VoWLANCredential(secret: aSecret))
        try await directory.verifyPairing(agentID: "B", endpoint: be, credential: VoWLANCredential(secret: bSecret))
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            localDirectory: directory, callKitController: CallKitController(), historyStore: LocalHistoryStore(directoryURL: historyURL))
        defer { model.stop() }
        let oldBinding = AndroidAgentBindingPreference.selected()
        defer { AndroidAgentBindingPreference.set(oldBinding) }
        let ringing = expectation(description: "B real authenticated subscription"), ended = expectation(description: "B terminal")
        var gotRinging = false, gotEnded = false
        let consume = directory.onCallEvent
        directory.onCallEvent = { event in
            consume?(event)
            if event.agentID == "B", event.state == .ringing, !gotRinging { gotRinging = true; ringing.fulfill() }
            if event.agentID == "B", event.state == .ended, !gotEnded { gotEnded = true; ended.fulfill() }
        }
        let route = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        try await model.deviceCallRouter.sendDTMF("5", for: route.key)
        XCTAssertTrue(a.commands.contains { $0.path == "/api/calls/dtmf" && $0.callID == "backend-A" })
        model.bindAndroidAgent("B")
        let sent = await model.sendSMS(to: "123", content: "fixture only")
        XCTAssertTrue(sent)
        XCTAssertEqual(b.commands.filter { $0.path == "/api/sms/send" }.count, 1)
        XCTAssertFalse(a.commands.contains { $0.path == "/api/sms/send" })
        let started = model.remoteCall?.startedAt
        b.setCallState("incoming")
        await fulfillment(of: [ringing], timeout: 4)
        XCTAssertEqual(model.deviceCalls.active, route.key)
        XCTAssertEqual(model.deviceCallContext.media.owner, route.key)
        XCTAssertEqual(model.remoteCall?.startedAt, started)
        XCTAssertEqual(model.otherDeviceCallReminders.map(\.key.agentID), ["B"])
        XCTAssertFalse(b.commands.contains { $0.path == "/api/calls/answer" || $0.path.contains("audio") })
        b.setCallState("ended")
        await fulfillment(of: [ended], timeout: 4)
        XCTAssertTrue(model.callHistory.contains { $0.sourceAgentID == "B" && $0.sourceCallID == "backend-B" })
        XCTAssertEqual(model.deviceCalls.active, route.key)
        XCTAssertTrue(model.otherDeviceCallReminders.isEmpty)
        await model.hangup()
        XCTAssertTrue(a.commands.contains { $0.path == "/api/calls/hangup" && $0.callID == "backend-A" })
        XCTAssertFalse(b.commands.contains { $0.path == "/api/calls/hangup" })
        model.bindAndroidAgent("B")
        try await model.callKitStart(number: "fixture")
        XCTAssertEqual(model.deviceCalls.active?.agentID, "B")
        XCTAssertEqual(a.commands.filter { $0.path == "/api/calls/dial" }.count, 1)
        XCTAssertEqual(b.commands.filter { $0.path == "/api/calls/dial" }.count, 1)
        await model.hangup()
    }

    func testPairingBDoesNotOverwriteACredentialOrRoute() async throws {
        let a = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        let b = try AuthenticatedHealthPeer(agentID: "B", secret: bSecret)
        defer { a.stop(); b.stop() }
        let aEndpoint = try await a.start(), bEndpoint = try await b.start()
        let store = MemoryWLANCredentials()
        let aCredential = try VoWLANCredential(secret: aSecret)
        try store.save(aCredential, agentID: "A")
        let directory = LocalDeviceDirectory(credentials: store, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verify(agentID: "A", endpoint: aEndpoint)
        try await directory.verifyPairing(agentID: "B", endpoint: bEndpoint,
            credential: VoWLANCredential(secret: bSecret))
        XCTAssertEqual(store.load(agentID: "A"), aCredential)
        XCTAssertEqual(store.load(agentID: "B")?.secret, bSecret)
        XCTAssertEqual(directory.routes(for: "A")?.vowlan, aEndpoint)
        XCTAssertEqual(directory.routes(for: "B")?.vowlan, bEndpoint)
        XCTAssertEqual(a.requests, 1); XCTAssertEqual(b.requests, 1)
    }

    func testWrongHealthIdentityCannotJoinTwoTransports() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "B", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let store = MemoryWLANCredentials()
        try store.save(VoWLANCredential(secret: aSecret), agentID: "A")
        let directory = LocalDeviceDirectory(credentials: store, healthTransport: AuthenticatedHealthPeer.transport)
        do { try await directory.verify(agentID: "A", endpoint: endpoint); XCTFail("wrong identity accepted") } catch {}
        XCTAssertNil(directory.routes(for: "A")?.vowlan)
        XCTAssertNil(directory.routes(for: "B"))
        XCTAssertEqual(peer.requests, 1)
    }

    func testLegacyCredentialMigratesOnlyAfterAuthenticatedBinding() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let store = MemoryWLANCredentials(legacy: try VoWLANCredential(secret: aSecret))
        let directory = LocalDeviceDirectory(credentials: store, legacyBinding: { "A" },
            healthTransport: AuthenticatedHealthPeer.transport)
        do { try await directory.verify(agentID: "B", endpoint: endpoint); XCTFail("legacy key copied to stranger") } catch {}
        XCTAssertNil(store.load(agentID: "B"))
        XCTAssertEqual(peer.requests, 0)
        try await directory.verify(agentID: "A", endpoint: endpoint)
        XCTAssertEqual(store.load(agentID: "A")?.secret, aSecret)
        XCTAssertEqual(peer.requests, 1)
    }

    func testHTTP200WithoutHMACNeverMakesDeviceReady() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, includeProof: false)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let store = MemoryWLANCredentials()
        try store.save(VoWLANCredential(secret: aSecret), agentID: "A")
        let directory = LocalDeviceDirectory(credentials: store, healthTransport: AuthenticatedHealthPeer.transport)
        do { try await directory.verify(agentID: "A", endpoint: endpoint); XCTFail("unsigned 200 accepted") } catch {}
        XCTAssertNil(directory.api(for: "A"))
        XCTAssertEqual(peer.requests, 1)
    }

    func testDefaultDialBindingDoesNotFilterBIncomingEvents() async throws {
        let a = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        let b = try AuthenticatedHealthPeer(agentID: "B", secret: bSecret)
        defer { a.stop(); b.stop() }
        let aEndpoint = try await a.start(), bEndpoint = try await b.start()
        let store = MemoryWLANCredentials()
        try store.save(VoWLANCredential(secret: aSecret), agentID: "A")
        try store.save(VoWLANCredential(secret: bSecret), agentID: "B")
        let directory = LocalDeviceDirectory(credentials: store, legacyBinding: { "A" },
            apiFactory: { AirSIMAPI(route: $0, transport: PeerHTTPTransport()) },
            healthTransport: AuthenticatedHealthPeer.transport)
        defer { directory.stop() }
        try await directory.verify(agentID: "A", endpoint: aEndpoint)
        try await directory.verify(agentID: "B", endpoint: bEndpoint)
        let incoming = expectation(description: "B incoming while default remains A")
        var received: [DeviceCallEvent] = []
        var deliveredB = false
        directory.onCallEvent = { event in
            received.append(event)
            if event.agentID == "B", !deliveredB { deliveredB = true; incoming.fulfill() }
        }
        directory.start()
        await fulfillment(of: [incoming], timeout: 2)
        XCTAssertTrue(received.contains { $0.agentID == "B" && $0.callID == "call-B" && $0.state == .ringing })
        XCTAssertNotNil(directory.api(for: "A"))
    }

    func testDeletedDeviceCannotReappearFromSavedRoute() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let store = MemoryWLANCredentials(legacy: try VoWLANCredential(secret: aSecret))
        try store.save(VoWLANCredential(secret: aSecret), agentID: "A")
        let directory = LocalDeviceDirectory(credentials: store, legacyBinding: { "A" },
            healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verify(agentID: "A", endpoint: endpoint)
        try await directory.forget(agentID: "A")
        do { try await directory.verify(agentID: "A", endpoint: endpoint); XCTFail("deleted credentials were reused") } catch {}
        XCTAssertNil(directory.api(for: "A"))
        XCTAssertNil(store.load(agentID: "A"))
        XCTAssertEqual(peer.requests, 1)
    }

    func testManualRouteAndBonjourMergeKeepTheVerifiedAgent() async throws {
        let manual = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        let bonjour = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { manual.stop(); bonjour.stop() }
        let old = try await manual.start(), fresh = try await bonjour.start()
        let store = MemoryWLANCredentials()
        try store.save(VoWLANCredential(secret: aSecret), agentID: "A")
        let directory = LocalDeviceDirectory(credentials: store, healthTransport: AuthenticatedHealthPeer.transport)
        try await directory.verify(agentID: "A", endpoint: old)
        try await directory.verify(agentID: "A", endpoint: fresh)
        XCTAssertEqual(directory.agentIDs, ["A"])
        XCTAssertEqual(directory.routes(for: "A")?.vowlan, fresh)
        XCTAssertNil(directory.metadata(for: "A")?.phoneNumber)
    }

    func testRepairAtSameAddressVerifiesStagedCredentialBeforeRetiringLivePeer() async throws {
        let id = "repair-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); VoWLANPairingRecordStore.remove(agentID: id) }
        let endpoint = try await peer.start()
        let candidate = VoWLANDiscoveredAgent(id: id, endpoint: endpoint, deviceName: "Untrusted",
            manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        let store = MemoryWLANCredentials(), keys = MemoryE2EKeyStore()
        let directory = LocalDeviceDirectory(credentials: store, e2eKeys: keys,
            healthTransport: AuthenticatedHealthPeer.transport)
        let first = try VoWLANCredential(secret: aSecret)
        let second = try VoWLANCredential(secret: bSecret)
        let sms = E2EKeyRecord(key: Data(repeating: 8, count: 32), deviceID: "iphone")
        try await directory.verifyPairing(agentID: id, endpoint: endpoint, credential: first)
        let epoch = directory.transportEpoch(for: id)
        directory.stagePairing(agentID: id, credential: second, e2e: .save(sms))
        await directory.verifyCandidates([candidate])
        XCTAssertEqual(peer.requests, 2, "An old peer at the same address cannot count as a new proof")
        XCTAssertTrue(directory.hasPendingPairing(agentID: id))
        XCTAssertEqual(directory.api(for: id)?.route, .vowlan(endpoint: endpoint, credential: first))
        XCTAssertEqual(store.load(agentID: id), first)
        XCTAssertTrue(keys.all.isEmpty)

        // A verified registration can arrive even while the gateway is offline.
        try await directory.persistPairing(agentID: id, credential: second, endpoint: nil, deviceName: nil)
        XCTAssertFalse(directory.hasPendingPairing(agentID: id))
        XCTAssertEqual(store.load(agentID: id), second)
        XCTAssertEqual(keys.all[id], sms)
        XCTAssertNil(directory.api(for: id))
        XCTAssertFalse(directory.isOnlineForDisplay(id))
        XCTAssertNil(directory.presentationRoute(for: id))
        let entries = VoWLANPairingRecordStore.records().filter { $0.agentID == id }
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.id, VoWLANPairingRecordStore.pairingID(for: second, agentID: id))
        XCTAssertEqual(entries.first?.deviceName, "Fixture Android")
        XCTAssertEqual(entries.first?.endpoints.first?.endpoint, endpoint)

        // Legacy pairing can still rotate back using a new signed health response.
        directory.stagePairing(agentID: id, credential: first)
        await directory.verifyCandidates([candidate])
        XCTAssertEqual(directory.api(for: id)?.route, .vowlan(endpoint: endpoint, credential: first))
        XCTAssertGreaterThan(directory.transportEpoch(for: id), epoch)
        XCTAssertFalse(directory.hasPendingPairing(agentID: id))
        XCTAssertEqual(keys.all[id], sms, "A local-only claim does not change the cloud SMS key")
    }

    func testDelayedProofCannotOverwriteNewPairingOrResurrectForgottenPhone() async throws {
        let id = "repair-race-" + UUID().uuidString
        let peer = try AuthenticatedHealthPeer(agentID: id, secret: aSecret)
        defer { peer.stop(); VoWLANPairingRecordStore.remove(agentID: id) }
        let endpoint = try await peer.start(), boundary = TelemetryHealthBoundary()
        let store = MemoryWLANCredentials(), keys = MemoryE2EKeyStore()
        let directory = LocalDeviceDirectory(credentials: store, e2eKeys: keys,
            healthTransport: { try await boundary.send($0) })
        let first = try VoWLANCredential(secret: aSecret)
        let second = try VoWLANCredential(secret: bSecret)
        let sms = E2EKeyRecord(key: Data(repeating: 9, count: 32), deviceID: "iphone")
        for forget in [false, true] {
            let held = expectation(description: "prior signed response in flight"), gate = ResponseGate()
            boundary.holdNext(held, gate: gate)
            directory.stagePairing(agentID: id, credential: first, e2e: .remove)
            let old = Task { try await directory.verify(agentID: id, endpoint: endpoint) }
            await fulfillment(of: [held], timeout: 2)
            if forget {
                try await directory.forget(agentID: id)
            } else {
                directory.stagePairing(agentID: id, credential: second, e2e: .save(sms))
                try await directory.persistPairing(agentID: id, credential: second, endpoint: nil, deviceName: "Redmi")
            }
            await gate.release()
            do { try await old.value; XCTFail("A superseded proof cannot commit") }
            catch is CancellationError {}
            XCTAssertNil(directory.api(for: id))
            XCTAssertFalse(directory.hasPendingPairing(agentID: id))
            XCTAssertEqual(store.load(agentID: id), forget ? nil : second)
            XCTAssertEqual(keys.all[id], sms)
        }
    }

    func testNewRegistrationSupersedesInFlightCredentialWrite() async throws {
        let id = "repair-save-" + UUID().uuidString
        defer { VoWLANPairingRecordStore.remove(agentID: id) }
        let first = try VoWLANCredential(secret: aSecret)
        let second = try VoWLANCredential(secret: bSecret)
        let started = expectation(description: "first credential write began")
        let gate = DispatchSemaphore(value: 0)
        let store = MemoryWLANCredentials(beforeSave: { credential in
            guard credential == first else { return }
            started.fulfill()
            _ = gate.wait(timeout: .now() + 3)
        })
        let keys = MemoryE2EKeyStore()
        let directory = LocalDeviceDirectory(credentials: store, e2eKeys: keys)
        directory.stagePairing(agentID: id, credential: first, e2e: .remove)
        let old = Task {
            try await directory.persistPairing(agentID: id, credential: first, endpoint: nil, deviceName: "Old")
        }
        await fulfillment(of: [started], timeout: 2)
        let sms = E2EKeyRecord(key: Data(repeating: 9, count: 32), deviceID: "iphone")
        directory.stagePairing(agentID: id, credential: second, e2e: .save(sms))
        gate.signal()
        try await directory.persistPairing(agentID: id, credential: second, endpoint: nil, deviceName: "New")
        do { try await old.value; XCTFail("The first save cannot complete the second registration") }
        catch is CancellationError {}
        XCTAssertEqual(store.load(agentID: id), second)
        XCTAssertEqual(keys.all[id], sms)
        XCTAssertEqual(VoWLANPairingRecordStore.records().filter { $0.agentID == id }.map(\.deviceName), ["New"])
        XCTAssertFalse(directory.hasPendingPairing(agentID: id))
        XCTAssertFalse(directory.isOnlineForDisplay(id))
    }

    func testFailedSMSRotationPreservesVerifiedPairingButNeverReportsOldKeyReady() async throws {
        let id = "e2e-failure-" + UUID().uuidString
        defer {
            VoWLANPairingRecordStore.remove(agentID: id)
            PairingSMSStatus.reset(id)
        }
        let credentials = MemoryWLANCredentials()
        let directory = LocalDeviceDirectory(credentials: credentials,
            e2eKeys: MemoryE2EKeyStore(failure: .unavailable))
        let credential = try VoWLANCredential(secret: aSecret)
        let change = E2EPairingKeyChange.save(.init(key: Data(repeating: 7, count: 32), deviceID: "fixture"))
        directory.stagePairing(agentID: id, credential: credential, e2e: change)
        try await directory.persistPairing(agentID: id, credential: credential, endpoint: nil, deviceName: "Xiaomi")
        XCTAssertEqual(credentials.load(agentID: id), credential)
        XCTAssertTrue(VoWLANPairingRecordStore.records().contains { $0.agentID == id })
        XCTAssertFalse(directory.hasPendingPairing(agentID: id))
        XCTAssertNil(directory.api(for: id))
        let keys = MemoryE2EKeyStore([id: .init(key: Data(0..<32), deviceID: "fixture")])
        XCTAssertTrue(DeviceSMSKeyStatus.status(agentID: id, store: keys, expectedDeviceID: "fixture").contains("失败"))
        PairingSMSStatus.commit(change, agentID: id, store: keys)
        XCTAssertEqual(DeviceSMSKeyStatus.status(agentID: id, store: keys, expectedDeviceID: "fixture"), "密钥已就绪")
        XCTAssertTrue(DeviceSMSKeyStatus.status(agentID: id, store: keys, expectedDeviceID: "other").contains("变更"))
        XCTAssertEqual(DeviceSMSKeyStatus.status(agentID: id, store: MemoryE2EKeyStore()), "未配置")
    }

    func testStagedKeyChangeCommitsWithCredential() async throws {
        let id = "e2e-" + UUID().uuidString
        defer { VoWLANPairingRecordStore.remove(agentID: id) }
        let keys = MemoryE2EKeyStore()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), e2eKeys: keys)
        let endpoint = try VoWLANEndpoint(host: "10.0.0.1", controlPort: 39000, pcmPort: 39001)
        let credential = try VoWLANCredential(secret: aSecret)
        let record = E2EKeyRecord(key: Data(repeating: 7, count: 32), deviceID: "iphone-air")
        func pair(_ change: E2EPairingKeyChange?) async throws {
            directory.stagePairing(agentID: id, credential: credential, e2e: change)
            try await directory.persistPairing(agentID: id, credential: credential, endpoint: endpoint, deviceName: nil)
        }
        directory.stagePairing(agentID: id, credential: credential, e2e: .save(record))
        XCTAssertEqual(keys.all, [:])
        try await directory.persistPairing(agentID: id, credential: credential, endpoint: endpoint, deviceName: nil)
        XCTAssertEqual(keys.all, [id: record])
        // A local-only pairing leaves the key; a cloud pairing without a key removes it.
        try await pair(nil)
        XCTAssertEqual(keys.all, [id: record])
        try await pair(.remove)
        XCTAssertEqual(keys.all, [:])
        // Deleting the device drops a change that was never committed.
        directory.stagePairing(agentID: id, credential: credential, e2e: .save(record))
        try await directory.forget(agentID: id)
        try await pair(nil)
        XCTAssertEqual(keys.all, [:])
    }

    func testUnprovenPairingWritesNoKey() async throws {
        // The Bonjour claim reply is unauthenticated: only the signed health check commits the key.
        let impostor = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, includeProof: false)
        let android = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { impostor.stop(); android.stop() }
        let impostorEndpoint = try await impostor.start(), androidEndpoint = try await android.start()
        let keys = MemoryE2EKeyStore()
        let directory = LocalDeviceDirectory(credentials: MemoryWLANCredentials(), e2eKeys: keys,
                                             healthTransport: AuthenticatedHealthPeer.transport)
        let record = E2EKeyRecord(key: Data(repeating: 7, count: 32), deviceID: "iphone-air")
        directory.stagePairing(agentID: "A", credential: try VoWLANCredential(secret: aSecret), e2e: .save(record))
        do { try await directory.verify(agentID: "A", endpoint: impostorEndpoint); XCTFail("unsigned health accepted") } catch {}
        XCTAssertEqual(keys.all, [:])
        try await directory.verify(agentID: "A", endpoint: androidEndpoint)
        XCTAssertEqual(keys.all, ["A": record])
    }

    func testEndpointReplacementDropsOldPollResponse() async throws {
        let old = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "old-call")
        let fresh = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, callID: "new-call")
        defer { old.stop(); fresh.stop() }
        let oldEndpoint = try await old.start(), newEndpoint = try await fresh.start()
        let store = MemoryWLANCredentials()
        try store.save(VoWLANCredential(secret: aSecret), agentID: "A")
        let held = expectation(description: "old endpoint has pending event response")
        let gate = ResponseGate()
        let directory = LocalDeviceDirectory(credentials: store,
            apiFactory: { route in
                if case let .vowlan(endpoint, _) = route, endpoint == oldEndpoint {
                    return AirSIMAPI(route: route, transport: GatedPeerHTTPTransport(gate: gate, held: held))
                }
                return AirSIMAPI(route: route, transport: PeerHTTPTransport())
            }, healthTransport: AuthenticatedHealthPeer.transport)
        defer { directory.stop() }
        try await directory.verify(agentID: "A", endpoint: oldEndpoint)
        directory.start()
        await fulfillment(of: [held], timeout: 2)
        let current = expectation(description: "new endpoint event delivered")
        let stale = expectation(description: "old endpoint event suppressed"); stale.isInverted = true
        var deliveredCurrent = false
        directory.onCallEvent = { event in
            if event.callID == "new-call", !deliveredCurrent { deliveredCurrent = true; current.fulfill() }
            if event.callID == "old-call" { stale.fulfill() }
        }
        try await directory.verify(agentID: "A", endpoint: newEndpoint)
        await gate.release()
        await fulfillment(of: [current, stale], timeout: 2)
        XCTAssertEqual(directory.routes(for: "A")?.vowlan, newEndpoint)
    }

    func testOwnedDialReceiptPreservesCanonicalAndBackendIdentities() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let api = AirSIMAPI(route: .vowlan(endpoint: endpoint, credential: try VoWLANCredential(secret: aSecret)),
            transport: PeerHTTPTransport())
        let receipt = try await api.dialOwnedCall(number: "fixture-no-real-call", operationID: "operation-A")
        XCTAssertEqual(receipt.callID, "telecom-A")
        XCTAssertEqual(receipt.backendID, "backend-A")
    }

    func testOwnedDialReceiptRejectsProofForAnotherOperation() async throws {
        let peer = try AuthenticatedHealthPeer(agentID: "A", secret: aSecret, includeProof: false)
        defer { peer.stop() }
        let endpoint = try await peer.start()
        let api = AirSIMAPI(route: .vowlan(endpoint: endpoint, credential: try VoWLANCredential(secret: aSecret)),
            transport: PeerHTTPTransport())
        do {
            _ = try await api.dialOwnedCall(number: "fixture-no-real-call", operationID: "operation-A")
            XCTFail("receipt for another operation was accepted")
        } catch { XCTAssertEqual(error as? DeviceCallRoutingError, .unsupportedPeer) }
    }
}

private final class RecoveryHTTPBoundary: @unchecked Sendable {
    private let lock = NSLock()
    private var health = true, status = true
    func firstHealth() -> Bool { lock.withLock { defer { health = false }; return health } }
    func failFirstStatus() -> Bool { lock.withLock { defer { status = false }; return status } }
}

private struct RecoveryTransport: AirSIMHTTPTransport {
    let boundary: RecoveryHTTPBoundary
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        if boundary.failFirstStatus() { throw URLError(.networkConnectionLost) }
        return try await AuthenticatedHealthPeer.transport(request)
    }
}

/// Deliberately ignores cancellation, modelling a late completion from the old
/// interface. The directory must reject it, even if a transport cannot cancel.
private final class DelayedNetworkLossTransport: AirSIMHTTPTransport, @unchecked Sendable {
    let gate = ResponseGate()
    let held: XCTestExpectation
    private let lock = NSLock()
    private var count = 0
    var requests: Int { lock.withLock { count } }
    init(held: XCTestExpectation) { self.held = held }
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        let first = lock.withLock { count += 1; return count == 1 }
        if first {
            held.fulfill()
            await gate.wait()
            throw URLError(.networkConnectionLost)
        }
        return WiredHTTPResponse(statusCode: 200, body: Data("{\"active\":null,\"history\":[],\"polling\":true,\"poll_interval_s\":2,\"last_poll_error\":\"\",\"revision\":1}".utf8))
    }
}

private final class CursorHTTPBoundary: AirSIMHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var values = [UInt64]()
    var afterValues: [UInt64] { lock.withLock { values } }
    private let onRequest: (@Sendable (UInt64, Int) async -> Void)?
    init(onRequest: (@Sendable (UInt64, Int) async -> Void)? = nil) { self.onRequest = onRequest }
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        let after = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "after" }?.value.flatMap(UInt64.init) ?? 0
        let count = lock.withLock { values.append(after); return values.count }
        await onRequest?(after, count)
        let revision = count == 1 ? 8 : 2
        return WiredHTTPResponse(statusCode: 200, body: Data("{\"active\":null,\"history\":[],\"polling\":true,\"poll_interval_s\":2,\"last_poll_error\":\"\",\"revision\":\(revision)}".utf8))
    }
}

private actor RecoveryHealthGate {
    private var isOffline = false
    private var authenticationFailed = false
    func setAuthenticationFailed() { authenticationFailed = true }
    private(set) var failedAttempts = 0

    func setOffline(_ value: Bool) { isOffline = value }

    func check() throws {
        if authenticationFailed { throw VoWLANControllerError.authenticationFailed }
        if isOffline {
            failedAttempts += 1
            throw URLError(.networkConnectionLost)
        }
    }
}

private actor ResponseGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var open = false
    func wait() async { if !open { await withCheckedContinuation { continuation = $0 } } }
    func release() { open = true; continuation?.resume(); continuation = nil }
}

private struct GatedPeerHTTPTransport: AirSIMHTTPTransport {
    let gate: ResponseGate
    let held: XCTestExpectation
    var heldPath = "/api/calls/events"
    var activeOnly = false
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        let response = try await AuthenticatedHealthPeer.transport(request)
        if request.url?.path == heldPath {
            if activeOnly {
                let json = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
                guard (json?["active"] as? [String: Any])?["state"] as? String == "active" else { return response }
            }
            held.fulfill()
            await gate.wait()
        }
        return response
    }
}

private struct HistoryAckGateTransport: AirSIMHTTPTransport {
    let gate: ResponseGate
    let held: XCTestExpectation
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        if request.url?.path == "/api/calls/history/ack" { held.fulfill(); await gate.wait() }
        let response = try await AuthenticatedHealthPeer.transport(request)
        if request.url?.path == "/api/calls/events",
           var json = try JSONSerialization.jsonObject(with: response.body) as? [String: Any] {
            json["history"] = [["id": "old", "android_id": "old", "index": 0, "direction": "incoming",
                "state": "ended", "started_at": "2026-10-17T10:00:00Z", "updated_at": "2026-10-17T10:00:01Z",
                "ended_at": "2026-10-17T10:00:01Z", "missed": true]]
            return WiredHTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: json))
        }
        return response
    }
}

private final class SMSProducerBoundary: AirSIMHTTPTransport, @unchecked Sendable {
    var beforeInbox: (@Sendable () async -> Void)?
    private let lock = NSLock()
    private var captured: [[String]] = []
    var acks: [[String]] { lock.withLock { captured } }
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        if request.url?.path == "/api/sms" {
            await beforeInbox?()
            return .init(statusCode: 200, body: Data(
                #"[{"sender":"fixture","content":"same","timestamp":"2026-10-18T00:00:00Z","delivery_id":"same-wire-id","source_agent_id":"untrusted","sim_slot":"中国联通 — Club"}]"#.utf8))
        }
        if request.url?.path == "/api/sms/ack" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String:Any]
            lock.withLock { captured.append(body?["ids"] as? [String] ?? []) }
            return .init(statusCode: 200, body: Data("{}".utf8))
        }
        try await Task.sleep(for: .seconds(30))
        throw CancellationError()
    }
}

private struct PeerHTTPTransport: AirSIMHTTPTransport {
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        XCTAssertNil(uploadFileURL)
        return try await AuthenticatedHealthPeer.transport(request)
    }
}

@MainActor
private final class RedialProbeBackend: DeviceCallBackend {
    let epoch: UInt64 = 1
    var dials: [(number: String, account: String?, operation: String)] = []
    func dial(number: String, operationID: String, systemUUID: UUID) async throws -> DeviceBackendCall {
        try await dial(number: number, operationID: operationID, systemUUID: systemUUID, simAccount: nil)
    }
    func dial(number: String, operationID: String, systemUUID: UUID, simAccount: String?) async throws -> DeviceBackendCall {
        dials.append((number, simAccount, operationID))
        return .init(callID: "native-\(dials.count)", backendID: "backend-\(dials.count)", generation: nil)
    }
    func answer(callID: String, generation: UInt64?) async throws { XCTFail("Unexpected answer") }
    func end(callID: String, generation: UInt64?, reject: Bool) async throws { XCTFail("Unexpected hangup") }
    func dtmf(_ digits: String, callID: String, generation: UInt64?) async throws { XCTFail("Unexpected DTMF") }
}

private final class MemoryWLANCredentials: LocalDeviceCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: VoWLANCredential] = [:]
    private let old: VoWLANCredential?
    private let beforeSave: (@Sendable (VoWLANCredential) -> Void)?
    init(legacy: VoWLANCredential? = nil, beforeSave: (@Sendable (VoWLANCredential) -> Void)? = nil) {
        old = legacy
        self.beforeSave = beforeSave
    }
    func load(agentID: String) -> VoWLANCredential? { lock.withLock { values[agentID] } }
    func save(_ credential: VoWLANCredential, agentID: String) throws {
        beforeSave?(credential)
        lock.withLock { values[agentID] = credential }
    }
    func remove(agentID: String) { _ = lock.withLock { values.removeValue(forKey: agentID) } }
    func legacy() -> VoWLANCredential? { old }
}

private final class AuthenticatedHealthPeer: @unchecked Sendable {
    private let listener: NWListener
    private let agentID: String
    private let secret: Data
    private let includeProof: Bool
    private let callID: String
    private let backendCallID: String
    private let dialSuffix: String
    private let deviceName: String?
    struct Command { let path: String; let callID: String? }
    private var commandLog = [Command]()
    var emptyStatus = false
    var callScopedPCMVersion = 0
    private var nativeOverride: String?
    func setNativeOverride(_ value: String) { lock.withLock { nativeOverride = value } }
    var cloudIdentity: IncomingVoIPCall?
    private var callState: String? = "incoming"
    private var simSlots: [[String: Any]]?
    func setSIMSlots(_ slots: [[String: Any]]?) { lock.withLock { simSlots = slots } }
    func setSIMLevel(_ level: Int) {
        setSIMSlots([["id":"SIM-1", "label":"SIM 1", "slot_index":0,
            "signal":["level":level, "observed_at_ms":Date().timeIntervalSince1970 * 1000]]])
    }
    private let lock = NSLock()
    private var requestCount = 0
    private var nonces = Set<String>()
    private var connections: [NWConnection] = []
    private var stopped = false
    var requests: Int { lock.withLock { requestCount } }
    var commands: [Command] { lock.withLock { commandLog } }
    func setCallState(_ value: String?) { lock.withLock { callState = value } }

    init(agentID: String, secret: Data, includeProof: Bool = true, callID: String? = nil, backendCallID: String? = nil, dialSuffix: String = "", deviceName: String? = "Fixture Android", requestedPort: UInt16 = 0) throws {
        self.agentID = agentID; self.secret = secret; self.includeProof = includeProof
        self.callID = callID ?? "call-\(agentID)"
        self.backendCallID = backendCallID ?? self.callID
        self.dialSuffix = dialSuffix
        self.deviceName = deviceName
        listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: requestedPort) ?? 0)
    }
    func start() async throws -> VoWLANEndpoint {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.start(queue: DispatchQueue(label: "AirSIMTests.health-peer"))
            self.receive(connection, accumulated: Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .ready = state, let port = self.listener.port {
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(with: Result { try VoWLANEndpoint(host: "10.0.0.1",
                        controlPort: port.rawValue, pcmPort: 39001) })
                } else if case .failed(let error) = state {
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            listener.start(queue: DispatchQueue(label: "AirSIMTests.health-listener"))
        }
    }
    private func receive(_ connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, complete, error in
            guard let self, let data, error == nil else { connection.cancel(); return }
            let bytes = accumulated + data
            guard let text = String(data: bytes, encoding: .utf8), let split = text.range(of: "\r\n\r\n") else {
                if !complete { self.receive(connection, accumulated: bytes) }; return
            }
            let header = String(text[..<split.lowerBound])
            let length = header.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":").last!.trimmingCharacters(in: .whitespaces)) } ?? 0
            if text[split.upperBound...].utf8.count < length { self.receive(connection, accumulated: bytes); return }
            self.respond(connection, request: text)
        }
    }
    private func respond(_ connection: NWConnection, request: String) {
        lock.withLock { requestCount += 1 }
        let headers = request.components(separatedBy: "\r\n").dropFirst().reduce(into: [String: String]()) { result, line in
            guard let colon = line.firstIndex(of: ":") else { return }
            result[String(line[..<colon]).lowercased()] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        let nonce = headers["x-airsim-vowlan-nonce"] ?? ""
        let timestamp = headers["x-airsim-vowlan-timestamp"] ?? ""
        let rawBody = request.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
        let digest = SHA256.hash(data: Data(rawBody.utf8)).map { String(format: "%02x", $0) }.joined()
        let target = request.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let path = target.split(separator: "?").first.map(String.init) ?? ""
        let method = request.components(separatedBy: "\r\n").first?.split(separator: " ").first.map(String.init) ?? "GET"
        let expected = mac("\(method)\n\(target)\n\(digest)\n\(timestamp)\n\(nonce)")
        let valid = headers["x-airsim-vowlan-signature"] == expected && !nonce.isEmpty
            && lock.withLock { nonces.insert(nonce).inserted }
        var responseStatus = valid ? 200 : 401
        if valid, method == "POST" {
            let input = (try? JSONSerialization.jsonObject(with: Data(rawBody.utf8))) as? [String: Any]
            let callID = input?["call_id"] as? String
            lock.withLock { commandLog.append(.init(path: path, callID: callID)) }
            if path == "/api/calls/answer", let callID, callID != backendCallID { responseStatus = 502 }
        }
        var json: [String: Any] = ["ok": valid, "agent_id": agentID, "canonical_call_ids": true]
        json["call_scoped_pcm_version"] = callScopedPCMVersion
        json["device_name"] = deviceName
        json["sim_slots"] = lock.withLock { simSlots }
        if includeProof { json["identity_proof"] = mac("AIRSIM-HEALTH1\n\(nonce)\n\(agentID)") }
        if path == "/api/calls/dial" {
            let input = (try? JSONSerialization.jsonObject(with: Data(rawBody.utf8))) as? [String: String] ?? [:]
            let operation = input["operation_id"] ?? ""
            json = ["operation_id": operation, "android_id": "telecom-\(agentID)\(dialSuffix)", "backend_id": "backend-\(agentID)\(dialSuffix)",
                "operation_proof": mac("AIRSIM-DIAL1\n\(nonce)\n\(includeProof ? operation : "other-operation")\ntelecom-\(agentID)\(dialSuffix)\nbackend-\(agentID)\(dialSuffix)")]
        }
        if path == "/api/sms/send" { json = ["sent": true, "segments": 1] }
        if path == "/api/calls/events" || path == "/api/calls/status" || path == "/api/calls/resolve" {
            let state = lock.withLock { callState }
            var call: [String: Any] = ["id": backendCallID, "android_id": lock.withLock { nativeOverride } ?? callID, "index": 1,
                    "direction": state == "incoming" ? "incoming" : "outgoing", "state": state ?? "ended",
                    "number": "", "started_at": "2026-10-17T12:00:00Z", "updated_at": "2026-10-17T12:00:00Z",
                    "missed": false]
            if state == "ended" { call["ended_at"] = "2026-10-17T12:01:00Z" }
            json = ["active": state != nil && state != "ended" ? call : NSNull(),
                    "history": state == "ended" ? [call] : [], "polling": true, "poll_interval_s": 2,
                    "last_poll_error": "", "revision": 1]
        }
        if path == "/api/calls/status", emptyStatus { json["active"] = NSNull() }
        if path == "/api/calls/resolve" {
            let input = (try? JSONSerialization.jsonObject(with: Data(rawBody.utf8))) as? [String: String] ?? [:]
            if let cloudIdentity, input["call_id"] == cloudIdentity.callID,
               input["call_uuid"] == cloudIdentity.uuid.uuidString.lowercased(),
               input["generation"] == String(cloudIdentity.generation) { }
            else { responseStatus = 409; json = ["error": "cloud_call_identity_mismatch"] }
        }
        if responseStatus == 502 { json = ["error": "active call id mismatch"] }
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        let head = "HTTP/1.1 \(responseStatus) OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() })
    }
    private func mac(_ value: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: secret)))
            .base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static let transport: LocalDeviceDirectory.HealthTransport = { request in
        var local = request
        var url = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        url.host = "127.0.0.1" // OS socket boundary only; signed path/nonce/body remain real.
        local.url = url.url!
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: local)
        return WiredHTTPResponse(statusCode: (response as! HTTPURLResponse).statusCode, body: data)
    }
    func stopAndWait() async {
        await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                guard case .cancelled = state else { return }
                continuation.resume()
            }
            stop()
        }
    }
    func stop() {
        let shouldStop = lock.withLock { () -> Bool in
            if stopped { return false }
            stopped = true
            return true
        }
        guard shouldStop else { return }
        listener.cancel()
        lock.withLock { connections.forEach { $0.cancel() }; connections.removeAll() }
    }
}

private final class TelemetryHealthBoundary: @unchecked Sendable {
    private let lock = NSLock()
    private var next: (XCTestExpectation, ResponseGate)?
    func holdNext(_ expectation: XCTestExpectation, gate: ResponseGate) {
        lock.withLock { next = (expectation, gate) }
    }
    func send(_ request: URLRequest) async throws -> WiredHTTPResponse {
        let held = lock.withLock { let value = next; next = nil; return value }
        let response = try await AuthenticatedHealthPeer.transport(request)
        if let held { held.0.fulfill(); await held.1.wait() }
        return response
    }
}

private actor DisplayHealthBoundary {
    enum Mode { case valid, timeout, unavailable, invalidProof }
    private var mode: Mode = .valid
    func set(_ value: Mode) { mode = value }
    func send(_ request: URLRequest) async throws -> WiredHTTPResponse {
        switch mode {
        case .valid: return try await AuthenticatedHealthPeer.transport(request)
        case .timeout: throw URLError(.timedOut)
        case .unavailable: return .init(statusCode: 503, body: Data())
        case .invalidProof: return .init(statusCode: 200, body: Data(#"{"ok":true,"agent_id":"impostor"}"#.utf8))
        }
    }
}
