# OneVPN account and subscription protocol evidence

Autopilot can use OneVPN's ordinary account API to refresh the subscription directly, without
launching OneVPN or handing over the working proxy port. The existing local OneVPN configuration
remains an available source; account mode downloads and validates its own node pool.

On 2026-10-21, importing an existing signed-in account, fetching account details, decrypting a
fresh subscription, and refreshing again succeeded. An isolated mihomo tunnel using a downloaded
node passed Japan exit-country and Claude/ChatGPT/Gemini checks. The probe confirmed that the
active VPN and OneVPN's saved login remained unchanged. Fresh password sign-in and token rotation
are mapped from the binary and covered by synthetic fixtures; those two account-changing paths
were not exercised against the user's live account during this verification.

## Shipped source and analysis method

| Item | Observed value |
| --- | --- |
| Supplied distribution | `C:\Users\rayso\Downloads\OneVPN-1.4.4-windows-amd64` |
| PE product/file version | `1.4.4+2026062601` |
| PE company name | `com.follow` |
| Application snapshot | `data/app.so`, ELF64 x86-64, 11,928,496 bytes |
| Snapshot SHA-256 | `8e805df389e14dfdb544294f1e5a547804902f00ebbe704188bc291c84a2d493` |
| Dart runtime | `3.9.2` stable, Windows x64, no compressed pointers |
| Snapshot format hash | `97ff04a728735e6b6b098bdf983faaba` |
| Application namespace | `package:fl_clash/` |

The executable is a Flutter desktop runner; `OneVPNCore.exe` is a separate engine. Static
inventory reads only the named shipped distribution, never the installed user's credentials:

```powershell
python scripts/inspect-onevpn.py 'C:\Users\rayso\Downloads\OneVPN-1.4.4-windows-amd64' --out .data/onevpn-analysis
```

The inventory includes file hashes, selected public protocol strings, and a length-delimited
Dart image string reader. Plain `strings` output can append the next object's header byte to
an unterminated Dart string; endpoint spellings were confirmed from actual Dart objects.
String literals alone do not establish request or cryptographic contracts.

The [Windows/x64 Blutter fork](https://github.com/1903247335/blutter-windows) at commit
`6b69d5cf3055480f198c88ae92f000e9dbd704c5` was built locally against matching Dart 3.9.2
sources. Existing Visual Studio BuildTools and Windows SDK compiled it; CMake/Ninja, ICU and
Capstone stayed under `.data/onevpn-analysis/tools`. The tool deserializes snapshot objects and
disassembles instructions without invoking the Dart application entry point or run loop.
Neither the OneVPN application nor its helper/core executables were launched for extraction.

Local analysis outputs are excluded from the release:

- `inventory.json`, `dart-image-strings.json`, and `contract.json` contain static metadata.
- `blutter/pp.txt` contains the object pool; `blutter/asm/` contains annotated assembly.
- `blutter-build.log` records the matching tool build and successful snapshot dump.

The following references use paths relative to `.data/onevpn-analysis/blutter/`. Assembly
addresses are snapshot virtual addresses, not addresses of a currently running process.

## Account HTTP contract

The fixed API origin is **`https://api.101proxy.top`**. `ApiClient._internal` loads that literal
at address `0x5e4bc3` in `asm/fl_clash/common/api_client.dart:48`.

| Operation | Method and path | Request JSON / authentication | Success response |
| --- | --- | --- | --- |
| Sign in | `POST /api/auth/login` | `{email, password, appId:"windows_app"}`; no Bearer header | HTTP 200, top-level login fields |
| Refresh session | `POST /api/auth/refresh` | `{refreshToken}`; no Bearer header | HTTP 200, same login fields |
| Account details | `GET /api/user/client-info` | `Authorization: Bearer <accessToken>` | HTTP 200, account object |
| Subscription | `GET /api/user/subscription/encrypted` | Same Bearer header | HTTP 200, `{iv, data}` |
| Remote logout, mapped only | `POST /api/auth/logout` | `{refreshToken}` plus Bearer header | Original desktop client handles its response status |

Login map construction is explicit at `auth_service.dart:692` (`email`, address `0x862f12`),
line 696 (`password`), and lines 700–703 (`appId`, `windows_app`); the POST is at line 716.
Refresh construction is at `auth_service.dart:868` and the POST at line 884. These are JSON
objects, not URL-encoded forms: Dio's `ImplyContentTypeInterceptor` assigns `application/json`
to a map in `asm/dio/src/interceptors/imply_content_type.dart:136`, address `0xa93507`.

`TokenInterceptor._noAuthEndpoints` contains exactly login and refresh
(`asm/fl_clash/common/token_interceptor.dart:219`). Protected requests prepend the literal
`Bearer ` at line 122. There is no CAPTCHA, password hash, request signature, purchase field,
or device-proof branch in the recovered ordinary login function. The sign-in password is
sent over HTTPS and remains ephemeral in Autopilot.

The original `AppInfoInterceptor` adds descriptive headers `X-App-Version`, `X-App-Build`,
`X-Platform`, `X-OS-Version`, `X-Device-Model`, and
`User-Agent: OneVPN/<version> (<platform> <osVersion>)` (`app_info_interceptor.dart:254`).
The historical live account/subscription GETs succeeded with Bearer authentication,
without these `X-` headers, and with the former `Autopilot/OneVPN` user-agent.

The pending 0.5.8 Windows implementation uses a descriptive compatibility profile
measured from the supplied OneVPN 1.5.0 executable and matching Dart snapshot:
version `1.5.0`, build `2026110601`, platform `Windows`, and
`User-Agent: OneVPN/1.5.0 (Windows <native OS build>)`. The Windows OS build and
product name are read once and cached. The official Windows plugin's build-22000
threshold and `10` to `11` product-name replacement are preserved. Here
`X-Device-Model` is the OS product name; it is not a hostname, serial number or
hardware identifier. The profile and exact artifact hashes are pinned in
`src/main/onevpn-identity.js`.

The real API adapter's identified headers have been verified on a real undici
HTTP connection to an owned loopback fixture with synthetic account responses.
No live provider account was used for that identity check. See
`.data/v1vpn-058/OFFICIAL_ONEVPN_IDENTITY_EVIDENCE.md` and
`.data/v1vpn-058/WINDOWS_ONEVPN_WIRE_IDENTITY_RECEIPTS.md` for the static mapping,
actual observations and limits.

The separately supplied Android APK is version `1.5.4`, version code
`2026114701`, package `top.proxy101.onevpn`, SHA-256
`d1bc9932f9c89c0608406ed8774c1b42d2461fad2e78f77c48624a3d24dbbe2e`.
Its recovered login map sends `appId: android_app`, rather than Windows' value.
AppInfo uses version/build from package info, literal `Android`,
`Build.VERSION.RELEASE`, and `Build.MANUFACTURER + " " + Build.MODEL`.
The UA is `OneVPN/1.5.4 (Android <release>)`. Native DEX map assignments and
the recovered Dart field loads establish these sources; Windows metadata is
not used as evidence for Android. The supplied APK's subscription cipher still
uses the same 32-byte key, CBC mode, PKCS7 padding and Base64 IV/data wrapper.
The actual called ARM64 AES constructor and its object-pool entries were checked.
Identity matching does not require changing that cipher implementation.

These Android observations are recorded under
`.data/v1vpn-058/official-android-154/`, including the recovered artifact,
`app-info-mapping-proof.json`, `NATIVE_PLUGIN_MAPPING_RECEIPTS.md` and
`aes-constructor-arm64.txt`. The older Windows factory's 900-second expiry
fallback is not evidence of Android's factory behavior. Android's factory
typechecks optional `expiresIn` but does not retain it in the recovered model;
Autopilot's bounded session scheduling remains its own implementation.

Matching these descriptive fields does not establish identical TLS fingerprints,
complete equality with every official HTTP default, provider permission or
immunity from account suspension. Authentication, provider cooldowns and bounded
retry behavior remain unchanged. No external subscription-conversion service is
used by this integration.

### Session fields and renewal

`LoginResponse.fromJson`, address `0x8631e0`, parses the top-level response directly:

| Field | Dart model |
| --- | --- |
| `accessToken` | String |
| `refreshToken` | String |
| `deviceId` | String |
| `expiresIn` | Optional integer; absent/null defaults to 900 seconds |

Evidence is `asm/fl_clash/services/auth_service.dart:22`, line 44, line 66, and lines 87–107.
There is no nested `data` wrapper on this path. The provider saves every rotated session before
using it for further subscription work. The original app's 401 and 403 interceptors serialize
refresh and retry the protected request; they skip recursive refresh of authentication endpoints.

Autopilot uses a bounded `expiresIn` value and a valid JWT `exp` as scheduling hints, keeping
the earlier deadline for a newly returned session. Imported sessions use the JWT deadline
instead of trusting an old saved login time. JWT decoding does not verify a signature or grant
access: the server authenticates every protected request. The provider renews before a known
deadline and can refresh once after an authenticated endpoint reports HTTP 401.

Local Disconnect does not call remote logout. An imported session can still belong to the
installed OneVPN app, so revoking it would change that app's account state.

### Account schema and authoritative entitlement

The measured account response is:

```text
{status: string, message: string, token: string,
 user: {email: string, userName: string, expireTime: integer|null, isBanned: boolean},
 orders: array}
```

The Dart factory is `ClientInfoResponse.fromJson` at `0x689310` in
`asm/fl_clash/models/client_info.dart`. **`expireTime` is milliseconds since epoch.**
`UserInfoDetail.isUserExpired` at `0x686bd0` passes it to
`DateTime._validateMilliseconds` (`client_info.dart:190`); null is expired. Normal account
status requires both a future expiry and `isBanned=false`.

Autopilot accepts entitlement only from a valid HTTP 200 `status="success"` account response.
An expired, null-expiry, or banned account cannot download usable subscription nodes. A protected
HTTP 403 by itself remains a request failure; it may come from an intermediate service and is
not authoritative evidence to remove a working cached pool. HTTP 401 triggers session renewal
or sign-in, HTTP 429 carries a bounded retry deadline, and arbitrary upstream messages are
never forwarded to logs or the UI. The original login error handler gives HTTP 401 a fixed
invalid-credentials message (`auth_service.dart:334`); other original errors may read a message
field, which Autopilot deliberately replaces with fixed safe text.

## Encrypted subscription format

`ProfileExtension.update`, address `0x65abb8` in `asm/fl_clash/models/profile.dart`, performs
the normal authenticated GET, reads string fields `iv` and `data` (lines 739 and 761), then
calls `SubscriptionCrypto.decrypt(iv, data)` at line 799, address `0x65b0f2`.

The cipher is **AES-256-CBC with PKCS7 padding**. The key is a static application protocol
byte list; it is not derived from the account, token, password, device ID, timestamp, or IV:

```text
UTF-8 key: x9Kp2mNv7QwTr4Yb8FjHs6DcAeLg0UiZ
IV:        base64decode(response.iv), exactly 16 bytes
Cipher:    base64decode(response.data), nonempty complete AES blocks
Plaintext: UTF-8 decode after AES-CBC decryption and PKCS7 removal
```

Evidence:

- `pp.txt:13161`, `[pp+0x13ce0]`, is the exact 32-byte integer list.
- `asm/fl_clash/common/subscription_crypto.dart:25`, address `0x65c3fd`, loads that list;
  the following instructions copy it unchanged into a 32-byte `Key`.
- The IV is base64-decoded at line 53, address `0x65c478`; `decrypt64` is called at line 72,
  address `0x65c4c5`. `asm/encrypt/encrypt.dart:48` decodes the decrypted bytes as UTF-8.
- The AES constructor at `encrypt.dart:271`, address `0x65c75c`, chooses
  `AESMode@953e181`. The exact object maps to `CBC` in `pp.txt:13173`; the next constructor
  instruction at `encrypt.dart:272` selects `PKCS7`.

The decrypted payload is ordinary Clash YAML. The original app writes its UTF-8 bytes as the
profile. Autopilot parses YAML with unique keys and bounded alias expansion, imports only the
`proxies` list through the existing node validator, and rejects empty/oversized/malformed pools.
Provider DNS, routes, controller settings and other top-level configuration do not become the
desktop runtime configuration. Autopilot generates its own mihomo configuration and applies its
normal latency, country and service checks before selecting a node.

## Persistence and verification

The installed app's login preferences live under
`%APPDATA%\com.follow\clash\shared_preferences.json`, separately from the engine's
`%APPDATA%\OneVPN\config.json`. The optional importer reads only the validated account fields
it needs and never changes those preferences. Autopilot saves its own session/cache through
Windows `safeStorage`, bound to the Windows account and Electron app profile; copying the
encrypted cache alone is not a portable sign-in backup. Passwords are never stored.

Run the fixture pipeline independently:

```powershell
npx vitest run test/onevpn-api.test.js
```

The suite supplies fake fetch responses and synthetic account/node credentials only. It covers
the exact JSON/auth contract, account expiry in milliseconds, independently encrypted YAML,
malformed cipher/UTF-8/YAML and alias bounds, response limits, cancellation, proxy fallback,
and sanitized failures. It does not read the user's login or send a provider request.

Redacted runtime evidence is in `.data/onevpn-live-probe.log`: direct account import, subscription
refresh, real isolated traffic and AI checks, then unchanged VPN/saved-login guards. The actual
renderer probe also covers account import/login credential clearing without network access.
Runnable release evidence is collected in [the release receipts](../AUTOPILOT_V2_RECEIPTS.md).
Live fresh-password authentication, token rotation, and longer-running renewal remain distinct
from the completed imported-session subscription/tunnel verification.
