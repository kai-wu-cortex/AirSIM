# Hotspot discovery and listener recovery

On realme GT5 Pro (RMX3888, Android 14 / realme UI 5), the Wi-Fi client uses
`wlan0` while tethering uses `wlan2`. Keeping the iPhone on the Android hotspot
and changing the Android upstream Wi-Fi exposed two independent problems:
incomplete control/PCM listeners, and Android NSD not publishing on the tethering
interface. Fresh pairing also needs interface-bound discovery.

This change retains valid listener objects, promotes an existing secondary
listener without closing its sockets, and publishes gateway and expiring pairing
services using interface-bound JmDNS alongside Android NSD. Addresses are limited
to the existing private WLAN/AP policy; authentication, pairing encryption and
replay checks are unchanged. Pairing TXT contains public session material only,
never the six-digit code, private key or shared credentials. Publishers are closed
on interface removal or service shutdown; creation failures are rate limited.

The advertised host preference targets an iPhone connected to the Android
hotspot. The single-host TXT format still needs broader same-Wi-Fi, VPN and OEM
coverage. IPv6 and long-running iOS background recovery are not established.

Dependencies: JmDNS 3.5.10 (Apache-2.0) and SLF4J API 2.0.7 (MIT), fetched with
pinned SHA-256 by `mdns-dependencies.sh`. License texts are packaged in APK assets.

## Evidence and correction to issue #59

Issue #59 described the first local listener-only fix and one successful test.
That success was temporary; it must not be read as a durable resolution. Subsequent
investigation found missing hotspot DNS-SD and a separate fresh-pairing discovery
gap. This PR includes the fourth local fix, based on official Android build 143
(`add134b6c93e9e5d30bbea829481a71297672a8f`), ported onto current `develop`.
It does not import the other cumulative changes from PR #47.

After another extensive user-requested debloat and reboot, the user cleared the
Android app data, forgot the device on iPhone, paired afresh and reported normal
operation. Android-side monitoring recorded 87 network snapshots over about
7.5 minutes, Wi-Fi client removal and different upstream IPv4 addresses,
10 network recovery events and 56 forwarded health requests. No authentication
failure event was captured. Socket-close/reset/broken-pipe events did occur;
this was not an error-free trace. The hotspot address itself remained unchanged.

The user had also reported failures after removing carrier/OLC packages, but
there is no controlled evidence that those removals caused the original bug.
Do not require restoring telemetry components or describe removal as irreversible.
This test validates the local fourth-fix build in the observed topology, not an
official-143 comparison, continuous call audio, hotspot address reassignment,
all removed components, or permanent recovery.

The listener-plan suite contains 28 checks. Earlier full Android regression on
the local 143-based source passed only after excluding the Windows symlink test
`IsolationRecoveryJournalTests`; the unmodified full suite is not claimed passing.
No raw device logs, pairing material, APKs or signing keys are included here.

