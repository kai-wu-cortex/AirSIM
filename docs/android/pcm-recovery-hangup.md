# PCM recovery and remote-call hangup (2026-12-11)

## Problems and changes

- Cloud early-media → duplex transitions and established PCM reconnects previously released the last audio owner while starting a 45-second retry budget. The 12-second lost-owner guard could terminate the carrier call before that budget expired. A temporary call-scoped recovery owner now spans the replacement. It does not claim PCM readiness, is replaced by actual READY ownership, and is revoked on session/socket teardown or exhausted retries. Each established-media recovery gets its own bounded retry budget.
- Watch PCM startup cleanup previously reported a lost owner even when its initial shell handshake failed. Cleanup now arms the guard only when it actually releases an acquired call scope.
- Canceling a timer did not invalidate its already queued main-thread action, and the repository queued a second action after the check. Each pending expiry now has a unique ticket. The final main-thread action verifies the ticket, live ownership and carrier state, then disconnects the exact call without posting again. Ownership checking and disconnect are serialized against scope changes. Actual loss still uses the existing 12-second grace period.

## Regression coverage

- Production cloud manager with synthetic TCP PCM endpoints: successful early/duplex transition, blocked duplex handshake with live control, successful recovery, close during recovery, exhausted 45-second retry budget using an injected monotonic clock. Recovery never fabricates PCM readiness.
- Production Watch relay with a failed first shell handshake: gate released, no lost-owner timer, carrier call retained; existing successful media/revocation coverage remains.
- Production hangup guard and call repository with a queued main-thread fixture: recovery after expiry queued, stale timer versus newer generation, existing scope at expiry, true loss and exact-call isolation, already-ended call. No real calls, SMS or external network are used.
- `android/phone-control-app/test-hangup-guard.sh` runs the actual guard separately from the lightweight scheduling stub used by transport tests. The Standalone suite runs it through `phone-control-app/test.sh`.

## Validation boundary

These changes address premature or stale hangup decisions. They do not confer recording permission or prove a vendor ROM can expose telephony PCM. The separate shell/root attribution fix remains necessary. Customer-device audio and call continuity require a new APK and real-device retesting.

## Verification result

`./android-standalone/test.sh` completed with exit 0 on 2026-12-11, including the Standalone APK build, cloud manager scenarios, 22 Watch relay checks and 7 real hangup-guard/repository checks. The three added failure scenarios were reproduced against the pre-fix code first. No device install or customer-ROM call validation was performed.
