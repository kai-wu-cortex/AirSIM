# 2026-12-06 staged App Store integration

Base: `0ec6a9d` (develop / build 208). Work was prepared in a separate worktree.

## Recovery points

- Baseline tag: `restore/develop-208-base-20261206-130449`.
- Develop source checkpoint: `6387a0ca2744bf59d0b872839204085e08d07a33` (`codex/restore-develop208-20261206-130449`).
- Submission source checkpoint: `46a9173e9571863069763ab39196737b6273b7e1` (`codex/restore-appstore210-20261206-130449`).
- Private local archives also retain untracked submission materials. They are not release assets and must not be uploaded.

## Batch 1: common fixes

Commit `15327dc` adopts all six pre-existing develop tracked modifications without losing their content, then adds the selected common presentation fixes. It includes cached/late incoming caller names, UUID protection around asynchronous provider reset, diagnostics, single-SIM reselection, localized SMS presentation and regression runners. Existing virtual-call behavior is retained.

## Batch 2: distribution configuration

Adds explicit `sideload` (default) / `appstore` build settings, channel-specific external-update policy, four bundled privacy manifests, license notices and size-only file metadata queries. Both manual and automatic external release fetching are disabled for the App Store channel; sideload fetching is preserved. Build number remains 208; uploads require a new unused number.

See [distribution-channels.md](distribution-channels.md) for build and artifact-check commands.

## Deferred scope

Remote invitations stay isolated on the submission branch as experimental functionality, unavailable in the default develop build. This batch imports neither the client entry point nor Relay enrollment. It does not enable any invitation setting or deploy a service. Fresh-client pairing and revocation acceptance remain prerequisites for importing that feature.

Silent background audio retirement and Dashboard virtual-call migration are separate changes. AppModel, BackgroundStandbyController, VirtualCallTTSController, Android and Relay production sources are unchanged against the develop baseline. This integration is not equivalent to the submitted build 210 and does not modify that submission.

## Validation

- CallKit incoming-filter smoke: 7 outcomes / 40 assertions passed.
- SMS presentation and submission feedback: 21 XCTest cases passed.
- SMS history: 10 XCTest cases passed.
- Update policy: 21 checks passed; update lifecycle/channel: 48 checks passed.
- Project/plist validation and `git diff --check`: passed.
- iOS/Watch/extensions and the Xcode test targets compiled for the simulator. The sideload artifact passed the four-bundle channel/privacy-resource check.
- Explicit App Store configuration build succeeded; its actual four-bundle artifact passed `--distribution --channel appstore --build 208`. This is an unsigned simulator build, not a distribution archive or signing verification.
- Xcode runtime regression remains **unverified**: both attempts stalled installing/launching the simulator test host; a read-only app-container query also timed out. The 25 selected tests (caller name 8, reset identity 3, number presentation 10, update channel 1, resources 3) must not be reported as passing. Logs/results remain in the local `airsim-develop-integration-20261206` cache directory.
- No real calls, SMS, device installations, signed release upload or deployment were performed.
