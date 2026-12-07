# Native fragmentation provenance

The new `component/autopilotfragment` implementation is original Autopilot code,
licensed GPL-3.0-or-later. No Xray or Hiddify source files are vendored into the
compiled package. Their reviewed behavior is documented as interoperability
evidence; names and affiliation are not claimed. It intentionally supports normal
TCP write fragmentation only, with stricter bounded configuration and corrected
I/O/cancellation handling.

Reviewed sources:

- MetaCubeX/mihomo `v1.19.32`, commit
  `88dcbf7f1614a67c3b36b848ee3592dfa92ada36`, GPL-3.0. The overlay modifies its
  native adapter parser and VLESS adapter, preserving the upstream project license.
  <https://github.com/MetaCubeX/mihomo/tree/88dcbf7f1614a67c3b36b848ee3592dfa92ada36>
- oviron/libmihomo-android `v0.3.11`, commit
  `5acd6a9ebf7946e18c8f0feaf8302fedf4ebb17d`, GPL-3.0. The existing Android JNI
  wrapper embeds that upstream module; no wrapper API changes are required.
  <https://github.com/oviron/libmihomo-android/tree/5acd6a9ebf7946e18c8f0feaf8302fedf4ebb17d>
- XTLS/Xray-core commit `676eaf66f8f05d4d558ee7a74b4736623d3feeb9`, MPL-2.0:
  `transport/internet/finalmask/fragment/conn.go` establishes the per-Write normal
  packets behavior, range-list indexing, split cap and post-fragment delays.
  `common/crypto/crypto.go` establishes half-open random endpoints.
  <https://github.com/XTLS/Xray-core/blob/676eaf66f8f05d4d558ee7a74b4736623d3feeb9/transport/internet/finalmask/fragment/conn.go>
  <https://github.com/XTLS/Xray-core/blob/676eaf66f8f05d4d558ee7a74b4736623d3feeb9/common/crypto/crypto.go>
- hiddify/hiddify-sing-box commit `e4ec26bfb0fc0f2ff189612326e26070e8abe815`,
  GPL-3.0-or-later with its stated naming/association condition:
  `hiddify/finalmask/xray_conf.go`, `xray_range.go` and
  `common/dialer/h_finalmask.go` establish normalized settings and the need to
  avoid exposing upstream/unwrapping interfaces around the fragmentation layer.
  <https://github.com/hiddify/hiddify-sing-box/tree/e4ec26bfb0fc0f2ff189612326e26070e8abe815>

`source-provenance.json` records the source pins and inspected source-file hashes.
`COPYING` contains the GPLv3 license text from the pinned Mihomo source. Keep
license/source notices with distributed custom native artifacts and identify their
custom version as `autopilot-fragment`, not an unmodified upstream release.
