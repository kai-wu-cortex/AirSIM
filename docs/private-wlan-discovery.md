# Private Wi-Fi and hotspot discovery

The Android source build 0.9.12 (161) includes these changes. The published
v0.9.12 APK is build 160. For Bluetooth-assisted setup on the same network,
see [VoWLAN 靠近配对](nearby-pairing.md).

Android keeps listener ownership in VoWLANGatewaySet
and reads bound ports from DirectGatewayRoutes. It publishes a separate interface-bound JmDNS service for
each live local gateway, with its actual host/ports and an address-specific
service name. Unchanged publishers stay active until the network changes.
Stale routes are removed and failed addresses retry independently.
System NSD prefers the upstream Wi-Fi address and the
hotspot has its own bound publisher. Pairing discovery uses live private
interfaces only during its existing expiring window.

Both manifests declare CHANGE_WIFI_MULTICAST_STATE. DiscoveryMulticastLease
holds a non-reference-counted Wi-Fi multicast lock while discovery is active,
releases on stop/no routes, and rate limits acquisition failures. This enables
receiving multicast discovery queries on networks that allow client traffic.
See https://developer.android.com/reference/android/net/wifi/WifiManager.MulticastLock.

Authentication, keys, replay checks, pairing encryption and control/PCM protocols
are unchanged. Only existing public pairing material is published. No pairing
code, private key or shared credential is advertised. JmDNS/SLF4J dependencies
have pinned SHA-256 and packaged license texts.

## First pairing and troubleshooting

Open a fresh pairing window on Android. On iPhone, use automatic discovery
on the same Wi-Fi or join the Android hotspot. The iPhone groups compatible
announcements by session and expires cached entries. An empty scan lasts
six seconds. After a timeout or browser failure the iPhone offers manual
IP entry and retries after one second, up to three scans in all. A rescan
starts a new sequence. Manual pairing still requires the Android pairing
port and one-time code.

1. Check Android for `pairing_advertisement_registered` (system NSD) and
   `pairing_interface_discovery_started` (JmDNS). Failure events identify the
   provider or interface and reason. Successful registration only establishes
   that Android published the service.
2. Compare iPhone pairing trace counts for received and usable results.
   Check Local Network access and Wi-Fi client isolation if nothing arrives.
   A successful manual pairing isolates the failure to discovery for that path.
3. Look for `pairing_authenticated` and `pairing_saved` with the selected
   method. Subsequent VoWLAN advertisements describe live gateway ports.
   Pairing success does not establish that the audio bridge started.

## PCM owner after a Shizuku restart

Service revision 17 retains a reference to the Shizuku server Binder.
On server death the old service waits until both the Android audio mode and
the PCM session are idle for at least 400 ms before restoring audio and
releasing ownership. A replacement waits up to two seconds for the lock.
If an older build already left a service behind, end any call and restart
the Android device once if ownership remains blocked. An address-in-use
error alone cannot identify which socket was occupied.

## Correction to #59

The listener-only first fix succeeded once, then failed again. That early report
is not a durable resolution. Subsequent tests identified missing discovery,
fresh pairing discovery, hotspot-only address preference and multicast setup.
This revision replaces the hotspot-only behavior originally proposed in #60.
It does not import unrelated changes from #47. Carrier/OLC removal is an
unproven trigger, not an established cause or irreversible fault.

## Build 160 integration tests for PR #60

These historical checks used development builds from the PR. They do not
describe the contents of the published v0.9.12 APK.

- 22 listener planning checks, 27 discovery checks with a fake JmDNS boundary
  and 13 multicast lease checks passed. The upstream gateway reconciliation
  and network recovery suites also passed.
- On realme GT5 Pro (Android 14), an on-device mDNS query on each of wlan0
  and wlan2 returned the current local address and both live ports while
  upstream Wi-Fi and the hotspot were enabled together. This checks local
  publication, not reception from another client on an isolated network.
- A separate Wi-Fi VoWLAN call with the combined #60 and #62 test APK carried
  duplex audio for about 62 seconds. A PCM connection was rejected before the
  successful session. No handover during that call was tested.
- DirectPCMIntegrationTests failed once on Windows at the initial-handshake
  retry. Four subsequent Windows and three WSL runs passed unchanged. No
  causal link between the synthetic failure and the device event is known.

## Previous build 156 verification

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
