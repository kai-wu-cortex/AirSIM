# Samsung hotspot one-time pairing

## Scope

This protocol registers an iPhone with the Standalone Agent or the Linux Agent running in Android 16 AVF. It is available only while the foreground Android activity has an explicit two-minute pairing session open.

## Discovery

- DNS-SD service: `_airsim-pair._tcp.local.`
- TXT `v`: `1`
- TXT `session`: random UUID
- TXT `key`: base64url-encoded 32-byte ephemeral X25519 public key
- TXT `expires`: Unix epoch milliseconds
- TXT `e2e`: `1`, only from the Standalone Agent, which keeps an end-to-end SMS key (issue #24); absent in AVF mode

The six-digit confirmation code is deliberately not advertised. It is displayed only by the Android activity and entered on the iOS device.

## Client identity and re-pairing

New Android builds advertise `pcid=1` in pairing TXT and `capabilities.pairing_client_id=1` in `GET /pair/v1/info`. Only when advertised, iOS puts a stable random UUIDv4 in `pairing_client_id` inside the encrypted registration. Android removes it before Agent registration and stores a digest with the VoWLAN credential. Rotation replaces that installation's record. Other clients and older records without an identifiable owner remain valid. An authenticated claim during a call returns HTTP 409 (`call_in_progress`) before any credentials change. Open a fresh pairing window after the call.

## Claim

iOS creates an ephemeral X25519 key pair and derives:

```text
shared = X25519(iOS_private, Samsung_public)
key = HKDF-SHA256(shared, salt=UTF8(session), info=UTF8("AirSIMPair/v1:" + code), length=32)
sealed_registration = nonce(12) || AES-256-GCM(registration_json, key, aad=UTF8(session))
```

It opens the advertised Bonjour endpoint and sends:

```http
POST /pair/v1/claim HTTP/1.1
Content-Type: application/json

{
  "version": 1,
  "session_id": "...",
  "client_public_key": "base64url...",
  "sealed_registration": "base64url..."
}
```

Android checks the local interface and peer address, limits headers to 8 KiB and bodies to 32 KiB, strips local-only fields, and passes the remaining registration to the selected Agent.

### Registration and gateway proofs

Android signs the following UTF-8 text with HMAC-SHA256 using the new VoWLAN secret. The digest covers the original decrypted bytes before any fields are removed.

```text
AIRSIM-PAIR-ACK1\nsession_id\nclient_public_key\nagent_id\nlowercase_hex_sha256(registration_json)
```

iOS verifies the base64url `registration_proof` and saves the identity even if the gateway has no ports. The optional `device_name` is a display hint. A bad acknowledgement rejects the claim. Without an acknowledgement, iOS needs an authenticated direct route or signed health proof. A valid acknowledgement with a missing or bad `route_proof` never installs the supplied ports.

The `_airsim-vowlan._tcp` service advertises `host`, `control_port` and `pcm_port`. When both hotspot and Wi-Fi are available the second local listener uses `lan_host`, `lan_control_port` and `lan_pcm_port`. The `alt_` fields remain available for an overlay. iOS verifies each candidate against the same Agent identity before treating it as online.

### End-to-end SMS key (issue #24)

- iOS adds `e2e_key` to `registration_json` only for a cloud registration, and only when both the Agent (TXT `e2e=1` or `GET /pair/v1/info` `capabilities.e2e_sms: 1`) and the Relay (`/healthz` `capabilities.e2e_sms: 1`) advertise support. The value is 32 random bytes, base64url without padding; Android rejects any other encoding or length and the claim fails.
- Android removes `e2e_key` before `registerPairing` in every mode. Only the Standalone Agent keeps it, per iPhone `device_id` and Relay URL; it is never stored with the registration, logged or uploaded.
- Every cloud pairing replaces the key; a cloud claim without `e2e_key` removes the previous one. A local-only pairing leaves the existing cloud key unchanged on both devices. A failed SMS key update is reported independently of a saved device and a working gateway.
- `e2e_key` travels only in this sealed claim, never in the HMAC-signed `POST /api/push/register` refresh, where Android drops it.

## Replay and diagnostics

- Session lifetime: 120 seconds.
- A session becomes unusable immediately after a correctly authenticated claim is decrypted.
- An incorrect code does not reveal which input failed and may be retried while the session remains open.
- Logs include session lifecycle, trace/result state and safe device-ID suffixes only. Private keys, codes, device secrets, and Push tokens must never be logged.
