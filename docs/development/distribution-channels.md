# iOS distribution channels

The project defaults to `AIRSIM_DISTRIBUTION_CHANNEL=sideload`. This preserves external release checking for developer and self-signed builds. App Store and TestFlight archives must explicitly use `iOS/config/AppStore.xcconfig`:

```sh
xcodebuild archive \
  -project iOS/AirSIM.xcodeproj -scheme AirSIM \
  -destination 'generic/platform=iOS' \
  -xcconfig iOS/config/AppStore.xcconfig \
  -archivePath /absolute/path/AirSIM.xcarchive \
  CURRENT_PROJECT_VERSION=NEW_UNUSED_BUILD_NUMBER
```

Supply the existing signing configuration separately. Do not commit signing credentials or a personal development team. Use a new build number when uploading; this integration deliberately retains the existing project version instead of pretending to be the already-submitted build 210.

The value is embedded in the final Info.plist; it is not selected by reviewer identity, remote flags, user defaults, or an unreliable receipt check. A sandbox receipt only changes the displayed TestFlight label. The explicit appstore channel prevents GitHub IPA metadata requests, automatic update offers, and the releases/download link. It keeps installed-version notes, support, privacy and license information. `Sideload.xcconfig` explicitly restores the default external-update channel.

Check an archive before upload:

```sh
python3 iOS/scripts/verify-app-store-bundle.py /absolute/path/AirSIM.xcarchive \
  --build NEW_UNUSED_BUILD_NUMBER --distribution
```

The verifier checks versions, privacy manifests and license resources in the app, Live Activity, notification service and Watch bundles. It does not certify signing, App Review eligibility, privacy questionnaire answers or real-device operation.

## Staged integration scope

The December 6 integration contains common caller-name/reset-race fixes, SIM reselection, localization, privacy manifests, licenses and update-channel policy. It preserves the existing silent-standby implementation and virtual-call/TTS behavior. Consequently this develop snapshot is **not** equivalent to the submitted App Store 210 candidate, and the channel setting alone does not make it submission-ready. Standby retirement and the Dashboard ordinary-notification migration need a separate cross-component change.

Remote invitations remain isolated on `codex/app-store-submission` and its restore snapshot, outside the default develop build. They are experimental: the Relay denies use without INVITES and explicit owner/agent enrollment. No experimental switch or production enrollment is enabled by this integration. Fresh-client pairing/revocation acceptance and deployment-template work are required before importing them. Do not use this change to redeploy the older develop Relay over the deployed review candidate.

## Regression checks

- `sh iOS/scripts/test-app-updates.sh`: both disabled App Store fetches and preserved sideload update lifecycle.
- `sh iOS/scripts/test-callkit-incoming-filter.sh`: existing system-filter behavior and report callbacks.
- `sh iOS/scripts/test-sms-presentation-xctest.sh`: localized SMS labels and timeline/uncertainty behavior.
- `sh iOS/scripts/test-sms-history-xctest.sh`: read-state and deletion identity persistence.
- Xcode test classes: `IncomingCallerNameUpdateTests`, `CallKitProviderResetIdentityTests`, `CallKitNumberPresentationTests`, `AppStoreUpdateChannelTests`, `DistributionResourcesTests`.
