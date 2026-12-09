'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const zlib = require('node:zlib');
const { EventEmitter } = require('node:events');
const { execFile } = require('node:child_process');
const { fetch: defaultFetch, ProxyAgent } = require('undici');
const { runPowerShell, parseJsonOutput } = require('./sysproxy');
const { SYSTEM_MODULE_PRELUDE } = require('./protection-service');
const model = require('./protection/model');
const { readPreferences, writePreferences, DEFAULT_PREFERENCES, PREFERENCE_FIELDS, validatePreferencePatch } = require('./protection/preferences');

const COLLECTOR = path.join(__dirname, 'protection', 'collector.ps1');
const PREPARATION_CLIENT = path.join(__dirname, 'protection', 'service-client.cs');
const RDAP_ORIGINS = Object.freeze(['https://rdap.org', 'https://rdap.arin.net', 'https://rdap.apnic.net',
  'https://rdap.db.ripe.net', 'https://rdap.lacnic.net', 'https://rdap.afrinic.net']);
const copy = v => JSON.parse(JSON.stringify(v));
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const text = (v, max = 160) => typeof v === 'string' && !/[\x00-\x1f\x7f]/.test(v) ? v.slice(0, max) : null;

function collectorScript(config) {
  // Config values are JSON data, never PowerShell source. The UAC child receives a
  // compressed immutable copy of the shipped collector, not a path to a mutable .ps1.
  const b64 = Buffer.from(JSON.stringify(config), 'utf8').toString('base64');
  const source = fs.readFileSync(COLLECTOR, 'utf8');
  const compressed = zlib.gzipSync(Buffer.from(source, 'utf8')).toString('base64');
  let preparation = '';
  if (config.mode === 'prepare') {
    // Both setup and session preparation use the same immutable ordinary-side
    // helper. The privileged monitor/recover collector does not load this code.
    const helper = zlib.gzipSync(fs.readFileSync(PREPARATION_CLIENT)).toString('base64');
    preparation = `$b=[Convert]::FromBase64String('${helper}');$m=New-Object IO.MemoryStream(,$b);$g=New-Object IO.Compression.GZipStream($m,[IO.Compression.CompressionMode]::Decompress);$r=New-Object IO.StreamReader($g,[Text.Encoding]::UTF8);$s=$r.ReadToEnd();$r.Dispose();$g.Dispose();$m.Dispose();Add-Type -TypeDefinition $s;`;
  }
  return SYSTEM_MODULE_PRELUDE + preparation + `$b=[Convert]::FromBase64String('${compressed}');$m=New-Object IO.MemoryStream(,$b);$g=New-Object IO.Compression.GZipStream($m,[IO.Compression.CompressionMode]::Decompress);$r=New-Object IO.StreamReader($g,[Text.Encoding]::UTF8);$s=$r.ReadToEnd();$r.Dispose();$g.Dispose();$m.Dispose();& ([scriptblock]::Create($s)) -ConfigBase64 '${b64}'`;
}

function launchScript(config) {
  const source = collectorScript(config);
  if (source.length > 24000 || /["\r\n]/.test(source)) throw new Error('Protection launch payload exceeds Windows command line limit');
  // Expand the child loader inside the unelevated launcher. Nesting an already
  // UTF-16/base64 child command inside another EncodedCommand exceeds CreateProcess'
  // 32K command-line limit even though the collector itself is small.
  const zipped = zlib.gzipSync(Buffer.from(source, 'utf8')).toString('base64');
  const script = `$ErrorActionPreference='Stop';${SYSTEM_MODULE_PRELUDE}$b=[Convert]::FromBase64String('${zipped}');$m=New-Object IO.MemoryStream(,$b);$g=New-Object IO.Compression.GZipStream($m,[IO.Compression.CompressionMode]::Decompress);$r=New-Object IO.StreamReader($g,[Text.Encoding]::UTF8);$s=$r.ReadToEnd();$r.Dispose();$g.Dispose();$m.Dispose();$child='"'+$s+'"';try{$p=Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-Command',$child) -PassThru;@{launched=$true;pid=$p.Id}|ConvertTo-Json -Compress}catch{$e=$_.Exception;$denied=$false;while($e){if($e -is [ComponentModel.Win32Exception] -and $e.NativeErrorCode -eq 1223){$denied=$true};$e=$e.InnerException};@{launched=$false;denied=$denied;uncertain=(!$denied)}|ConvertTo-Json -Compress}`;
  if (script.length > 24000) throw new Error('Protection UAC payload exceeds Windows command line limit');
  return script;
}
function runProtectionScript(script, { plain = false, timeoutMs = 10000 } = {}) {
  if (!plain) return runPowerShell(script, { timeoutMs });
  // execFile passes one literal -Command argument; no cmd.exe/shell interpolation.
  // The launcher only contains immutable gzip/base64 bytes and fixed code. Avoid
  // another UTF-16/base64 expansion at the outer Windows CreateProcess boundary.
  return new Promise((resolve, reject) => execFile('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script],
    { windowsHide: true, timeout: timeoutMs, encoding: 'utf8', maxBuffer: 1024 * 1024 }, (error, stdout) => {
      if (error) reject(new Error('Windows protection launcher failed or timed out')); else resolve(stdout);
    }));
}

async function readBoundedJson(response, limit = 262144) {
  const declared = Number(response.headers?.get?.('content-length'));
  if (declared > limit) { await response.body?.cancel?.(); throw new Error('TRACE_SIZE'); }
  let length = 0; const chunks = [];
  if (!response.body) throw new Error('TRACE_BODY');
  for await (const part of response.body) {
    const b = Buffer.from(part); length += b.length;
    if (length > limit) throw new Error('TRACE_SIZE');
    chunks.push(b);
  }
  return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}

async function registryTrace(source, { fetch = defaultFetch, signal }) {
  let url = new URL(`https://rdap.org/ip/${encodeURIComponent(source)}`);
  for (let i = 0; i < 4; i++) {
    if (!RDAP_ORIGINS.includes(url.origin) || url.username || url.password || !/^\/(?:ip|registry\/ip)\//.test(url.pathname)) throw new Error('TRACE_ORIGIN');
    const response = await fetch(url.href, { signal, redirect: 'manual', headers: { accept: 'application/rdap+json, application/json' } });
    if ([301, 302, 303, 307, 308].includes(response.status)) {
      const location = response.headers.get('location'); await response.body?.cancel?.();
      if (!location) throw new Error('TRACE_REDIRECT'); url = new URL(location, url); continue;
    }
    if (response.status !== 200) { await response.body?.cancel?.(); throw new Error('TRACE_RESPONSE'); }
    const data = await readBoundedJson(response);
    if (!data || data.objectClassName !== 'ip network') throw new Error('TRACE_SCHEMA');
    return { network: text(data.name), country: /^[A-Z]{2}$/.test(data.country || '') ? data.country : null };
  }
  throw new Error('TRACE_REDIRECT_LIMIT');
}

function initialState() {
  return { state: 'stopped', code: 'PROTECTION_STOPPED', checkedAt: 0, auditEnabled: null, firewallProfiles: [], publicShield: false,
    activeProfiles: [], firewallServiceRunning: null, firewallPolicyEffective: false, recoveryStatus: 'unknown', bootstrapDiagnostic: null, auditPolicyFlags: null, auditBaselineFlags: null, shieldScope: 'none', allProfilesShield: false,
    events: [], sources: [], rules: [], unattributedEvents: 0, evidence: { windowMs: 120000, limit: 300, atLimit: false }, permissionRequired: false, error: null, lastCommand: null, trace: null };
}

class WindowsProtection extends EventEmitter {
  constructor({ dataDir, getProtectedAddresses = () => [], getRoute = () => ({ active: false, verified: false, port: 0 }), broker = null, run = runProtectionScript, fetch = defaultFetch, reverse = null, agentFactory = url => new ProxyAgent(url),
    now = Date.now, platform = process.platform, wait = delay } = {}) {
    super();
    if (typeof dataDir !== 'string' || !path.isAbsolute(dataDir)) throw new TypeError('Protection requires an absolute data directory');
    this._dataDir = dataDir; this._protected = getProtectedAddresses; this._route = getRoute; this._run = run; this._fetch = fetch; this._reverse = reverse; this._agentFactory = agentFactory;
    this._broker = broker; this._injectedRunner = run !== runProtectionScript; this._serviceStatus = null; this._setupDeniedThisProcess = false;
    this._serviceWork = null; this._serviceObservation = 0;
    this._now = now; this._platform = platform; this._wait = wait; this._state = initialState();
    this._session = null; this._busy = null; this._timer = null; this._generation = 0; this._traceAbort = null; this._disposed = false;
    this._controlWrite = Promise.resolve();
    this._preferencesPath = path.join(dataDir, 'protection-preferences.json');
    const saved = readPreferences(this._preferencesPath); this._preferences = saved.preferences; this._preferencesError = saved.error;
    this._markerPath = path.join(dataDir, 'protection-recovery.json'); this._advisoryRecovery = false;
    try { fs.lstatSync(this._markerPath); this._advisoryRecovery = true; } catch (error) { if (error.code !== 'ENOENT') this._advisoryRecovery = true; }
    if (this._advisoryRecovery) this._state = { ...this._state, state: 'recovery-required', code: 'PROTECTION_RECOVERY_REQUIRED', recoveryStatus: 'required', error: 'A prior Windows protection session did not confirm cleanup. Recover previous changes with administrator approval.' };
  }
  status() {
    const state = copy(this._state);
    state.preferences = { ...this._preferences }; state.desiredEnabled = this._preferences.enabled; state.preferencesError = this._preferencesError;
    state.serviceReady = this._serviceStatus?.ready === true; state.serviceInstalled = this._serviceStatus?.installed === true;
    state.serviceVersion = typeof this._serviceStatus?.serviceVersion === 'string' && /^\d+\.\d+\.\d+$/.test(this._serviceStatus.serviceVersion) ? this._serviceStatus.serviceVersion : null;
    state.serviceCode = typeof this._serviceStatus?.code === 'string' && /^SERVICE_[A-Z_]{1,64}$/.test(this._serviceStatus.code) ? this._serviceStatus.code : null;
    if (state.state === 'monitoring' && state.checkedAt < this._now() - 20000) {
      state.state = 'unavailable'; state.code = 'PROTECTION_STALE'; state.error = 'The Windows collector has stopped responding.';
    }
    return state;
  }
  _set(patch) { this._state = { ...this._state, ...patch }; this.emit('state', this.status()); return this.status(); }
  async setPreferences(patch) {
    if (!validatePreferencePatch(patch)) throw new TypeError('Invalid protection preference');
    const next = { ...this._preferences, ...patch }; await writePreferences(this._preferencesPath, next); this._preferences = next; this._preferencesError = null;
    if (patch.enabled === false && this._session) return this.stopMonitoring({ preservePreference: true });
    return this._set({});
  }
  async start({ requestElevation = false } = {}) {
    if (typeof requestElevation !== 'boolean') throw new TypeError('Invalid protection startup option');
    await this.refresh();
    if (!this._preferences.enabled) return this.status();
    return this._start({ shieldScope: this._preferences.shieldScope, recoverOnly: false, requestElevation, automatic: true });
  }
  async _ensureService({ requestElevation, automatic }) {
    // A custom shell runner exists solely for isolated integration fixtures. The
    // production default never falls back to repeatedly elevating the app/helper.
    if (!this._broker) {
      if (this._injectedRunner) return true;
      this._set({ state: 'unavailable', code: 'PROTECTION_SERVICE_REQUIRED', permissionRequired: true, error: 'The protected Windows service is required for automatic device protection.' });
      return false;
    }
    const permitted = requestElevation && (!automatic || !this._setupDeniedThisProcess);
    ++this._serviceObservation;
    this._serviceStatus = await this._broker.ensureInstalled({ requestElevation: permitted });
    if (this._serviceStatus?.ready === true && this._serviceStatus?.installed === true) return true;
    if (this._serviceStatus?.denied === true) this._setupDeniedThisProcess = true;
    this._set({ state: this._advisoryRecovery ? 'recovery-required' : 'permission-required',
      code: this._advisoryRecovery ? 'PROTECTION_RECOVERY_REQUIRED' : 'PROTECTION_PERMISSION_REQUIRED', permissionRequired: true,
      error: 'Windows administrator setup is required once. Protection remains enabled in preferences and will start after setup succeeds.' });
    return false;
  }
  async refresh() {
    if (this._busy) return this._busy;
    if (this._disposed) return this.status();
    if (this._platform !== 'win32') return this._set({ state: 'unavailable', code: 'PROTECTION_PLATFORM_UNAVAILABLE', error: 'Whole-PC firewall protection requires Windows.' });
    // Broker identity/version polling is independent of the already pinned native
    // evidence stream. A slow SCM/pipe read must not stall startup or Stop ACKs.
    if (this._broker && !this._serviceWork) {
      const observation = ++this._serviceObservation;
      this._serviceWork = Promise.resolve().then(() => this._broker.status()).then(value => {
        if (!this._disposed && observation === this._serviceObservation) { this._serviceStatus = value; this._set({}); }
      }, () => {
        if (!this._disposed && observation === this._serviceObservation) { this._serviceStatus = { ready: false, installed: this._serviceStatus?.installed === true, serviceVersion: this._serviceStatus?.serviceVersion || null, code: 'SERVICE_UNAVAILABLE' }; this._set({}); }
      }).finally(() => { this._serviceWork = null; });
    }
    const generation = this._generation;
    this._busy = (async () => {
      try {
        const nonce = this._session?.nonce || crypto.randomBytes(16).toString('hex');
        let snapshot;
        if (this._session) {
          // Stop writes its final control once. Evidence polling must not renew
          // an abandoned/uncertain launch lease after cancellation.
          if (!this._session.stopping) await this._writeControl({ heartbeat: true });
          for (let retry = 0; retry < 3; retry++) {
            const stat = await this._session.output.stat();
            if (stat.size > 262144) throw new Error('PROTECTION_SIZE');
            const bytes = Buffer.alloc(stat.size); await this._session.output.read(bytes, 0, bytes.length, 0);
            try { snapshot = JSON.parse(bytes.toString('utf8')); break; } catch { if (retry === 2) throw new Error('PROTECTION_SNAPSHOT'); await this._wait(25); }
          }
        } else snapshot = parseJsonOutput(await this._run(collectorScript({ mode: 'inspect', nonce }), { plain: true, timeoutMs: 10000 }));
        const normalized = model.normalizeSnapshot(snapshot, this._now(), nonce);
        if (this._session) this._session.awaitingFirstState = false;
        if (this._session && normalized.state === 'monitoring' && normalized.shieldScope !== this._session.shieldScope) {
          normalized.state = 'unavailable'; normalized.code = 'PROTECTION_SCOPE_MISMATCH'; normalized.error = 'Windows did not confirm the requested protection scope.';
        }
        if (this._session?.stopping && normalized.state === 'monitoring') { normalized.state = 'stopping'; normalized.code = 'PROTECTION_STOPPING'; }
        if (!this._session && (this._advisoryRecovery || normalized.recoveryStatus === 'required')) {
          normalized.state = 'recovery-required'; normalized.code = 'PROTECTION_RECOVERY_REQUIRED'; normalized.recoveryStatus = 'required';
          normalized.error = 'A prior protection session needs administrator recovery. Previously applied rules may still exist.';
        }
        if (generation !== this._generation || this._disposed) return this.status();
        const result = this._set(normalized);
        if (normalized.state === 'monitoring' && !this._preferences.approvedSetup) {
          const next = { ...this._preferences, approvedSetup: true };
          try { await writePreferences(this._preferencesPath, next); this._preferences = next; this._preferencesError = null; }
          catch { this._preferencesError = 'PROTECTION_PREFERENCES_UNAVAILABLE'; }
        }
        if (this._session && ['stopped', 'error'].includes(normalized.state)) {
          if (normalized.recoveryStatus === 'none') await this._clearMarker();
          clearInterval(this._timer); this._timer = null; await this._releaseSession();
        }
        return result;
      } catch {
        if (generation !== this._generation || this._disposed) return this.status();
        if (this._session?.awaitingFirstState && !this._session.stopping) return this._set({ state: 'starting', code: 'PROTECTION_STARTING', error: null });
        return this._set({ state: 'unavailable', code: 'PROTECTION_EVIDENCE_UNAVAILABLE', error: 'Windows firewall evidence could not be read. No clean result is assumed.' });
      } finally { this._busy = null; }
    })();
    return this._busy;
  }
  _writeControl({ heartbeat = false } = {}) {
    const work = this._controlWrite.catch(() => {}).then(async () => {
      const s = this._session; if (!s) return;
      if (heartbeat && s.stopping) return;
      const bytes = Buffer.from(JSON.stringify({ nonce: s.nonce, leaseAt: this._now(), stop: s.stopping, ...(s.block ? { block: s.block } : {}) }));
      await s.control.write(bytes, 0, bytes.length, 0); await s.control.truncate(bytes.length); await s.control.sync();
    });
    this._controlWrite = work; return work;
  }
  async _writeMarker() {
    const temp = path.join(this._dataDir, `protection-recovery-${crypto.randomBytes(12).toString('hex')}.tmp`);
    const handle = await fs.promises.open(temp, 'wx', 0o600);
    try { await handle.writeFile(JSON.stringify({ schemaVersion: 1, startedAt: this._now() })); await handle.sync(); } finally { await handle.close(); }
    await fs.promises.rename(temp, this._markerPath); this._advisoryRecovery = true;
  }
  async _clearMarker() { await fs.promises.unlink(this._markerPath).catch(error => { if (error.code !== 'ENOENT') throw error; }); this._advisoryRecovery = false; }
  async startMonitoring(options = {}) {
    if (!options || typeof options !== 'object' || Array.isArray(options) || Object.keys(options).some(k => !['shieldScope'].includes(k))) throw new TypeError('Invalid protection startup option');
    const shieldScope = options.shieldScope ?? this._preferences.shieldScope;
    return this._start({ shieldScope, recoverOnly: false, requestElevation: true, automatic: false });
  }
  async recoverPreviousSession({ requestElevation = true } = {}) {
    if (typeof requestElevation !== 'boolean') throw new TypeError('Invalid recovery setup option');
    return this._start({ shieldScope: 'none', recoverOnly: true, requestElevation, automatic: false });
  }
  async _start({ shieldScope = 'all', recoverOnly = false, requestElevation = false, automatic = false } = {}) {
    if (!model.SHIELD_SCOPES.includes(shieldScope)) throw new TypeError('Invalid protection shield scope');
    if (this._disposed || this._session || this._state.state === 'starting') return this.status();
    if (this._platform !== 'win32') return this.refresh();
    const generation = ++this._generation;
    this._set({ state: 'starting', code: 'PROTECTION_STARTING', permissionRequired: true, error: null, bootstrapDiagnostic: null });
    let directory, output, control, ownedSession, launcherAttempted = false;
    let startupStage = 'preferences';
    const hadRecovery = this._advisoryRecovery;
    try {
      if (!recoverOnly) await this.setPreferences({ enabled: true, shieldScope });
      startupStage = 'service';
      if (!(await this._ensureService({ requestElevation, automatic }))) return this.status();
      if (generation !== this._generation || this._disposed) return this.status();
      startupStage = 'directory'; await fs.promises.mkdir(this._dataDir, { recursive: true });
      const parent = await fs.promises.lstat(this._dataDir);
      if (parent.isSymbolicLink() || !parent.isDirectory()) throw new Error('Unsafe protection directory');
      directory = await fs.promises.mkdtemp(path.join(this._dataDir, 'protection-'));
      output = await fs.promises.open(path.join(directory, 'state.json'), 'wx+', 0o600);
      control = await fs.promises.open(path.join(directory, 'control.json'), 'wx+', 0o600);
      const nonce = crypto.randomBytes(16).toString('hex');
      startupStage = 'prepare';
      const prepared = parseJsonOutput(await this._run(collectorScript({ mode: 'prepare', directory, parentPid: process.pid }), { plain: true, timeoutMs: 10000 }));
      if (!/^\d+:\d+:\d+$/.test(prepared.outputIdentity || '') || !/^\d+:\d+:\d+$/.test(prepared.controlIdentity || '') || !/^\d{10,20}$/.test(prepared.parentTicks || '')) throw new Error('Invalid prepared collector');
      if (generation !== this._generation || this._disposed) throw new Error('Cancelled');
      const addresses = this._protected();
      const config = { mode: recoverOnly ? 'recover' : 'monitor', nonce, directory, shieldScope, parentPid: process.pid, parentTicks: prepared.parentTicks,
        outputIdentity: prepared.outputIdentity, controlIdentity: prepared.controlIdentity,
        protectedAddresses: (Array.isArray(addresses) ? addresses : []).slice(0, 32).map(model.address).filter(Boolean) };
      startupStage = 'marker'; await this._writeMarker();
      ownedSession = { nonce, directory, output, control, shieldScope, stopping: false, block: null, awaitingUac: true, awaitingFirstState: true }; this._session = ownedSession;
      await this._writeControl();
      this._timer = setInterval(() => {
        // Lease liveness does not wait for SCM/pipe status or event-log reads.
        // Cancellation changes stopping before queued heartbeats can commit.
        if (this._session && !this._session.stopping) void this._writeControl({ heartbeat: true }).catch(() => {});
        if (!this._session?.awaitingUac) void this.refresh();
      }, 3000); this._timer.unref?.();
      startupStage = 'launch'; launcherAttempted = true;
      const launched = this._broker ? await this._broker.launch(config) : parseJsonOutput(await this._run(launchScript(config), { timeoutMs: 60000, plain: true }));
      if (!launched || (launched.launched !== true && !(launched.launched === false && launched.denied === true && launched.uncertain !== true))) throw new Error('Uncertain protection launcher result');
      if (launched.launched !== true) {
        clearInterval(this._timer); this._timer = null; if (!hadRecovery) await this._clearMarker();
        await this._releaseSession();
        if (hadRecovery) return this._set({ state: 'recovery-required', code: 'PROTECTION_RECOVERY_REQUIRED', recoveryStatus: 'required', permissionRequired: true, error: 'Administrator recovery was not approved. Prior protection changes may still exist.' });
        return this._set({ state: 'permission-required', code: 'PROTECTION_PERMISSION_REQUIRED', permissionRequired: true, error: 'Windows administrator approval was not granted.' });
      }
      if (generation !== this._generation || this._disposed) { if (this._session) { this._session.stopping = true; await this._writeControl(); } return this.status(); }
      if (this._session) this._session.awaitingUac = false;
      startupStage = 'ready';
      // Read the same collector snapshot the UI will use. Startup remains visible until
      // actual audit/firewall evidence arrives; launching a helper is not protection.
      for (let i = 0; i < 30; i++) {
        await this._wait(500); await this.refresh();
        if (this._state.state === 'monitoring' || this._state.state === 'error' || this._state.state === 'stopped') break;
      }
      if (this._session === ownedSession && this._state.state !== 'monitoring') throw new Error('Collector did not confirm active protection before the startup deadline');
      return this.status();
    } catch (error) {
      if (!this._state.bootstrapDiagnostic) this._state.bootstrapDiagnostic = model.sanitizeBootstrapDiagnostic({ stage: startupStage, code: 'APPLICATION_STAGE_FAILED',
        exceptionType: error?.name, nativeCode: Number.isInteger(error?.errno) ? error.errno : null });
      if (this._broker && typeof error?.code === 'string' && /^SERVICE_[A-Z_]{1,64}$/.test(error.code)) this._serviceStatus = { ...this._serviceStatus, ready: false, code: error.code };
      if (launcherAttempted && ownedSession && this._session === ownedSession) {
        // Start-Process may already have launched the elevated child even when
        // the unelevated launcher times out or loses its acknowledgement. Stop
        // renewal immediately; do not keep an unobserved policy session alive.
        clearInterval(this._timer); this._timer = null;
        ownedSession.awaitingUac = false; ownedSession.stopping = true;
        await this._writeControl().catch(() => {});
        for (let i = 0; i < 12 && this._session === ownedSession; i++) {
          await this._wait(500); await this.refresh();
        }
        if (this._session === ownedSession) await this._releaseSession({ removeFiles: false });
        if (generation !== this._generation || this._disposed) return this.status();
        if (!this._advisoryRecovery && this._state.recoveryStatus === 'none') return this.status();
        return this._set({ state: 'recovery-required', code: 'PROTECTION_RECOVERY_REQUIRED', recoveryStatus: 'required', permissionRequired: true,
          error: 'Windows did not confirm the protection launch or cleanup. Lease renewal has stopped. Recover previous changes with administrator approval.' });
      }
      if (!launcherAttempted && this._session) {
        clearInterval(this._timer); this._timer = null; await this._releaseSession();
        if (!hadRecovery) await this._clearMarker().catch(() => {});
      }
      if (!this._session) {
        await output?.close().catch(() => {}); await control?.close().catch(() => {});
        if (directory) await this._removeOwnedDirectory(directory);
      }
      if (generation !== this._generation || this._disposed) return this.status();
      return this._set({ state: 'error', code: 'PROTECTION_START_FAILED', error: 'Windows protection could not start. Firewall enforcement has not been verified.' });
    }
  }
  async _removeOwnedDirectory(directory) {
    const resolved = path.resolve(directory);
    if (path.dirname(resolved) !== path.resolve(this._dataDir) || !/^protection-[A-Za-z0-9]+$/.test(path.basename(resolved))) return;
    // No recursive delete; remove only our two known regular IPC files and empty directory.
    for (const name of ['state.json', 'control.json']) await fs.promises.unlink(path.join(resolved, name)).catch(() => {});
    await fs.promises.rmdir(resolved).catch(() => {});
  }
  async _releaseSession({ removeFiles = true } = {}) {
    const s = this._session; this._session = null;
    if (!s) return;
    await s.output.close().catch(() => {}); await s.control.close().catch(() => {}); if (removeFiles) await this._removeOwnedDirectory(s.directory);
  }
  async stopMonitoring({ preservePreference = false } = {}) {
    if (typeof preservePreference !== 'boolean') throw new TypeError('Invalid protection stop option');
    if (!preservePreference) await this.setPreferences({ enabled: false });
    ++this._generation; clearInterval(this._timer); this._timer = null; this._traceAbort?.abort();
    if (!this._session) {
      if (this._advisoryRecovery || this._state.recoveryStatus === 'required' || this._state.state === 'error') return this.status();
      return this._set({ ...initialState(), checkedAt: this._state.checkedAt, firewallProfiles: this._state.firewallProfiles, activeProfiles: this._state.activeProfiles,
        firewallServiceRunning: this._state.firewallServiceRunning, firewallPolicyEffective: this._state.firewallPolicyEffective, allProfilesShield: this._state.allProfilesShield,
        auditEnabled: this._state.auditEnabled, auditPolicyFlags: this._state.auditPolicyFlags, auditBaselineFlags: this._state.auditBaselineFlags, recoveryStatus: this._state.recoveryStatus });
    }
    this._session.stopping = true;
    this._set({ state: 'stopping', code: 'PROTECTION_STOPPING', error: null });
    await this._writeControl().catch(() => {});
    for (let i = 0; i < 12 && this._session; i++) {
      await this._wait(500); await this.refresh();
      if (this._state.state === 'stopped') { await this._releaseSession(); return this.status(); }
    }
    // Stop renewing the lease. A late/stalled elevated child must restore its journal
    // and exit after 25 seconds; keep files rather than asserting unobserved cleanup.
    return this._set({ state: 'stopping', code: 'PROTECTION_STOP_PENDING', error: 'Waiting for the Windows collector to restore its changes.' });
  }
  async blockObservedSource(eventId) {
    const e = this._state.events.find(v => v.id === eventId);
    if (!e || !e.publicSource || !this._session || this._session.stopping || this.status().state !== 'monitoring' || e.at < this._now() - 120000) throw new Error('This source cannot be blocked from the current evidence.');
    const protectedAddresses = this._protected();
    if (Array.isArray(protectedAddresses) && protectedAddresses.map(model.address).includes(e.source)) throw new Error('This address is required by the current VPN connection.');
    const requestId = crypto.randomBytes(12).toString('hex');
    this._session.block = { eventId: e.id, requestId }; await this._writeControl();
    for (let i = 0; i < 12; i++) {
      await this._wait(500); await this.refresh();
      const ack = this._state.lastCommand;
      if (ack?.id === requestId) {
        if (ack.result !== 'blocked') throw new Error('Windows did not confirm a block for this source.');
        const rule = this._state.rules.find(r => r.source === e.source);
        if (!rule) throw new Error('Windows did not report an enforced rule for this source.');
        return { blocked: true, source: e.source, expiresAt: rule.expiresAt };
      }
      if (!this._session || this._session.stopping) break;
    }
    throw new Error('The block request was sent, but Windows has not acknowledged it. Refresh protection to check its result.');
  }
  async trace(eventId) {
    const event = this._state.events.find(v => v.id === eventId);
    if (!event) throw new Error('Choose a currently observed source.');
    const base = { eventId, source: event.source, status: 'local', network: null, country: null, reverseDns: null,
      at: this._now(), attribution: 'network-registration-only' };
    if (!event.publicSource) { this._set({ trace: base }); return base; }
    const route = this._route();
    if (route.active && (!route.verified || !Number.isInteger(route.port) || route.port < 1 || route.port > 65535)) {
      const result = { ...base, status: 'unavailable', code: 'TRACE_VPN_ROUTE_UNVERIFIED' }; this._set({ trace: result }); return result;
    }
    this._traceAbort?.abort(); const abort = new AbortController(); this._traceAbort = abort;
    const agent = route.active ? this._agentFactory(`http://127.0.0.1:${route.port}`) : null;
    const timer = setTimeout(() => abort.abort(), 8000); timer.unref?.();
    const generation = this._generation;
    try {
      // No system DNS lookup: it would bypass the chosen proxy. A test/integration
      // adapter may supply a route-aware reverse resolver; production omits it.
      const reverse = Promise.race([Promise.resolve().then(() => this._reverse ? this._reverse(event.source, { signal: abort.signal, dispatcher: agent }) : []), new Promise(resolve => abort.signal.addEventListener('abort', () => resolve([]), { once: true }))])
        .then(v => Array.isArray(v) ? text(v.find(s => typeof s === 'string' && /^[a-zA-Z0-9.-]{1,253}$/.test(s)), 253) : null).catch(() => null);
      const routedFetch = (url, options) => this._fetch(url, { ...options, ...(agent ? { dispatcher: agent } : {}) });
      const [rdap, reverseDns] = await Promise.all([registryTrace(event.source, { fetch: routedFetch, signal: abort.signal }).catch(() => null), reverse]);
      const result = { ...base, ...(rdap || {}), reverseDns, status: rdap ? 'available' : reverseDns ? 'partial' : 'unavailable', at: this._now() };
      if (generation === this._generation && !this._disposed && this._traceAbort === abort) this._set({ trace: result });
      return result;
    } finally { clearTimeout(timer); if (this._traceAbort === abort) this._traceAbort = null; await agent?.close?.().catch(() => {}); }
  }
  async stop() {
    await this.stopMonitoring({ preservePreference: true }); this._disposed = true; this._traceAbort?.abort();
    // If restoration is pending, closing handles does not terminate the elevated
    // collector: its own parent identity + lease expiry still perform cleanup.
    if (this._session) { const s = this._session; this._session = null; await s.output.close().catch(() => {}); await s.control.close().catch(() => {}); }
    await this._broker?.stop?.();
  }
}

module.exports = { WindowsProtection, createWindowsProtection: options => new WindowsProtection(options), collectorScript, launchScript, runProtectionScript,
  registryTrace, readBoundedJson, RDAP_ORIGINS, DEFAULT_PREFERENCES, PREFERENCE_FIELDS, validatePreferencePatch, ...model };
