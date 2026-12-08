# Android service evidence freshness — bounded JVM verification

2026-12-08, workspace `D:\Github\onevpn-autopilot`. These are source/JVM checks, not APK, resource packaging, native tunnel or device-runtime acceptance. No Gradle, SDK task, emulator, device, provider/network probe, active proxy, shared contract, version, public checkout or release artifact was changed or run.

## Changed behavior and source evidence

- `SelectionPolicy.java:47` exposes separate fresh, stale, verified, failed and pending booleans. Only fresh required `blocked`/`error` is a service failure; fresh `unknown`, missing and expired evidence remain pending. `eligibleForProof` still requires fresh usable required-service evidence. Selected transport retention, rejection/cooldown and watchdog failure thresholds are unchanged.
- `SelectionPolicy.java:10,53` caps the configured verification interval at service TTL minus the existing transport-retention margin (300,000 - 45,000 ms with the current contract), and refreshes missing/newly required checks immediately.
- `VpnEngine.java:216,587` uses the existing scheduler independently of `tickMs`, dispatches selected checks onto the existing asynchronous discovery proof lane and permits one selected refresh in flight. Discovery shares that same future for selected-node service proof. Failed/cancelled attempts retry at the existing watchdog cadence.
- `VpnEngine.java:84,370,594` requires matching cancellation epoch, profile generation, selected node ID, selection epoch, listener port and copied required-service list before a selected result commits. Stop gates controller submission; cancellation/preemption invalidates old refresh epochs.
- `VpnEngine.java:509` gates the retained-route warning and account recovery on fresh negative service evidence or an independent watchdog service suspect. Expiry never changes the watchdog code to `SERVICE_PATH_SUSPECT`. The old service-degraded error clears when its evidence becomes pending.
- `VpnEngine.java:740` is the actual health-row serializer used by `publish`. It emits explicit freshness booleans and the current required-service list; `HealthDiagnostics.java:84,100` consumes them for summary counts and badges, including a newly required service whose previous verdict was `not-required`. `MainActivity.java:201` displays `pending`/`stale` instead of stale passing/failing marks. `MainActivity.java:477` describes the setting as a refresh interval, not an adjustable evidence lifetime. Existing dashboard/navigation/history code and instrumentation files were preserved.

## Exact final invocation

Run from the repository root in PowerShell:

```powershell
.\android\app\src\test\run-health-freshness-tests.ps1 2>&1 | Tee-Object -FilePath .data\android-health-freshness-unit.log
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
```

The runner compiles all four changed production classes plus the selected JVM tests using `javac -J-Xmx256m -J-XX:ActiveProcessorCount=2`, then invokes one `JUnitCore` runner using `java -Xmx256m -XX:ActiveProcessorCount=2`. Android 35 APIs precede JVM JSON while compiling. JVM JSON precedes Android stub classes when running. Existing parity JVM classes in `.data/parity-android-20261208/classes` supply unchanged dependencies and compile-only resource constants; the pinned AAR supplies read-only API classes. Actual Android resource packaging remains unverified here.

Explicit runner suites: `SelectionPolicyTest`, `HealthDiagnosticsTest`, `HealthFreshnessTest`, `ConnectionWatchdogTest`, `EngineConfigurationTest`.

Verbatim final output tail:

```text
Note: D:\Github\onevpn-autopilot\android\app\src\main\java\app\autopilot\android\MainActivity.java uses or overrides a deprecated API.
Note: Recompile with -Xlint:deprecation for details.
JUnit version 4.13.2
............................................
Time: 1.081

OK (44 tests)
```

The production row/badge/diagnostics probe `HealthFreshnessTest.publishedRowBadgesAndProviderDiagnosticsCrossTtlTogether` crosses the exact inclusive TTL boundary, holds fresh selected HTTPS transport, then checks the same serializer consumed by the UI: qualification drops, selected route stays active, stale/pending is shown, failure count stays zero, and a later fresh blocked result produces a failure mark/count. Other regressions cover missing/future/inconclusive evidence, cadence, newly required checks, retention and async context invalidation. Existing watchdog fake-probe tests retain real confirmation thresholds without network requests.

## Initial verification issue

The first javac invocation failed before JUnit ran because existing Gradle debug class/resource outputs predated the dashboard/route-inspector changes. It reported missing dependency symbols and resource IDs, not a health-freshness test failure. The runner now uses the already-verified current parity JVM dependency compilation. The initial output is retained at `.data/android-health-freshness-unit-initial.log`; final output is `.data/android-health-freshness-unit.log`.

## Verified production source SHA-256

```text
SelectionPolicy.java D5FDC9C88228823853BF4AE8A9DA1CC232DAB3F1FB67E76A3B62D9B114248609
VpnEngine.java       CA80E988519D4E143AD3F521827C8570549AC9720D586D69434B98366965458F
HealthDiagnostics.java 82FF64BFA958D222BF27A6C3CAA2AB29FF445D6EE44A3502893B2F0C400B3D24
MainActivity.java    A8BDA01FC9E99F655D801C5FD17557D46A7CC193B174B82777B77F8504E80065
```
