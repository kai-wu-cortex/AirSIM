# Cloud SMS decryption continuity — 2026-12-10

## Report and scope

The user confirmed that both ordinary SMS and verification codes can display the prompt asking for local Wi-Fi pairing. This exact prompt comes from `E2ESMSPush.notification(.undecryptable)` in the iOS app/notification extension. It is distinct from Xiaomi's notification privacy placeholders (`收到敏感短信`), already handled by the authorized inbox-recovery pipeline.

Earlier versions used plaintext cloud SMS before E2E support. The recent 143→150 diff did not change AES-GCM/HKDF or its envelope. No evidence indicates that digits themselves are undecodable. This follow-up addresses reproducible key-lifecycle gaps rather than weakening the ciphertext authentication or replacing ciphertext with placeholder text.

## Confirmed code gaps and fixes

1. **Delayed pushes after pairing rotation:** iPhone previously stored one SMS key per Android agent, so a correctly encrypted push sealed before rotation could no longer open. Keychain storage now retains up to three previous authenticated key/device-ID records, accepted for seven days after retirement. The current record's JSON format remains compatible. Both the app and notification extension try these bounded candidates with the original AES-GCM agent/device/delivery authentication; an incorrect key, modified delivery or different agent still fails. Removing an agent's key or all keys removes the archived keys too. Expired candidates cannot be used; normal rotation prunes expired storage. A newly authenticated pairing may replace a corrupt old record, but a locked/unentitled keychain remains an error.

2. **SMS key commit depended on PCM readiness:** Android saves the encrypted SMS registration before starting the call gateway. Bonjour pairing staged the iPhone key only in memory until signed health passed; manual pairing could reject missing control/PCM ports after Android had already saved the new key. Android now returns an HMAC acknowledgement only after the pairing secrets and SMS key have been saved. It authenticates the exact original registration SHA-256, pairing session, client public key and Android agent ID using the fresh VoWLAN secret sent inside the encrypted claim. iPhone verifies that acknowledgement and commits the SMS key before any optional call-route probe. This does not mark a call endpoint online or bypass its independent route proof/health verification. Peers without the new acknowledgement keep the existing signed-health fallback; a present invalid acknowledgement is rejected.

3. **Equivalent Relay spelling deleted keys:** host/scheme case, the default HTTPS port and trailing slashes now normalize before determining whether the Relay actually changed. A genuinely different Relay/path retains the existing policy of clearing keys and requiring a new authenticated cloud pairing.

The Chinese error copy now asks users to update both sides, pair once on the same Wi-Fi, and disable the pairing-page local-only switch so the cloud SMS key is actually exchanged. It does not imply verification-code SMS uses a proprietary encryption format.

## Verification

- macOS XCTest executes the actual shared crypto/key-history/push-classification/acknowledgement code: 27 tests passed, including ordinary Chinese, OTP with leading zeroes, amounts, full-width digits and emoji.
- Rotation test opens an already sealed push after key replacement; different agent/delivery remains rejected; device-ID changes retain old AAD binding; removal disables all keys.
- Archived records are bounded, expiring and Codable. Canonically identical Relay URLs preserve keys.
- An independent Python HMAC vector is asserted in Android CoreTests and Swift; session/client/agent/registration tampering cannot commit a key.
- Full Android JVM suite and Standalone/AVF builds passed. Full iOS app, notification and Watch targets built; the actual iPhone Air simulator executed all 45 selected crypto, continuity, pairing-policy and app push tests with zero failures. Simulator code signing was disabled, so physical shared-keychain entitlement access still requires a signed device check.
- No real OTP, SMS or private keys were collected, transmitted or sent as tests. No customer pairing was changed, no app installed and no release deployed.

## Recovery and compatibility

Both iOS and Android updates are needed for the independent registration acknowledgement. The cloud Relay protocol and deployment do not change. An already lost key cannot be reconstructed from Relay ciphertext. Existing installations that are out of sync need one authenticated pairing after updating both sides; these fixes protect subsequent key commits and delayed pushes. This is not a claim that already undecryptable historical notifications can always be recovered, or that the customer's exact failure timeline was captured.
