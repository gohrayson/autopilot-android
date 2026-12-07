# Autopilot native TCP fragmentation overlay

This is the shared source overlay for Windows Mihomo and the Android libmihomo
bridge. Custom version: `v1.19.32-autopilot-fragment.1`. It targets exactly
MetaCubeX/mihomo commit `88dcbf7f1614a67c3b36b848ee3592dfa92ada36` (`v1.19.32`).
It does not replace TLS or change certificate verification.

Apply to a clean upstream checkout or commit archive:

```sh
node android/native/apply-mihomo-patch.cjs /path/to/mihomo
```

The manifest pins the complete SHA-256 preimages for `go.mod`,
`adapter/parser.go`, and `adapter/outbound/vless.go`; changes use exact line
hunks and expected output digests. All inputs and output collisions are checked
before writing. A git checkout additionally must have the pinned HEAD. A second
application rejects the already patched source. The script launches no processes.

The native key is `tcp-fragment-opts` on VLESS only:

```json
{"packets":[1,3],"lengths":[[100,200]],"delays":[[0,0]],"max-split":[0,0]}
```

The object requires exactly those four keys. Packet bounds are inclusive and
limited to 1–64. Length ranges are 1–65535 bytes, delay ranges 0–1000 ms, and
max-split 0–4096. Length/delay lists require 1–64 pairs. Pair endpoints must be
ordered integers. A null, unknown key, wrong type, fractional/out-of-bounds
number, unsupported outbound type, or non-TCP/WS VLESS network is rejected during
native parsing. Empty/default network means TCP. `tlshello` is unsupported.

Normal packets semantics follow the reviewed source: selected logical `Write`
calls are split; range sampling is half-open when endpoints differ and fixed when
equal; the segment index restarts for each logical Write and clamps to the last
length/delay pair. Zero max-split means unlimited. Delay occurs after each
successful fragment, including the final fragment; zero delay allocates no timer.
This controls application write boundaries, not guaranteed TCP packet boundaries.

The wrapper is installed before TLS in `Vless.StreamConnContext`, so both WS/TLS
and TCP/TLS handshakes pass through it. It serializes writes, preserves consumed
byte counts across short writes/errors, rejects zero progress, and wakes delayed
writes on Close, cancellation, or a changed/expired write deadline. Setup context
cancellation is detached on StreamConnContext return, matching the lifetime of a
normal dial/handshake; later writes still honor Close and write deadlines.
The wrapper exposes only `net.Conn`, with no unwrap, raw-socket, ReaderFrom,
WriterTo, or syscall fast paths that could bypass Write.

Hosted verification commands (not run locally while builds are paused):

```sh
# Dependency-free package tests, from this directory.
go test -race ./mihomo-overlay/component/autopilotfragment

# After applying the overlay, from the pinned Mihomo checkout.
go test -race -tags with_gvisor ./component/autopilotfragment
go test -race -tags with_gvisor ./adapter/outbound -run '^TestAutopilot'

# Node applier positive/adversarial checks; source may already be patched.
AUTOPILOT_MIHOMO_SOURCE=/path/to/mihomo node --test android/native/apply-mihomo-patch.test.cjs
```

The upstream adapter fixture exercises `adapter.ParseProxy` → VLESS constructor
→ actual native WS/TCP TLS ClientHello. A memory connection records raw Write
calls and returns EOF, proving the option is active without contacting any host.
The standalone tests also use a loopback TCP peer to verify exact stream bytes.
They assert byte preservation and Write boundaries, never network packet shapes.

The Android wrapper remains pinned independently to libmihomo-android
`5acd6a9ebf7946e18c8f0feaf8302fedf4ebb17d` (`v0.3.11`). Its Go module can use the
patched upstream checkout through a local `replace`; bridge ABI and Kotlin/JNI
signatures remain unchanged. Build orchestration and artifact signing are owned
by the main pipeline, outside this overlay.

Source provenance and license notices are in `PROVENANCE.md`,
`source-provenance.json`, and `COPYING`. Validation is pending hosted execution;
the presence of tests is not a passing result.
