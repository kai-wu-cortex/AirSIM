import CryptoKit
import XCTest
@testable import AirSIM

final class E2ESMSKeyContinuityTests: XCTestCase {
    func testDelayedPushStillOpensAfterRepairing() throws {
        let store = E2ESMSFixture.store()
        let push = try E2ESMSFixture.push()
        let original = try XCTUnwrap(store.record(agentID: "android-A"))
        try store.save(E2EKeyRecord(key: Data(1...32), deviceID: "iphone-air"), agentID: "android-A")
        XCTAssertEqual(E2ESMSPush.open(push, store: store), .decrypted(E2ESMSFixture.plaintext))
        var changed = push
        changed["delivery_id"] = "other-delivery"
        XCTAssertEqual(E2ESMSPush.open(changed, store: store), .undecryptable)
        changed = push; changed["agent_id"] = "android-B"
        XCTAssertEqual(E2ESMSPush.open(changed, store: store), .undecryptable)
        // Same key bytes but changed device identity still need the old AAD binding.
        try store.save(E2EKeyRecord(key: original.key, deviceID: "new-iphone"), agentID: "android-A")
        XCTAssertEqual(E2ESMSPush.open(push, store: store), .decrypted(E2ESMSFixture.plaintext))
        store.remove(agentID: "android-A")
        XCTAssertEqual(E2ESMSPush.open(push, store: store), .undecryptable)
    }

    func testHistoryIsBoundedExpiredAndCodable() throws {
        var history = E2EKeyHistory()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<5 {
            history.retire(.init(key: Data(repeating: UInt8(index), count: 32), deviceID: "iphone-air"),
                           now: start.addingTimeInterval(Double(index)))
        }
        XCTAssertEqual(history.records(now: start.addingTimeInterval(5)).count, 3)
        XCTAssertEqual(history.records(now: start.addingTimeInterval(5)).first?.key, Data(repeating: 4, count: 32))
        let reloaded = try JSONDecoder().decode(E2EKeyHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(reloaded.records(now: start.addingTimeInterval(5)), history.records(now: start.addingTimeInterval(5)))
        XCTAssertTrue(history.records(now: start.addingTimeInterval(E2EKeyHistory.lifetime + 10)).isEmpty)
    }

    func testOrdinaryAndVerificationTextsDecryptWithoutDependingOnDigits() throws {
        let texts = ["明天见", "验证码 123456，5 分钟内有效。", "【银行】动态密码：000001", "价格 12.50，订单 20261210", "您的验证码是 １２３４５６ 😀"]
        for text in texts {
            let plaintext = E2ESMS.Plaintext(sender: "10086", content: text, timestamp: "2026-12-10T00:00:00Z", truncated: false)
            let json = try JSONSerialization.data(withJSONObject: ["sender": plaintext.sender, "content": text,
                "timestamp": plaintext.timestamp, "truncated": false])
            let aad = Data("AirSIM-E2E/v1|incoming_sms|iphone-air|android-A|test-delivery".utf8)
            let sealed = try AES.GCM.seal(json, using: E2ESMS.subkey(E2ESMSFixture.key, purpose: "sms-in"), authenticating: aad)
            let envelope: [String: Any] = ["v": 1, "kid": E2ESMS.kid(of: E2ESMSFixture.key),
                "n": E2ESMS.base64URL(sealed.nonce.withUnsafeBytes { Data($0) }),
                "ct": E2ESMS.base64URL(sealed.ciphertext + sealed.tag)]
            let push: [AnyHashable: Any] = ["event": "incoming_sms", "agent_id": "android-A", "delivery_id": "test-delivery", "e2e": envelope]
            XCTAssertEqual(E2ESMSPush.open(push, store: E2ESMSFixture.store()), .decrypted(plaintext))
        }
    }

    func testAuthenticatedRegistrationCanCommitSMSKeyBeforePCMIsAvailable() throws {
        let registration = Data(#"{"device_id":"iphone-air","e2e_key":"synthetic-test-key"}"#.utf8)
        let proof = "jDibwkIUVIvvdoIXT0eaJn0l4zNz-U-HJxitic-U6xo"
        let store = MemoryE2EKeyStore()
        let record = E2EKeyRecord(key: Data(0..<32), deviceID: "iphone-air")
        XCTAssertTrue(try E2EPairingAcknowledgement.confirm(proof, secret: Data(0..<32), sessionID: "session-one",
            clientKey: "client-key", agentID: "android-A", registration: registration, change: .save(record), store: store))
        XCTAssertEqual(try store.record(agentID: "android-A"), record)
        // No control route or PCM readiness is involved in validating the exact registration.
        for (session, client, agent, body) in [("wrong", "client-key", "android-A", registration),
             ("session-one", "wrong", "android-A", registration), ("session-one", "client-key", "android-B", registration),
             ("session-one", "client-key", "android-A", Data("changed".utf8))] {
            let empty = MemoryE2EKeyStore()
            XCTAssertFalse(try E2EPairingAcknowledgement.confirm(proof, secret: Data(0..<32), sessionID: session,
                clientKey: client, agentID: agent, registration: body, change: .save(record), store: empty))
            XCTAssertTrue(empty.all.isEmpty)
        }
    }

    func testEquivalentRelayAddressDoesNotDiscardKeys() {
        let store = E2ESMSFixture.store()
        E2EPairingPolicy.relayChanged(from: "https://RELAY.example:443/", to: "https://relay.example", store: store)
        XCTAssertFalse(store.all.isEmpty)
        E2EPairingPolicy.relayChanged(from: "https://relay.example/a/", to: "https://relay.example/b", store: store)
        XCTAssertTrue(store.all.isEmpty)
    }
}
