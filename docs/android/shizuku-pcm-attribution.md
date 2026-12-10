# Shizuku/root AudioRecord attribution

Implemented in an isolated `codex/shizuku-audio-attribution` worktree based on develop `a07617b`.

## Cause and change

Both `PhoneAudioBridge.streamEarlyAudio` and `streamCallAudio` used the context-free AudioRecord constructor. AOSP Android 12's constructor substitutes `uid:<calling UID>` when the attribution package is absent. This is not a UID-owned Android package and can be rejected by AppOps in a headless Shizuku app_process.

`ShellAttributionContext` extends `ContextWrapper(null)` and supplies the actual process UID with package `root` for UID 0, or `com.android.shell` when the nonnegative UID's app ID is 2000. Other UIDs cannot instantiate it. Package/op-package agree, attribution tag is null, and the attribution source is built with that full UID. No ActivityThread package context is created. Android 14+ also reads the Context's device ID while resolving an audio session, so the headless context returns the physical/default device ID without delegating to a null base.

Both recording paths now share `createAudioRecord`. Only API 31+ root/shell processes use Builder.setContext. The factory checks the nested classes of the **loaded AudioRecord outer class** before resolving Builder, so the existing Builder-free JVM fixture does not accidentally load android.jar's throwing Stub Builder. Older APIs and ordinary app UIDs retain the constructor path. An actual Builder/native permission failure propagates; it never triggers another un-attributed capture attempt.

The voice-downlink source, 8 kHz mono PCM16 wire format, requested buffer, routing, READY timing and cleanup remain the existing contracts.

Sources:

- [AudioRecord.Builder.setContext, API 31](https://developer.android.com/reference/android/media/AudioRecord.Builder#setContext(android.content.Context))
- [AOSP Android 12 AudioRecord](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-12.0.0_r1/media/java/android/media/AudioRecord.java)
- [AOSP Android 15 AudioRecord](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/media/java/android/media/AudioRecord.java)

## Verification — 2026-12-11

- Red/green: missing attribution policy failed first; the real shared factory with its original constructor reproduced `SecurityException: Specified package uid:2000 under uid 2000` against a synthetic Android AppOps allocation boundary; the attributed Builder passes.
- `./android/phone-audio-bridge/build.sh`: passed; BridgeUnitTests 85 checks; CaptureAttributionBuilderTests 56 checks across API 29–36; existing capture audit, cleanup, receive-only and Redmi native-format fixtures passed with both AudioRecord variants.
- `./android-standalone/test.sh`: passed, including full phone-control regressions, cloud call, gateway lifecycle, owned dial, pure-local egress and built APK manifest checks.
- The Standalone suite initially stopped at its pre-existing hardcoded candidate version 150 while both source manifests are 152. It now checks positive, matching version codes and matching names across the two APK flavors.
- No hardware is connected for affected-ROM verification. JVM boundaries validate attribution selection and failure behavior; they do not prove vendor HAL capture permissions or real call audio. On an affected unrooted phone, restart the Shizuku user service after installing the patched build and check PCM startup and sustained call audio. No caller ID, SMS contents or customer pairing credentials are used by these tests.
