# Per-call Android diagnostic flow

The status page's Agent diagnostic card observes every Telecom call reported by
AirSIMInCallService. It is read-only: it does not dial, start capture, request
privileges, repair routing or hang up. A dedicated observer samples once per
second while calls exist, independently of Activity visibility. It reads the
expiring privileged health report and authenticated, call-bound VoWLAN, VoBLE
and cloud counters. Transport labels come from that call’s media session, not
global connection flags.

| Node | Evidence | What remains unverified |
|---|---|---|
| N1 Privilege | Root/Shizuku user-service connection; startup timeout | Permission to capture carrier audio |
| N2 PCM bridge | Process running | Audio initialization or audible output |
| N3 Carrier | Telecom active/held/ended | Remote media |
| N4 Handshake | Exact call ownership and current PCM initialization; authenticated handshake failure | Playback |
| N5 Downlink capture | Bridge byte deltas, capture route and system silencing | Delivery to remote client |
| N6 Downlink relay | VoWLAN socket writes / cloud WebSocket writes / VoBLE GATT queue acceptance, normalized to PCM bytes | Actual playback on iPhone |
| N7 Uplink receive | Actual remote PCM received (cloud excludes concealment), or decoded VoBLE PCM written to bridge | Actual audio heard by carrier peer |
| N8 Carrier injection | Tx capability, observed route and uplink writes | Human listening verification |
| N9 End | Telecom terminal event | Successful audio during the call |

N5 → N6 and N7 → N8 are parallel branches after N4. Stable node IDs appear in
`call_flow` log records, the UI and diagnostic exports. Flow sequence numbers
contain no phone number or raw call identity. The UI retains recent flows and
transient issues after recovery. A short call can show observed bytes before
the throughput window fills. N6 and N7 use call-bound counters independently
of the bridge report. Missing evidence after a confirmed handshake shows a
warning at hangup. Local calls without a media session skip those steps.
Terminal flows are immutable. History saves on hangup or manual refresh and
cannot cancel the periodic sampler on Android 10–13. New calls do not inherit previous failure history or old
PCM counters. Reconnect resets rate baselines. Local-only and held calls are not
judged by remote throughput. Missing counters show missing evidence instead of a fabricated pass/failure.
VoBLE downlink counts GATT queue acceptance, not over-the-air acknowledgement.
Cloud receiver counts actual incoming PCM, excluding jitter-buffer concealment;
bridge injection remains a separate observation. Late older session bindings
cannot replace a newer active transport’s counters.

For the current 8 kHz mono PCM16 protocol, 16,000 B/s is realtime. Rates use
at least a 3-second delta window, with an 8-second session warmup; below 12,000
B/s is a warning. This is throughput evidence, not proof of packet loss or an
exact diagnosis of physical networking. Stats older than 4 seconds cannot pass.
No raw PCM is stored. Up to six recent completed/live flows are exported and
saved atomically in the app's private `call-diagnostic-flow.txt` every 5 seconds
and on terminal events. Completed snapshots are also stored in bounded, versioned `call-flow-history.bin`
so the Previous Call view survives process restart. Parsing is transactional;
a truncated file cannot partially restore a flow. Active calls are never restored
as live or falsely marked successfully ended. New live flows start independently.

## Compact UI and controls

- Separate Current Call and Previous Call selectors; the latter selects the most
  recent completed call, even while another call is active.
- Compact preparation row → handshake → parallel down/up paths → terminal node.
  Every control is at least 48 dp tall. Status text/icons accompany color.
- Tap a node for its evidence, elapsed transition time and prior transient issue.
  A newly selected flow initially opens its first warning/error, if present.
- Refresh queues a fresh privilege-service read, then samples and redraws; it
  never requests permission, restarts capture or modifies a completed flow.
- Export combines retained flow snapshots and sanitized debug/watchdog logs in
  a private file shared via a scoped content URI (no large Intent text payload).

## December 12 VoWLAN regression

Call-bound frame forwarding previously executed AndroidEarlyMedia.paired() for
every 320-byte chunk and from a 50 ms lifetime guard. This reparsed all pairing
records, verified SHA-256 fingerprints and formatted hex strings under a shared
lock. The observed Redmi call forwarded only about 3.4 KB/s versus 16 KB/s
produced. PairingAuthorizationCache now reuses validated membership for the
exact stored record revision. Changed/revoked/corrupt records invalidate that
membership on the next check; full handshake authentication remains unchanged.
Peer TCP_NODELAY is also set to avoid batching interactive PCM writes.

## Verification

- `./android-standalone/test.sh`: complete suite and APK build passed.
- 65 diagnostic/cache checks: all three transport labels/rates, actual receive vs concealment, current/previous selection (including overlapping calls), restart persistence and corrupt-file rejection, plus concurrent validation, revocation, original measurement timestamps, normal teardown grace, slow-throughput
  node mapping, recovery history, stale reports, call isolation, terminal
  immutability, handshake failure and bounded history.
- 27 call-scoped TCP checks: including three seconds of synthetic duplex PCM
  transferred faster than realtime while the pairing validator takes 40 ms.
- 85 existing bridge unit checks passed.
- Cloud media pump tests verify blocked sends are not counted as delivered, concealment does not inflate received bytes and failures close only their telemetry session. VoBLE tests verify decoded PCM accounting, rejected GATT sends and late native call-ID binding.
- No real calls or SMS were generated by these automated tests. Actual voice
  quality still requires a human call test after installation.

## Device evidence after the forwarding fix

The user-operated Redmi call at 00:46–00:47 China time on December 12
forwarded 529,600 uplink bytes and 529,280 downlink bytes. Steady sampled
forwarding returned to approximately 16,000 B/s. No test calls were initiated
by the agent. This validates transport throughput on that device; human
perceived audio quality is still separate. This live run also exposed two
diagnostic presentation races: cached reports need their original sampling
timestamp for rate deltas, and media teardown may precede Telecom termination.
Both now have dedicated regression checks; terminal handoff uses a bounded
2-second observation grace without changing actual media ownership or hangup.

## UI smoke check (synthetic evidence only)

The final APK was opened in an isolated, offline Android emulator. A synthetic
completed cloud flow was loaded into the private history file; all nine nodes
and their directional branches fit in one diagnostic card. The N6 warning
opened by default, the Previous Call selector restored after restart, and
Refresh left the terminal history bytes unchanged. Export opened Android’s
one-file share sheet and the file contained N1–N9 plus diagnostic logs. No
share target was selected. Screenshot: `compact-flow-synthetic.png` in the
local visualization output; it is not evidence of a real cloud call.
