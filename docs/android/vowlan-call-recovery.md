# VoWLAN call recovery (PR #61 integration)

This integration keeps the original CallKit UUID, carrier identity and audio route
while a recoverable interruption is in progress. It does not move an in-progress
call to another phone, IP address, Relay, or transport.

## Call-bound PCM v2

Standalone Android advertises `call_scoped_pcm_version: 2` in `/v1/health`.
The iOS client captures the native `android_id` from the original call's status;
for receipt-owned calls it must also match the confirmed native event alias,
not the provisional dial operation ID retained by the registry key.
It never substitutes a new native instance during recovery.

The authenticated PCM preface is:

```
AIRSIMVWL2 <timestamp> <nonce> <signature> <base64(binding)>\n
```

`binding` is UTF-8 `agent_id + "\n" + backend_call_id + "\n" + android_id`.
The existing HMAC-SHA256 / base64url signer signs method `PCM`, path
`/v2/pcm/call`, and the complete binding as the request body. Each attempt uses a
fresh nonce; the existing clock-skew and replay checks still apply. There is no
new publicly exposed socket or unauthenticated fallback.

Android checks the local Agent ID, the exact native call's active state and the
absence of a different active call before connecting the privileged bridge and
again before sending READY. Both PCM forwarding directions check this identity
before forwarding each buffer. A watchdog closes idle sockets when the call
ceases to be eligible or its pairing is revoked. A different ringing call does
not gain media ownership. Held/replaced/ended calls cannot expose another call's
audio.

On a successful v2 attachment, `DirectCallOwnership` binds the exact native ID to
the new socket and cancels its previous hangup ticket. On loss, v2 gets a bounded
45-second Android cleanup grace, including loopback/TLS proxy ingress. Older
protocols retain their existing cleanup policy. A failed first PCM handshake is
not treated as loss of an established owner.

## iOS recovery and compatibility

- Each established control/audio interruption gets a fresh 30-second recovery
  budget. Healthy call duration does not consume the budget.
- Explicit end/replacement stops recovery. Authentication failures, missing
  pairing and terminal HTTP errors stop it immediately.
- Repeated empty status snapshots (including a reboot without old history) and
  unavailable endpoints expire instead of leaving CallKit in recovery forever.
- Timeout finishes the local call, releases audio and makes a best-effort hangup
  request addressed only to the captured backend call ID. Failed peer identity
  never sends that command. Android's bounded guard remains the offline fallback.
- Existing peers still use v1 for ordinary call establishment. Automatic duplex
  PCM reattachment requires v2; a legacy peer's audio loss ends with an upgrade
  notice rather than attaching an unscoped stream to a potentially different call.
- Early media, Watch grants, cloud media, Bluetooth and the default-dialer/SMS
  protocols are unchanged.

## Regression coverage

- Production hangup guard and repository: new PCM cancels a timer already queued
  on the main thread; exact-call rebinding; v2 proxy grace; expired orphan cleanup;
  stale timer generations and unrelated calls remain isolated.
- Real Android TCP relay: initial/reconnected duplex audio, wrong Agent/native
  identity, replay/tampered binding, pairing revocation, replacement during shell
  handshake, and rejection of old sockets without hanging up the new call.
- Swift/Java fixed HMAC wire vector verifies interoperable encoding.
- iOS NetworkPCMTransport: a long healthy call can recover; rejected handshake
  audio is not delivered; exhausted recovery closes sockets and stops retries.
- AppModel: control loss, explicit hangup cancellation, peer-ended calls,
  restart/empty status timeout (including HTTP 200 without any transport error),
  receipt/native alias mapping, and permanent authentication failure.

Automated tests use synthetic Telecom and PCM endpoints. They do not dial real
numbers or establish carrier calls; a real Wi-Fi/cellular switch with both updated
clients remains a release smoke-test requirement.

## Integration validation (2026-12-11)

- `./android-standalone/test.sh`: passed, including Standalone APK/role manifest,
  shared phone-control tests, PCM bridge build/tests, cloud recovery and pure-local
  regressions. The new call-bound TCP suite passed 24 checks; production hangup
  guard suite passed 15 checks; bridge unit suite passed 85 checks.
- `./android-standalone/build.sh`: passed (debug APK; not installed in this task).
- iOS simulator, `EarlyMediaNegotiationTests`, `LocalDeviceDirectoryTests` and
  `DeviceCallActionRouterTests`: 104 tests, zero failures. Includes bounded recovery
  from an empty authenticated snapshot even without a transport failure.
- `git diff --check`: passed.

The foreground refresh regression now suspends its old request explicitly instead
of assuming scheduling completes within 200 ms. No real carrier calls were made.
