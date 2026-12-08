# Autopilot for Android

Native Android client for Autopilot. Requires Android 8.0 or later; includes ARM64, ARMv7 and x86_64. Windows and Android share the same runtime product contract and release number from 0.4.0.

Version 0.5.8 adds V1VPN subscription import alongside OneVPN.
Paste the private HTTPS subscription URL from the V1VPN dashboard; Octohide
continues to use its own account. URLs and cached nodes are encrypted with
Android Keystore. The native fragmentation implementation, exact binary pins
and corresponding source are described under [native](native/README.md).
The 0.5.9 source adds six native destinations, a bounded two-minute graph of
actual telemetry and saved-website route inspection through a separate,
rule-aware loopback listener. The inspector verifies a fresh trusted TLS
connection and exact native connection identity; it does not infer the route
from a saved rule or test another app's Android TUN path. Changes to rules,
selection or the engine invalidate an old displayed verdict.

The Protection destination reports the observed VPN interface, native TUN and
configured app scope. It opens Android's own VPN settings; it does not pretend
to implement Windows Firewall, inbound auditing, threat filtering or app
quarantine. Those controls and Windows' production whole-device TUN remain
unfinished counterparts. Hosted/physical runtime acceptance of new source is
recorded separately; compilation alone is not a completed release.

OneVPN's descriptive request identity is checked against the supplied official
Android 1.5.4 APK, independently of the Windows client. Its Android application
identifier and version/build are retained in a pinned compatibility profile;
the identified OS release and manufacturer/model fields come from the device.
Only those metadata inputs are needed. Matching request fields does not establish
provider permission or immunity from account suspension. No external
subscription-conversion service receives account access or subscription links.
Version 0.5.8 also corrects Android's password/subscription input masking order.

Version 0.4.0 unifies health freshness/scoring, failure confirmation, replacement checks, cooldowns and explicit re-test behavior with Windows. It adds Pause Auto, editable required services and selection settings, global mode, direct/proxy website lists, app bypass/include-only, provider subscription/refresh details, imported-source removal, an Events viewer, shared diagnostics and portable preferences. Preferences transfer behavior only, without accounts or OS application lists. Both versions bundle the same pinned regional database.

App routing uses Android's VpnService: excluded applications never enter the VPN, so website rules cannot recapture them. App-list changes are saved for the next VPN start and show a pending-restart notice. Website/global-mode changes apply to the running core. Android still owns VPN permission and APK installation confirmation; Windows uses its system proxy and installer.

Version 0.1.8 adds independent active-node HTTPS monitoring while discovery is busy. It confirms repeated failures across fixed Google, OpenAI and Anthropic destinations, freshly verifies replacements, and applies a separate cooldown to failed application paths. A repeated single-service failure permits switching only when a fresh alternative fixes it. A Google test outage alone no longer defines a node as down. An already-selected route with recent working HTTPS evidence remains available during an isolated service outage while Autopilot checks alternatives. The status shows confirmation, recovery and overdue checks; diagnostics include fixed watchdog codes and timestamps.

These checks verify the node's outbound path through an explicit local proxy. Other apps use a separate Android TUN path; the native separate-UID runtime probe remains the verification gate for that path. No health check inspects users' request bodies or saves browsing destinations.

Version 0.1.7 gives disabled buttons a grey background and grey text. Enabled primary actions remain blue and secondary actions use a pale blue background. This makes unavailable Download/Install controls visibly different from actions the user can take.

Version 0.1.6 routes update requests through the active verified VPN node. Without a running Autopilot VPN it connects directly. A running VPN without a verified node reports that the update route is unavailable. Update checks show progress and specific errors; a verified downloaded APK is kept ready instead of being locked behind automatic network checks. Verification evidence is recorded in [ANDROID_016_RECEIPTS.md](ANDROID_016_RECEIPTS.md).

Version 0.1.5 shows the actual connection stage and completed node checks during startup. An active node stays visible during background tests, and idle Auto/Pinned detail returns after the checks finish. "Ready to connect" is reserved for a stopped connection with cached nodes. The real Android Activity rendering probe is documented in [ANDROID_015_RECEIPTS.md](ANDROID_015_RECEIPTS.md).

Version 0.1.4 replaces the Android tunnel's mixed TCP handling with the userspace gVisor stack. The mixed stack's kernel TCP forwarder conflicted with Autopilot's own UID being excluded from the VPN: node checks passed while other apps' TCP connections timed out. The failing separate-UID test and the same test's restored IPv4/IPv6 traffic are recorded in [the investigation receipt](ANDROID_014_RECEIPTS.md).

Android's DNS bootstrap, encrypted resolvers, fake-IP filters and IPv4 resolution policy now match the desktop app. The previous Android configuration used different resolvers, including a single Cloudflare resolver for every VPN server hostname. Node checks distinguish untested nodes from failures and copied diagnostics include safe DNS/network observations. Old core failures are labelled historical after a successful start. See [the DNS comparison](ANDROID_DNS_PARITY_RECEIPTS.md), [health diagnostics](ANDROID_HEALTH_DIAGNOSTICS_RECEIPTS.md), and [device tunnel probe](ANDROID_TUN_RUNTIME_RECEIPTS.md) for verification boundaries.

Version 0.1.2 fixes the native configuration rejection reproduced after the first HyperOS 3 / Android 16 phone installation. Android's JSON serializer escaped forward slashes as `\/`; the embedded core reads the profile as YAML and rejected those escapes, including in the empty baseline before any provider node was loaded. The production writer now removes only optional slash escapes while preserving the values of passwords, paths and other strings.

The actual Android native library now accepts the production empty baseline and reports the `AUTOPILOT` selector as `REJECT` on a hosted Android 15 / API 35 x86_64 emulator. [The hosted runtime receipt](ANDROID_HOSTED_RUNTIME_RECEIPTS.md) records the failure, fix, source commit, JUnit report and logcat. This verifies JNI configuration loading; phone VPN traffic, TUN routing and provider connections still need device verification. The release build evidence is in [ANDROID_012_RECEIPTS.md](ANDROID_012_RECEIPTS.md), earlier host parser evidence is in [ANDROID_CONFIG_FIX_RECEIPTS.md](ANDROID_CONFIG_FIX_RECEIPTS.md), and the first build's evidence remains in [ANDROID_RECEIPTS.md](ANDROID_RECEIPTS.md).

## Features

- Device-wide VPN through Android `VpnService`, with a persistent disconnect notification.
- Custom Mihomo `v1.19.32-autopilot-fragment.1` through the pinned libmihomo-android v0.3.11 bridge, with VLESS TCP Write fragmentation, Hysteria2, WireGuard and other supported outbounds.
- V1VPN subscription import, OneVPN and paid Octohide sign-in, encrypted access, direct node refresh and local configuration import.
- Ordered, freely editable country preferences; automatic health, service, latency and stability selection; switch once or explicitly pin.
- Per-app bypass, applied on the next VPN start.
- Local diagnostics that exclude account passwords, sessions, configuration keys and response bodies.
- In-app update checks, verified downloads and Android package installation for signed release builds.
- Version 0.1.3 adds parallel update downloads, saved transfer progress, pause/resume controls and live speed/progress.

## Build on Windows

Use JDK 17, Gradle 8.13 and the Android SDK with platform 35 and build-tools 35. Set `JAVA_HOME` and `ANDROID_HOME`; put Gradle on PATH. The project's isolated provisioning uses `.data/android-tools/env.ps1` when present.

```powershell
powershell -ExecutionPolicy Bypass -File android/tools/build.ps1
```

This verifies the custom native AAR's identity, capability, size and SHA-256 against `native/artifact-manifest.json`, runs unit tests and Android lint, builds a locally signed release, and copies it to `dist/android/Autopilot-Android-<version>.apk`. The version comes from `app/build.gradle`. When absent, the exact custom AAR is downloaded from this app version's Autopilot GitHub release; it must match the canonical manifest. There is no upstream AAR fallback. Before publication, the hosted runtime workflow consumes the same verified artifact from its successful native build run. `-Configuration Debug` builds a separate preview package. Android/Gradle caches can stay on D:.

The release signing key is created once in `.data/android-signing/`. Its password is encrypted for the current Windows account using DPAPI. Keep that directory backed up securely to sign future updates. Neither the key nor its password belongs in a source archive.

## Install and use

1. On the phone, open the [latest release](https://github.com/gohrayson/autopilot-android/releases/latest), download its `Autopilot-Android-<version>.apk` asset and open it. Allow the browser or file manager to install this app if Android asks. No PC transfer is required.
2. Open Autopilot and add the V1VPN subscription URL or sign in to OneVPN/Octohide. Alternatively use **More → Import configuration** for a local Clash JSON/YAML or WireGuard export.
3. Choose **Edit priority order** to add and reorder preferred countries. An empty list chooses the fastest healthy node anywhere.
4. Tap **Start VPN** and accept Android's VPN permission. Allow notifications so the disconnect control remains visible.
5. A node tap switches once while leaving automation enabled. Hold a node to pin it; **Resume Auto** releases it.

Install the signed release over the existing app to retain accounts and country priorities. The update must use the same signing certificate; do not uninstall first. When startup fails, use **⋯ → Diagnostics → Copy**. Diagnostics identify the configuration stage, a fixed rejection category, and the affected protocol/index when supplied by the core; credentials and raw provider configurations are excluded.

For HyperOS background operation, open Autopilot's Android app settings and set battery usage to **No restrictions** if HyperOS stops the VPN when the screen is off. Availability and wording vary by HyperOS build. Android's system VPN settings also support Always-on VPN and blocking connections without VPN; those settings remain the device owner's choice.

## App updates

Version 0.1.2 includes an **Updates** panel on the main screen and in the **⋯** menu. It uses the free public GitHub release feed at [`latest.json`](https://github.com/gohrayson/autopilot-android/releases/latest/download/latest.json) by default; no update server setup or GitHub sign-in is needed. A custom public HTTPS feed can be configured through **Update server**.

Automatic checks, Wi-Fi downloads and automatic installation are enabled by default. Checks run on app launch, every 15 minutes while the app is open, and about every six hours in the background; Android may delay background work. Automatic checks wait while a verified update is ready to install. **Check now** explicitly checks again. Automatic download requires the active network to be validated, unmetered Wi-Fi. If another VPN hides that transport, use **Download update** manually.

From version 0.1.3, APKs of at least 4 MiB use up to four parallel range connections when the server supports them. **Updates** shows the downloaded amount, speed, remaining time and active connections. **Pause download** keeps saved parts and stays paused across app restarts and automatic checks; **Resume download** continues missing ranges. Transient failures receive bounded retries. Servers without range support use a single connection, and changing range support safely restarts that transfer. Connection parallelism can improve a limited single connection; total network or server limits still apply.

An older installed version uses its existing download engine to obtain the current release. The accelerated engine is available from 0.1.3 onward. Existing installations can receive releases through **Updates → Check now** without transferring an APK from a PC.

Before installation, the app verifies the APK size and SHA-256, package identity, newer version, Android compatibility and the same signing certificate as the installed app. Open **Updates → Allow installation from Autopilot** once to grant Android's installation permission. On Android 12 / API 31 or later, automatic installation is attempted only while Autopilot's VPN is stopped and no connection is requested. Android or HyperOS may still ask for confirmation. On older Android versions, tap **Install update**. Installing restarts Autopilot; reopen it to reconnect. The app keeps accounts and preferences, and automatic installation does not stop a running VPN.

These update rules describe the implemented source behavior. Installation through Android's package installer has not yet been verified on the phone. Preview/debug builds use a separate package and do not accept the release update feed.

## Integration boundaries

Configure provider access on each device; Windows encrypted credentials are not transferable. The provider remains authoritative for credentials, subscription and request limits. All three integrations remain independent. Octohide uses its paid WireGuard export path, retains a small stable pool and respects persisted provider cooldowns. No Android integrity or account verification is bypassed.

Automatic selection requires fresh connection measurements and availability signals for the required services selected in Settings (Claude, ChatGPT and Gemini by default). A Cloudflare challenge is usable with a score penalty. Unknown or blocked signals cannot qualify a new node. While connected, a higher preferred healthy country takes priority; healthy upgrades within a tier require dwell and measurable improvement. Node identities include the complete outbound configuration, so rotated keys invalidate previous health.

Android owns the TUN routes. Both IPv4 and IPv6 are routed into the VPN; native outbound sockets are protected, and the app's own provider/control sockets are excluded to avoid a routing loop. Bootstrap DNS uses protected encrypted DNS so an initially rejected selector cannot deadlock its own health checks. The selector starts at REJECT until a node qualifies.

During a provider profile change, Java retains the VPN interface while the native reader reloads. Traffic pauses until native configuration succeeds. A rejected configuration can only attach a separately verified empty REJECT profile; it cannot expose the native library's default DIRECT fallback. Stop releases both the native reader and retained interface. A profile change can interrupt existing Android connections; ordinary healthy node upgrades keep the interface in place.

## Native dependency and source

The active custom artifact is `libmihomo-android-v0.3.11-autopilot-fragment.1.aar`, SHA-256 `0d103421797fcb9fd7135f76e22ba40b48dd73de8136bbb37acb35d2a1946c46`, size `46626704` bytes. [The canonical artifact manifest](native/artifact-manifest.json) pins this AAR, the corresponding Windows core and the complete corresponding-source archive to custom version `v1.19.32-autopilot-fragment.1`, upstream Mihomo commit `88dcbf7f1614a67c3b36b848ee3592dfa92ada36` and wrapper commit `5acd6a9ebf7946e18c8f0feaf8302fedf4ebb17d`.

The AAR replaces only the three ABI slices of Go `libclash.so` with the compiled patched core. Its unchanged Kotlin classes, JNI bridges and other members come byte for byte from the exact [libmihomo-android v0.3.11 base](https://github.com/oviron/libmihomo-android/releases/tag/v0.3.11): SHA-256 `01bc41748840c8200bbaf08c044ba8704e35303a3179b75a3cce8517c8944251`, size `46903079` bytes. The base is authenticated before composition; this method does not claim the Kotlin/JNI bridge was rebuilt. The custom option splits selected TCP Write calls before TLS, preserving stream bytes and certificate verification. It does not rewrite TLS records or guarantee network packet boundaries.

[Native build and composition instructions](native/README.md), [provenance](native/PROVENANCE.md) and the pinned `native/autopilot-fragment.1-corresponding-source.tar.gz` accompany the source. The archive contains the complete pinned Android wrapper and patched Mihomo source. Actual Android JNI, UI and separate-UID TUN checks remain required for release verification.

Its exact API is verified from source: initialization uses `home-dir`, profile path is `<home>/config.yaml`, action payload objects are JSON strings, and the wrapper does not start a REST controller. The native libraries require extraction, which is enabled explicitly. The ARM64 and x86_64 libraries have 16 KB ELF alignment; the legacy ARMv7 slice uses 4 KB alignment for 32-bit devices. The release verifier checks load segments, RELRO, ZIP alignment and the APK signature, following [Android's native compatibility guidance](https://developer.android.com/guide/practices/page-sizes).

Mihomo and the native bridge are GPL-3.0. The license is included as `COPYING` and in the app. The Android source and build instructions accompany the APK. Kotlin and SnakeYAML use Apache-2.0; JUnit is a test-only EPL-1.0 dependency. See `THIRD_PARTY_NOTICES.md`.
