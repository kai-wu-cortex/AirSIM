# Android 150 regression investigation — 2026-12-09

## Baselines

- Previous published Android release: `v0.9.8.29`, version code 143, commit `add134b`.
- Reported release: `v0.9.9`, version code 150, commit `2b85d6c`.
- Fix checkout starts at local develop `0c11123`, in isolated branch `codex/android-dec09`.
- This compares the published source tags. It does not prove the exact prior APK installed on each affected customer's phone.

## Findings

| Area | 143 → 150 change | Assessment |
| --- | --- | --- |
| `android/phone-audio-bridge` | No source diff | No evidence of a changed capture implementation between these tags. This does not rule out runtime or integration regressions. |
| PCM relay, cloud PCM pump, process policy, compatibility evaluator | No source diff | Do not change capture source, privilege handling, buffer policy or readiness checks without a failure trace. |
| Cloud carrier state (`357f8e2`) | Sends carrier ACTIVE before PCM READY, including reconnect replay | Fixes a connected phone incorrectly appearing to wait for an answer. ACTIVE no longer implies usable PCM audio. |
| Shizuku bridge | Adds SIM metadata transaction and resolver | Startup code is unchanged. The new metadata path does execute inside the privileged service; no failure evidence links it to this report. |
| Standalone UI (`98b694b`) | Adds local call/SMS pages | Dial submission had no immediate UI feedback. |
| Diagnostic sharing | Both versions put the full log in `Intent.EXTRA_TEXT` | Existing size-dependent crash, now conclusively observed in the supplied stack. |

The supplied crash identifies Android's activity-launch Binder transaction, not AudioRecord or PCM. `BridgeLog` retains two files of up to approximately 512 KiB each, and sending the combined string inside a chooser can exceed the Binder transaction budget. The old release used the same unbounded sharing implementation.

The later pasted log was cleared after the crash, contains dialing and carrier ACTIVE, and stops before an actual PCM failure. It cannot identify a capture, privilege, socket or handshake cause. `local_audio_policy ... silence=false` and `voble_gatt_start_deferred` are not PCM exception evidence.

## Changes

1. Share immutable UTF-8 diagnostic/crash files using a private read-only content provider and an exact URI read grant. No log body is embedded in the Intent. Export files expire on a later export after 24 hours; a new export never overwrites a previously granted snapshot. No storage permission is added.
2. Limit clipboard copies to recent text with a Chinese notice directing users to complete file export. Catch sharing/clipboard failures and present Chinese feedback instead of crashing.
3. Show immediate dialing progress, match only a newly observed outgoing call, prevent repeated taps while pending, distinguish ringing from ACTIVE, and stop progress on failure/end. A missing callback times out after 15 seconds with an uncertainty message; it never auto-redials. Recent-call dialing returns to the dial panel so feedback is visible.
4. Add bounded PCM failure diagnostics for connect/handshake/stream setup, plus READY and first-frame markers. Keep the existing carrier state, retry budget, capture implementation and audio routing behavior.

## Verification

- `android/phone-control-app/test.sh`: full existing JVM suite plus new diagnostic/dial tests.
- `test-diagnostic-dial.sh`: multi-megabyte Chinese/emoji file round-trip, independent snapshots, traversal/symlink rejection, old-file cleanup, bounded clipboard, delayed callbacks, duplicate taps, active/held/end, submission failure and timeout.
- `test-local-phone.sh`: existing local phone/SMS presentation tests.
- `test-cloud-call.sh`: actual cloud manager with loopback test sockets, including failed PCM connect and malformed handshake diagnostics while preserving carrier ACTIVE and sending no fake audio.
- Standalone and AVF shared-source APK builds, including pre-33 Java API compatibility verification.
- No real phone calls or SMS sent. The affected Huawei Android 10 device has not been tested; no claim that its PCM failure is resolved.

## Remaining PCM evidence

On an affected device, retain logs from before starting the bridge through the failure. Needed: privilege channel and bridge startup/status evidence, `standalone_pcm_start_failed phase=...` with exception, PCM health evidence / capture stage, and whether the old APK works with the same SIM, privilege, transport and configuration. Do not clear logs before exporting. Compare old/new only in a controlled test, without uninstalling or wiping pairing data.

Official sharing guidance: https://developer.android.com/training/secure-file-sharing/share-file

## Follow-up — 2026-12-10: authorized Shizuku, failed PCM, approximately 12-second hangup

The supplied screenshots show Shizuku's application grant enabled while AirSIM reports `Shizuku 服务启动失败`, permission channel disconnected and PCM pending. The header simultaneously claims VoWLAN/PCM ready. Authorization, a connected user-service Binder, a running PCM child, successful audio handshake and actual bidirectional audio are separate facts.

The two newly supplied files could not be opened: their shared-pasteboard temporary paths no longer exist. Searches of attachments, downloads and the shared pasteboard found no matching copies. An older October diagnostics file is unrelated and was not treated as evidence for this incident. The specific customer's underlying PCM-start exception and exact hangup event remain unverified.

Confirmed code defects addressed in this follow-up:

- A running frontend gateway unconditionally set `pcm_ready=true`, masking a stopped Standalone backend. Standalone now requires the privileged bridge process status, including the immediate MainActivity readiness check. An already-owned, still-authorized call keeps its control sockets while PCM is unavailable; readiness becomes false rather than tearing down that call as a side effect of a health observation. AVF retains its prior backend readiness behavior.
- `onServiceConnected` discarded a validated permission channel when PCM startup or reapplying the audio policy threw. The channel now stays connected, those failures have distinct diagnostics, and a startup retry reuses the same Binder/coordinator generation. Actual Binder-connect failures still report a disconnected user service.
- `VoWLANPCMRelay` closed the control ownership lease even when the first internal PCM handshake failed. On direct Wi-Fi, that called `RemoteCallHangupGuard.ownerLost`, which schedules an exact-call hangup after **12 seconds**. On loopback/VPN it could immediately disconnect the call. A late dial receipt could also find a closed lease and disconnect the newly created call. Failed first media setup now preserves the control lease for retry and never arms a media-owner-loss hangup. Once PCM has successfully established, the existing exact-call loss behavior remains.

The 12-second path existed in the previous published source as well; increased PCM startup failures can expose it. The code-path match is not proof that the unavailable customer logs contain `remote_owner_lost_hangup`.

Regression evidence:

- Actual TCP relay test: malformed first backend handshake, native call preserved, same control lease retained, successful subsequent handshake, then established proxy loss still ends only its own call.
- Running that test with the prior relay cleanup call fails with `first failed PCM handshake disconnected call or armed hangup`; the fixed relay passes.
- Both Wi-Fi and loopback ownership tests cover failure before a late dial receipt, no hangup scheduled, retry recovery, and established media loss retaining the guard.
- Coordinator test covers startup exception with retained permission channel, successful retry without changing its generation, status following process exit, clearing stale running status after a failed query, and refusal after channel disconnect.
- Readiness tests cover a listening frontend masking a stopped Standalone backend and unchanged AVF behavior.
- Full JVM suite, cloud manager tests and both shared-source APK variants passed. These are controlled tests; no customer device call or PCM capture was verified.

Outstanding: obtain the original logs again and inspect `shizuku_user_service_connect_failed`, `shizuku_pcm_start_failed`, bridge startup/exit and health evidence, `vowlan_pcm_session_failed`, and the hangup timeline. Do not label the affected ROM's PCM startup cause resolved based only on these changes.
