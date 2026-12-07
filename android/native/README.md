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

Hosted verification commands (native compilation and Android emulator execution
run on disposable hosted runners, not the user's active PC):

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

The shared native build completed in [run 47842805128](https://github.com/gohrayson/autopilot-android/actions/runs/47842805128).
The canonical `artifact-manifest.json` records the verified Windows binary,
composed Android AAR and complete corresponding-source archive. The hosted
Android JNI/UI/separate-UID tunnel baseline passed in
[run 47851463197](https://github.com/gohrayson/autopilot-android/actions/runs/47851463197).
That baseline used synthetic account and network fixtures; it is not a claim
that every paid provider route or physical phone has been verified. App-level
identity changes require their own final build and runtime receipts.

The Android wrapper remains pinned independently to libmihomo-android
`5acd6a9ebf7946e18c8f0feaf8302fedf4ebb17d` (`v0.3.11`). Its Go module can use the
patched upstream checkout through a local `replace`; bridge ABI and Kotlin/JNI
signatures remain unchanged. Build orchestration and artifact signing are owned
by the main pipeline, outside this overlay.

## Android AAR composition

The custom AAR contains newly compiled Go `libclash.so` for `arm64-v8a`,
`armeabi-v7a` and `x86_64`. It reuses `classes.jar`, the three
`libmihomo-jni.so` bridges and every other member from the exact upstream
`v0.3.11` AAR. Kotlin classes and the C/JNI bridge are **not rebuilt** by this
composition step. The fragmentation change affects the Go core; it does not
change the wrapper's JNI methods or its Go export contract. The hosted build
must still check the compiled core's required exports, and the Android runtime
workflow must still exercise the actual JNI, configuration, UI and TUN paths.
Byte identity of the reused bridge establishes its origin; runtime probes
establish that the newly composed package works with it.

`mihomo-patch.json` records the runtime base pin at `wrapper.baseAar`:

- URL: <https://github.com/oviron/libmihomo-android/releases/download/v0.3.11/libmihomo-android-v0.3.11.aar>
- SHA-256: `01bc41748840c8200bbaf08c044ba8704e35303a3179b75a3cce8517c8944251`
- Size: `46903079` bytes.

After building and checking the patched Go cores, compose the AAR with:

```sh
python3 android/native/package-aar.py /path/to/verified-base.aar \
  /path/to/android-wrapper/src/main/jniLibs /path/to/custom.aar \
  > /path/to/aar-composition-receipt.json
```

The script authenticates the base's raw size and SHA-256 before opening its ZIP
directory. It requires the exact base entry inventory and exactly the three
expected native input files. Each replacement must be a regular, bounded-size,
little-endian shared ELF with the matching ARM, AArch64 or AMD64 class/machine.
It streams members into sorted ZIP order with a fixed 1980 timestamp, normalized
permissions and DEFLATE level 9. Identical inputs produce identical bytes with
the same Python/zlib encoder. It verifies every resulting member against the
verified base or the compiled replacement hash, rechecks the base pin, and then
atomically promotes the temporary file. Failures retain any previous output and
remove the temporary file. Output cannot overwrite the input AAR or live inside
the native input tree.

The JSON receipt includes the base pin, hashes and sizes of every unchanged and
replaced member, explicit classes/bridge confirmations, and the final AAR hash
and size. The corresponding-source distribution retains the complete pinned
Android wrapper and patched Mihomo trees. Reusing verified bridge bytes does
not remove the obligation to distribute their corresponding source.

Dependency-free packaging tests never load native code:

```sh
python3 -B -m unittest discover -s android/native -p test_package_aar.py -v
```

The real-base positive test uses the local pinned upstream AAR and synthetic ELF
replacement fixtures; it verifies composition and member integrity, not native
execution. Set `AUTOPILOT_PINNED_BASE_AAR` if the base is elsewhere. Without an
available base, that positive case is explicitly skipped. Actual newly compiled
core/bridge interoperability remains a hosted Android runtime requirement.

Source provenance and license notices are in `PROVENANCE.md`,
`source-provenance.json`, and `COPYING`. Validation is pending hosted execution;
the presence of tests is not a passing result.
