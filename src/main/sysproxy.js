'use strict';

// Windows system proxy (WinINET, current user) with a crash-safe snapshot (SPEC §3.6, §8.3).
// Production operations use a fixed, integrity-checked unelevated WinINET helper.
// Legacy script builders/runners remain exported for unrelated compatibility/tests;
// no production/default proxy operation executes them.

const { execFile, execFileSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const { createNativeProxyBackend } = require('./native-proxy');

const INTERNET_SETTINGS = 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings';
const PS_ARGS = Object.freeze(['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand']);
const PS_TIMEOUT_MS = 60000;
const PS_SYNC_TIMEOUT_MS = 15000; // session-end path: Windows will not wait long
const PROXY_CHECK_TIMEOUT_MS = 5000;
const PROXY_STATES = Object.freeze({
  'not-checked': Object.freeze({ code: 'PROXY_NOT_CHECKED', error: null }),
  applied: Object.freeze({ code: 'PROXY_APPLIED', error: null }),
  repaired: Object.freeze({ code: 'PROXY_REPAIRED', error: null }),
  conflict: Object.freeze({ code: 'PROXY_CONFLICT', error: 'Windows is using another proxy or an automatic proxy configuration. Autopilot has left it unchanged.' }),
  unknown: Object.freeze({ code: 'PROXY_UNKNOWN', error: 'The Windows proxy setting could not be verified. Browser traffic may bypass Autopilot.' }),
  unverified: Object.freeze({ code: 'PROXY_OWNERSHIP_UNVERIFIED', error: 'Autopilot could not verify its saved proxy ownership. The Windows setting was left unchanged.' }),
  disabled: Object.freeze({ code: 'PROXY_DISABLED', error: 'The Windows proxy is disabled. Browser traffic may bypass Autopilot.' }),
  'not-managed': Object.freeze({ code: 'PROXY_NOT_MANAGED', error: null }),
  stopped: Object.freeze({ code: 'PROXY_STOPPED', error: null }),
});

function checkSignal(signal) {
  if (signal?.aborted) throw Object.assign(new Error('System proxy operation cancelled'), { name: 'AbortError', code: 'ABORT_ERR' });
}

// Shared by every generated script: fail fast, keep progress records off stderr, and print
// JSON as pure ASCII (\uXXXX) so stdout survives whatever console code page is active.
const PS_PRELUDE = [
  "$ErrorActionPreference = 'Stop'",
  "$ProgressPreference = 'SilentlyContinue'",
  'function Write-AsciiJson($o) {',
  '  $j = ConvertTo-Json -InputObject $o -Compress',
  "  [regex]::Replace($j, '[^\\x00-\\x7F]', { param($m) '\\u{0:x4}' -f [int][char]$m.Value })",
  '}',
].join('\r\n');

/** PowerShell -EncodedCommand payload: base64 of the UTF-16LE script text. */
function encodePowerShell(script) {
  return Buffer.from(String(script), 'utf16le').toString('base64');
}

/**
 * Plain text of PowerShell's stderr. With -EncodedCommand, powershell.exe writes error records
 * as CLIXML (measured on PS 5.1): `#< CLIXML\r\n<Objs …><S S="Error">msg_x000D__x000A_</S>…`.
 */
function stderrText(stderr) {
  const s = String(stderr ?? '');
  if (!s.startsWith('#< CLIXML')) return s;
  return [...s.matchAll(/<S S="Error">([^<]*)<\/S>/g)]
    .map((m) => m[1])
    .join('')
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&')
    .replace(/_x([0-9A-Fa-f]{4})_/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
}

/** Error that names the failure without echoing the command line (it embeds the script). */
function psError(err, stderr) {
  const timedOut = err.killed || err.code === 'ETIMEDOUT';
  const how = timedOut ? 'timed out' : `exit ${err.status ?? err.code ?? 'unknown'}`;
  const first = stderrText(stderr).split(/\r?\n/).map((s) => s.trim()).find(Boolean);
  return new Error(`PowerShell failed (${how})${first ? `: ${first.slice(0, 300)}` : ''}`);
}

/** Run a script in Windows PowerShell; resolves stdout. `execFileImpl` is for tests only. */
function runPowerShell(script, { execFileImpl = execFile, signal, timeoutMs = PS_TIMEOUT_MS } = {}) {
  checkSignal(signal);
  if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > PS_TIMEOUT_MS) throw new TypeError('invalid PowerShell timeout');
  return new Promise((resolve, reject) => {
    try {
      execFileImpl(
        'powershell.exe',
        [...PS_ARGS, encodePowerShell(script)],
        { windowsHide: true, timeout: timeoutMs, ...(signal ? { signal } : {}) },
        (err, stdout, stderr) => (err ? reject(psError(err, stderr)) : resolve(String(stdout ?? ''))),
      );
    } catch (err) {
      reject(psError(err)); // some spawn failures (e.g. EPERM) throw synchronously
    }
  });
}

/** Synchronous twin of runPowerShell for the Windows session-end path. */
function runPowerShellSync(script, { execFileSyncImpl = execFileSync } = {}) {
  try {
    return String(execFileSyncImpl('powershell.exe', [...PS_ARGS, encodePowerShell(script)], {
      windowsHide: true,
      timeout: PS_SYNC_TIMEOUT_MS,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    }) ?? '');
  } catch (err) {
    throw psError(err, err && err.stderr);
  }
}

/** Parse the JSON a generated script printed (last non-empty stdout line). */
function parseJsonOutput(stdout) {
  const line = String(stdout ?? '').split(/\r?\n/).map((s) => s.trim()).filter(Boolean).pop();
  if (line === undefined) throw new Error('PowerShell printed nothing');
  try {
    return JSON.parse(line);
  } catch {
    throw new Error('PowerShell printed unexpected output');
  }
}

/** Script that prints `{enable, server, override}` for the current user's WinINET proxy. */
function buildReadScript({ routing = false } = {}) {
  return [
    PS_PRELUDE,
    `$k = Get-ItemProperty -Path '${INTERNET_SETTINGS}'`,
    '$server = $null; if ($null -ne $k.ProxyServer) { $server = [string]$k.ProxyServer }',
    '$override = $null; if ($null -ne $k.ProxyOverride) { $override = [string]$k.ProxyOverride }',
    ...(routing ? [
      '$pac = $null; if ($null -ne $k.AutoConfigURL) { $pac = [string]$k.AutoConfigURL }',
      'Write-AsciiJson ([pscustomobject]@{ enable = ([int]$k.ProxyEnable -eq 1); server = $server; override = $override; autoConfigUrl = $pac })',
    ] : ['Write-AsciiJson ([pscustomobject]@{ enable = ([int]$k.ProxyEnable -eq 1); server = $server; override = $override })']),
  ].join('\r\n');
}

/** Re-check ownership at the native commit boundary; only enable our disabled static proxy. */
function buildReassertScript(server) {
  if (typeof server !== 'string' || !server.trim()) throw new TypeError('server must be a non-empty string');
  const b64 = Buffer.from(JSON.stringify({ server }), 'utf8').toString('base64');
  return [
    PS_PRELUDE,
    `$v = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('${b64}')) | ConvertFrom-Json`,
    `$p = '${INTERNET_SETTINGS}'`,
    'function Canonical-Proxy($s) {',
    '  if ($null -eq $s) { return $null }',
    "  $parts = @(([string]$s -replace '\\s+', '').ToLowerInvariant().Split(';') | Where-Object { $_ -ne '' } | ForEach-Object { if ($_.Contains('=')) { $_.Substring($_.IndexOf('=') + 1) } else { $_ } })",
    "  if ($parts.Count -eq 0 -or $parts[0] -eq '') { return $null }",
    '  foreach ($part in $parts) { if ($part -ne $parts[0]) { return $null } }',
    '  return $parts[0]',
    '}',
    '$k = Get-ItemProperty -LiteralPath $p',
    '$expected = Canonical-Proxy $v.server; $actual = Canonical-Proxy $k.ProxyServer',
    "$status = 'conflict'",
    "if ([string]::IsNullOrEmpty([string]$k.AutoConfigURL) -and $null -ne $expected -and $expected -eq $actual) {",
    "  if ([int]$k.ProxyEnable -eq 1) { $status = 'applied' }",
    '  else {',
    '    Set-ItemProperty -LiteralPath $p -Name ProxyEnable -Value 1 -Type DWord',
    '    Add-Type -Namespace AutopilotNative -Name WinInet -MemberDefinition \'[DllImport("wininet.dll", SetLastError = true)] public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);\'',
    '    [void][AutopilotNative.WinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)',
    '    [void][AutopilotNative.WinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)',
    "    $status = 'repaired'",
    '  }',
    '}',
    '$k = Get-ItemProperty -LiteralPath $p',
    '$server = $null; if ($null -ne $k.ProxyServer) { $server = [string]$k.ProxyServer }',
    '$override = $null; if ($null -ne $k.ProxyOverride) { $override = [string]$k.ProxyOverride }',
    '$pac = $null; if ($null -ne $k.AutoConfigURL) { $pac = [string]$k.AutoConfigURL }',
    'Write-AsciiJson ([pscustomobject]@{ status = $status; enable = ([int]$k.ProxyEnable -eq 1); server = $server; override = $override; autoConfigUrl = $pac })',
  ].join('\r\n');
}

/** Validate a `{enable, server, override}` triple; null server/override = value absent. */
function normalizeValues(values) {
  if (!values || typeof values !== 'object') throw new TypeError('proxy values must be an object');
  const { enable, server, override } = values;
  if (typeof enable !== 'boolean') throw new TypeError('enable must be a boolean');
  if (server !== null && typeof server !== 'string') throw new TypeError('server must be a string or null');
  if (override !== null && typeof override !== 'string') throw new TypeError('override must be a string or null');
  return { enable, server, override };
}

/**
 * Script that writes ProxyEnable/ProxyServer/ProxyOverride (null removes the value), then
 * broadcasts INTERNET_OPTION_SETTINGS_CHANGED (39) and INTERNET_OPTION_REFRESH (37).
 */
function buildWriteScript(values) {
  const b64 = Buffer.from(JSON.stringify(normalizeValues(values)), 'utf8').toString('base64');
  return [
    PS_PRELUDE,
    `$v = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('${b64}')) | ConvertFrom-Json`,
    `$p = '${INTERNET_SETTINGS}'`,
    'Set-ItemProperty -Path $p -Name ProxyEnable -Value ([int][bool]$v.enable) -Type DWord',
    'if ($null -eq $v.server) { Remove-ItemProperty -Path $p -Name ProxyServer -ErrorAction SilentlyContinue }',
    'else { Set-ItemProperty -Path $p -Name ProxyServer -Value ([string]$v.server) -Type String }',
    'if ($null -eq $v.override) { Remove-ItemProperty -Path $p -Name ProxyOverride -ErrorAction SilentlyContinue }',
    'else { Set-ItemProperty -Path $p -Name ProxyOverride -Value ([string]$v.override) -Type String }',
    'Add-Type -Namespace AutopilotNative -Name WinInet -MemberDefinition \'[DllImport("wininet.dll", SetLastError = true)] public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);\'',
    '[void][AutopilotNative.WinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)',
    '[void][AutopilotNative.WinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)',
  ].join('\r\n');
}

/** Shape-check what buildReadScript printed. */
function toValues(out) {
  if (!out || typeof out !== 'object' || typeof out.enable !== 'boolean') {
    throw new Error('unexpected system proxy read output');
  }
  return {
    enable: out.enable,
    server: typeof out.server === 'string' ? out.server : null,
    override: typeof out.override === 'string' ? out.override : null,
  };
}

/**
 * A ProxyServer value as one lowercase `h:p`: plain `h:p`, or a per-protocol list
 * (`http=h:p;https=h:p;…`, any order, optional spaces) whose entries all name the same `h:p`.
 * null when it names no single server (absent, empty entry, or mixed servers).
 */
function canonicalServer(value) {
  if (typeof value !== 'string') return null;
  const entries = value.replace(/\s+/g, '').toLowerCase().split(';').filter(Boolean)
    .map((e) => (e.includes('=') ? e.slice(e.indexOf('=') + 1) : e));
  if (!entries.length || entries.some((e) => !e || e !== entries[0])) return null;
  return entries[0];
}

function sameServer(a, b) {
  const x = canonicalServer(a);
  return x !== null && x === canonicalServer(b);
}

/** The live values route WinINET traffic to `server`. */
const pointsAt = (values, server) => values.enable && sameServer(values.server, server);
function observedValues(out) {
  const values = toValues(out);
  if (out.autoConfigUrl !== null && typeof out.autoConfigUrl !== 'string') throw new Error('unexpected automatic proxy configuration');
  return { ...values, autoConfigUrl: out.autoConfigUrl };
}

/** What restore writes for a good snapshot (SPEC §3.6). */
function restoreValues(snap, ourServer) {
  // A previous proxy used our exact address: disable rather than restore a dead port.
  if (sameServer(snap.server, ourServer)) return { enable: false, server: snap.server, override: snap.override };
  return { enable: snap.enable, server: snap.server, override: snap.override };
}

/** Unreadable snapshot: only switch the proxy off, and only when it still points at us. */
function corruptSnapshotValues(current, ourServer) {
  return pointsAt(current, ourServer) ? { ...current, enable: false } : null;
}

/**
 * What a restore must write given the live values, or null for "leave the registry alone".
 * Restore only undoes our own change: if the registry no longer routes to the server we wrote
 * (or `ourServer`), the user or another app changed it since — e.g. after a crash — and the
 * snapshot is stale.
 */
function restorePlan(cur, snap, ourServer) {
  if (!snap) return corruptSnapshotValues(cur, ourServer);
  if (!pointsAt(cur, snap.applied) && !pointsAt(cur, snap.previous) && !pointsAt(cur, ourServer)) return null;
  return restoreValues(snap.values, ourServer);
}

/**
 * System proxy controller. `stateFile` holds the pre-Autopilot values until restore.
 * @param {{run?: (script:string)=>Promise<string>, runSync?: (script:string)=>string, stateFile: string}} opts
 */
function createSysProxy({ run, runSync, backend, stateFile } = {}) {
  if (typeof stateFile !== 'string' || !stateFile) throw new TypeError('stateFile is required');
  // Explicit legacy runners are an injection seam, never a fallback for a failed
  // native operation. Missing/tampered helpers fail closed without starting PS.
  if (backend === undefined && run === undefined && runSync === undefined) backend = createNativeProxyBackend();
  if (backend !== undefined && (!backend || !['read', 'write', 'reassert', 'readSync', 'writeSync'].every(key => typeof backend[key] === 'function'))) throw new TypeError('Invalid native proxy backend');
  run ??= async () => { throw new Error('Legacy proxy runner was not injected'); };
  runSync ??= () => { throw new Error('Legacy proxy runner was not injected'); };

  const hasSnapshot = () => fs.existsSync(stateFile);

  // Snapshot file = the pre-Autopilot values + `applied`, the server we last wrote over them.
  // Returns {values, applied}, or null when the file exists but cannot be trusted.
  function readSnapshot() {
    try {
      const raw = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
      return { values: toValues(raw), applied: typeof raw.applied === 'string' ? raw.applied : null, ...(typeof raw.previous === 'string' ? { previous: raw.previous } : {}) };
    } catch {
      return null;
    }
  }

  // tmp + rename with flush, so a crash never leaves a half-written snapshot.
  function saveSnapshot(values, applied, previous = null) {
    fs.mkdirSync(path.dirname(stateFile), { recursive: true });
    const tmp = `${stateFile}.tmp`;
    const { enable, server, override } = values;
    fs.writeFileSync(tmp, JSON.stringify({ enable, server, override, applied, ...(previous ? { previous } : {}), savedAt: new Date().toISOString() }), { flush: true });
    fs.renameSync(tmp, stateFile);
  }

  const removeSnapshot = () => fs.rmSync(stateFile, { force: true });

  // apply/restore run one at a time: each one's snapshot check and the writes it guards must not
  // interleave with the other's (a restore during an apply would otherwise see "no snapshot").
  let tail = Promise.resolve();
  function serial(fn) {
    const p = tail.then(fn);
    tail = p.catch(() => {});
    return p;
  }

  async function read(options = {}) {
    checkSignal(options.signal);
    return toValues(backend ? await backend.read(options) : parseJsonOutput(await run(buildReadScript(), options)));
  }

  async function observe(options = {}) {
    checkSignal(options.signal);
    const bounded = { timeoutMs: PROXY_CHECK_TIMEOUT_MS, ...options };
    return observedValues(backend ? await backend.read(bounded) : parseJsonOutput(await run(buildReadScript({ routing: true }), bounded)));
  }

  async function reassert({ server, expectedPid, signal, timeoutMs = PROXY_CHECK_TIMEOUT_MS } = {}) {
    if (typeof server !== 'string' || !server.trim()) throw new TypeError('server must be a non-empty string');
    return serial(async () => {
      checkSignal(signal);
      const values = await observe({ signal, timeoutMs });
      checkSignal(signal);
      if (values.autoConfigUrl || !sameServer(values.server, server)) return { status: 'conflict', values };
      const snap = hasSnapshot() ? readSnapshot() : null;
      if (!snap || !sameServer(snap.applied, server)) return { status: 'unverified', values };
      if (values.enable && !backend) return { status: 'applied', values };
      // A reassertion belongs to this session. Never replace the original Stop baseline.
      checkSignal(signal);
      const result = backend ? await backend.reassert(server, { expectedPid, signal, timeoutMs }) : parseJsonOutput(await run(buildReassertScript(server), { signal, timeoutMs }));
      checkSignal(signal);
      const after = observedValues(result);
      if (result.status === 'unverified') return { status: 'unverified', values: after };
      if (result.status === 'conflict') return { status: 'conflict', values: after };
      if (after.autoConfigUrl || !sameServer(after.server, server)) return { status: 'conflict', values: after };
      if (!after.enable) return { status: 'disabled', values: after };
      return { status: result.status === 'repaired' ? 'repaired' : 'applied', values: after };
    });
  }

  // A crashed core may need another free port. Move only this session's still-owned
  // proxy, using the native backend's compare-and-set write. Preserve both addresses
  // in the crash snapshot until the write completes so Stop can restore either state.
  async function relocate({ fromServer, server, signal, timeoutMs = PROXY_CHECK_TIMEOUT_MS } = {}) {
    if (typeof fromServer !== 'string' || !fromServer || typeof server !== 'string' || !server) throw new TypeError('Proxy relocation requires both local servers');
    return serial(async () => {
      checkSignal(signal);
      const options = { signal, timeoutMs }, expected = backend ? await backend.read(options) : await read(options);
      const values = observedValues(expected), snap = hasSnapshot() ? readSnapshot() : null;
      if (values.autoConfigUrl || !sameServer(values.server, fromServer)) return { status: 'conflict', values };
      if (!snap || (!sameServer(snap.applied, fromServer) && !sameServer(snap.previous, fromServer))) return { status: 'unverified', values };
      if (!backend) return { status: 'unverified', values }; // no shell fallback for automatic relocation
      checkSignal(signal);
      saveSnapshot(snap.values, server, fromServer);
      await backend.write({ enable: values.enable, server, override: values.override || '' }, expected, options);
      checkSignal(signal);
      const after = await observe(options);
      if (after.autoConfigUrl || !sameServer(after.server, server)) return { status: 'conflict', values: after };
      saveSnapshot(snap.values, server);
      return { status: after.enable ? 'applied' : 'disabled', values: after };
    });
  }

  async function apply({ server, override, signal, preserveSnapshot = false, timeoutMs = PS_TIMEOUT_MS } = {}) {
    if (typeof server !== 'string' || !server.trim()) throw new TypeError('server must be a non-empty string');
    if (typeof override !== 'string') throw new TypeError('override must be a string');
    return serial(async () => {
      checkSignal(signal);
      const options = { ...(signal ? { signal } : {}), timeoutMs };
      const expected = backend ? await backend.read(options) : await read(options);
      const cur = toValues(expected);
      checkSignal(signal);
      const snap = hasSnapshot() ? readSnapshot() : undefined; // undefined = none, null = unreadable
      if (preserveSnapshot && (!snap || !sameServer(snap.applied, server))) throw new Error('Saved system proxy ownership could not be verified');
      // The registry still carries our own values (this server, or the one we last wrote, e.g.
      // before a crash on another port): keep the snapshot — never snapshot our own values.
      const ours = pointsAt(cur, server) || (!!snap && pointsAt(cur, snap.applied));
      if (!preserveSnapshot && (snap === undefined || !ours)) {
        // First apply, or a stale snapshot (the user changed settings after a crash).
        saveSnapshot(cur, server); // persisted before any write
      } else if (!preserveSnapshot && snap && snap.applied !== server) {
        saveSnapshot(snap.values, server);
      }
      checkSignal(signal);
      const desired = { enable: true, server, override };
      if (backend) await backend.write(desired, expected, options);
      else await run(buildWriteScript(desired), options);
      checkSignal(signal);
    });
  }

  async function restore({ ourServer } = {}) {
    return serial(async () => {
      if (!hasSnapshot()) return false;
      const expected = backend ? await backend.read() : await read();
      const values = restorePlan(toValues(expected), readSnapshot(), ourServer);
      if (values) {
        if (backend) await backend.write(values, expected);
        else await run(buildWriteScript(values));
      }
      removeSnapshot(); // only after a successful write, so a failed restore can be retried
      return true;
    });
  }

  function restoreSync({ ourServer } = {}) {
    if (!hasSnapshot()) return false;
    const expected = backend ? backend.readSync({ timeoutMs: PS_SYNC_TIMEOUT_MS }) : parseJsonOutput(runSync(buildReadScript()));
    const values = restorePlan(toValues(expected), readSnapshot(), ourServer);
    if (values) {
      if (backend) backend.writeSync(values, expected, { timeoutMs: PS_SYNC_TIMEOUT_MS });
      else runSync(buildWriteScript(values));
    }
    removeSnapshot();
    return true;
  }

  async function isApplied(server) {
    return pointsAt(await read(), server);
  }

  return Object.freeze({ read, observe, reassert, relocate, apply, restore, restoreSync, hasSnapshot, isApplied });
}

module.exports = {
  createSysProxy,
  buildReadScript,
  buildWriteScript,
  buildReassertScript,
  PROXY_STATES,
  PROXY_CHECK_TIMEOUT_MS,
  sameServer,
  runPowerShell,
  runPowerShellSync,
  encodePowerShell,
  parseJsonOutput,
  stderrText,
  PS_PRELUDE,
  INTERNET_SETTINGS,
};
