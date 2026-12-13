# Develop integration and device installation — 2026-12-10

- Fast-forwarded local `develop` from `0c11123` through the tested Android/SMS fixes `2401429`, `f666f54`, and `794e139`.
- Version commit `dbde3e6`: iOS 0.9.9 (216), Android 0.9.9 (151).
- Device builds were produced from the develop checkout. Existing application identities and signing were preserved; no app was uninstalled and no data was cleared.

## Packaging correction discovered during installation

The new continuity test's Xcode PBXBuildFile identifier collided with the notification extension's embedding entry. The extension compiled, but was omitted from the app bundle. `cb11969` assigns the test a distinct identifier. `9661af6` adds/fixes the project-integrity check so it recognizes object definitions rather than target attribute references. The check passes 278 unique identifiers and rejects the prior colliding project.

A rebuilt, signed app was inspected before its final installation: the main app, notification-service extension and Live Activity extension all report build 216. The main app and notification-service extension have the identical shared E2E SMS keychain group and the same signing team. The notification extension is present under the app's PlugIns directory. The final install replaces the intermediate package that lacked the extension.

## Observed installation results

- **Redmi M2004J19C:** ADB incremental replacement returned Success; package metadata reports `com.airsim.phonecontrol.standalone`, 0.9.9, version code 151. The signed APK certificate was checked against the previously installed APK and the existing debug key was used for the replacement. MainActivity launched and the app process was running.
- **iPhone Air:** devicectl installation returned success for `com.eric3u.airsim`. Package version is 0.9.9 (216). The device was locked, so a subsequent launch request was rejected as Locked; installation succeeded, but foreground launch was not verified.
- Prior verification: 45 selected iPhone simulator tests passed, Android full JVM suite passed, Standalone and AVF builds passed. No real call or SMS was sent during installation.

## User verification

For an already missing/mismatched cloud SMS key, update both phones and perform one authenticated cloud pairing on the same Wi-Fi. Disable “仅本次配对不写入云端” for that pairing. Lost keys cannot be reconstructed from Relay ciphertext. Check ordinary SMS/OTP content, PCM startup/retry, and call continuity with the user's own test calls.

The `codex/android-dec09` worktree and merged branch are removed after this record is merged. Continue work in the develop checkout. Existing private/untracked App Store materials in develop remain outside these commits. This operation does not publish a GitHub release, TestFlight build or App Store update.
