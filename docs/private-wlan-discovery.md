# Private Wi-Fi and hotspot discovery

Ported to Android 0.9.10 (build 156) from the 0.9.9 (build 150) fix.
Retain private WLAN/AP listeners and
promote existing sockets. Publish a separate interface-bound JmDNS service for
each live local gateway, with its actual host/ports and an address-specific
service name. Keep unchanged publishers; remove stale routes and retry failed
addresses independently. System NSD prefers the upstream Wi-Fi address; the
hotspot has its own bound publisher. Pairing discovery uses live private
interfaces only during its existing expiring window.

Both manifests declare CHANGE_WIFI_MULTICAST_STATE. DiscoveryMulticastLease
holds a non-reference-counted Wi-Fi multicast lock while discovery is active,
releases on stop/no routes, and rate limits acquisition failures. This enables
receiving multicast discovery queries; it does not bypass network isolation.
See https://developer.android.com/reference/android/net/wifi/WifiManager.MulticastLock.

Authentication, keys, replay checks, pairing encryption and control/PCM protocols
are unchanged. Only existing public pairing material is published. No pairing
code, private key or shared credential is advertised. JmDNS/SLF4J dependencies
have pinned SHA-256 and packaged license texts. No iPhone changes are included.

## Correction to #59

The listener-only first fix succeeded once, then failed again. That early report
is not a durable resolution. Subsequent tests identified missing discovery,
fresh pairing discovery, hotspot-only address preference and multicast setup.
This revision replaces the hotspot-only behavior originally proposed in #60.
It does not import unrelated changes from #47. Carrier/OLC removal is an
unproven trigger, not an established cause or irreversible fault.

## Build 156 verification

This port retains the upstream pairing registration proof, Standalone audio
bridge readiness check and call-scoped PCM recovery. It also keeps all tests
added by 0.9.10 in the main test script.

- 28 listener checks, 33 discovery checks and 13 multicast lease checks passed.
  The new cases replace the upstream IPv4 address while keeping the hotspot,
  exercise different control and PCM ports and check the audio and dialer gates.
- On Windows the phone control regression was run in sections. The original
  journal and diagnostic export tests passed separately with permission to
  create symbolic links. The MMS test used relative source paths for javac.
- The direct PCM test failed once at handshake retry, then passed 23 repeats
  without any code change. The cause has not been isolated. Call-scoped PCM,
  early media and Watch relay integration tests also passed.
- Build 156 has not yet been tested on the phones. The observations below
  belong to build 150 only.

## Previous build 150 verification

- Local third-fix APK built, signed and tested as a data-preserving update;
  local package renaming, signing keys, APKs and raw logs are excluded from PR.
- Listener policy: 28 checks. Publisher lifecycle with a fake JmDNS boundary:
  20 checks. Multicast lease lifecycle, denial and retry: 13 checks. All passed.
- Original 0.9.9 regression stopped at Windows symlink privilege enforcement.
  Remaining checks passed via a continuation script. The original blocked
  IsolationRecoveryJournalTests then passed separately in a temporary admin
  process (22 checks). No global Windows changes; no claim of a single full
  uninterrupted regression invocation.
- Realme GT5 Pro RMX3888 / Android14 UI5 and iPhone0.9.9(215): user confirmed
  broadband same-Wi-Fi, both phones on Huawei P40 Pro hotspot, and iPhone on
  Android's own hotspot all online with automatic recovery between networks.
- Before the third fix, Safari reached Android on the Huawei hotspot, while
  iPhone logs showed only stale endpoint probes. After multicast setup was
  added, Android reported a held lock and authenticated requests resumed
  without re-pairing. The update also restarted the app: this is not isolated
  A/B proof that the lock was the sole cause.
- Final retest: 69 snapshots, established control connections on all three
  addresses, 99 forwarded health requests, no captured authentication failure
  events or gateway lifecycle failures. Socket resets/broken pipes occurred.
  Android recorded user-requested clear-data/restart during the retest;
  connections recovered afterward, and the user confirmed all three modes.

No claim of seamless active-call handover, sustained duplex audio, long
background stability, IPv6, all OEM/VPN combinations or hotspot address
reassignment. Networks must permit client-to-client access and discovery.
