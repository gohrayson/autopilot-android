# Disposable production-service acceptance

This is source preparation for a manually dispatched GitHub-hosted Windows VM.
It has not established that production TUN works. Never invoke `run.ps1` on a
workstation or self-hosted runner. Root must review the source export and dispatch.

The workflow compiles the actual closed service, helper, compiler and guard from
canonical sources and records their source/binary hashes. A fixture executable
installed at the fixed ProgramFiles app path runs with the same user SID under a
restricted medium-integrity token. Its real helper child must pass production
SCM/server-PID, parent, SID, file identity and backend listener checks. The broker
runs as a real LocalSystem Windows service installed by the actual setup script.

The ordinary native backend only reaches a closed local SOCKS/echo/strict-TLS
DNS fixture from the existing whole-device lab. Reserved IPv4/IPv6 destinations,
plain OS TCP/UDP, Windows DNS, native routes and exact owned adapters are real;
provider accounts and real provider connectivity are outside this fixture.
Underlay metadata is read and the global native interface binding setting is
applied. The pinned native code exempts loopback from socket binding; actual
physical-interface egress remains a separate whole-device lab gate.
The workflow requires the pinned public GeoIP input at `assets/geoip.metadb`.

Gates cover actual setup/SCM identity, rejected direct-shell/helper impersonation,
real kernel capture and both-family broad routes, strict-TLS system DNS, exact
route inspection, stream preservation on an identical-policy backend update,
old-flow closure on a changed policy, backend death and foreign listener rejection,
typed recovery/stop, capture/broker/parent crashes, and observed route/DNS cleanup.
Failure stays failure; the artifact is scoped evidence, never an automatic pass.

Only named generic functions and literal fixture C# from the existing lab are
read through its PowerShell AST. Its top-level runtime is never imported.
The actual service's private controller token, configurations, global network
state, account data and CA private keys are not uploaded. Temporary private
runtime directories remain only on the disposable VM. Cleanup never resets
global networking or uninstalls the shared Wintun driver.

Fixture backend ownership is recorded before identity probing. Stdout/stderr
drain immediately into private 64 KiB rings per stream; failed stages can query
only known backend tags. The receipt retains exit codes, exact stages and
sanitized tails capped at 2 KiB per stream. Known secrets/paths and generic
credentials/absolute paths are redacted before IPC, with a second bounded
whitelist check before upload. Missing diagnostics remain explicitly unavailable.

The fixture parent retains the existing unnamed kill-on-close job that its
native children inherit atomically. Parent-crash acceptance checks every retained
backend PID and birth time has disappeared, without killing a reused PID. The
owned noninteractive desktop proof is recorded; its handles close only after the
tracked parent launcher and all retained ordinary children are observed exited.

CA key/request/signing, trust-store insertion, loopback listener construction and
parent configuration writing have distinct failure stages. Failure receipts keep
at most six redacted exception frames with signed/hex HResult and native/socket
codes, capped messages and a source line. They never retain raw stack traces,
exception Data, target objects, keys, tokens or absolute source paths. Synthetic
exception diagnostics can be checked without creating certificates or sockets:

```powershell
.\scripts\tun-service-acceptance\verify-exception-diagnostics.ps1
```

Administrator setup failures retain the first bounded closed uppercase code in
their inner exception chain. The pinned setup receipt carries only fixed stages,
type/method names, numeric HResult/native codes and a line number; arbitrary error
messages, paths and tokens are never included. The harness validates and retains
that receipt before checking completion. The actual production formatter/JSON/
receiver pipeline has a pure Framework PowerShell 5.1 check:

```powershell
.\scripts\tun-service-acceptance\verify-setup-diagnostics.ps1
```

The TLS leaf uses the shared fixture's fresh, user-scoped, nonexportable named CNG
key. Its proof is recorded; TLS users and the leaf certificate are disposed before
deleting that exact creation handle through CNG and verifying absence. No private
key artifact, PFX import/export, or certificate-validation override is used.
Before the parent or TUN starts, the same shared `StrictDohPreflight` performs one
owned-loopback DNS exchange with standard chain/IP-SAN validation. Its fixed proof
and bounded message-free TLS error frames are retained; no alternate TLS variant
or permissive validation path is added.

The domain probe also verifies a real owned DoH A answer and its actual remote
address. Crash-generation probes reuse that retained literal address through a
fresh capture without an application DNS lookup; this is an OS socket test and
does not claim Chrome-specific cache behavior.

Local preparation validation, without runtime activation:

```powershell
.\scripts\tun-service-acceptance\validate-source.ps1
```

Hosted entry point after root review, from its dedicated workflow only:

```powershell
.\scripts\tun-service-acceptance\run.ps1 -DisposableRunner
```

The legacy .NET Framework compiler records its generated PE hashes in each
manifest; byte-for-byte compiler reproducibility is not asserted. No local
kernel or SCM result may be inferred from successful compilation or parsing.
