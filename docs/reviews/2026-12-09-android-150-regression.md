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
