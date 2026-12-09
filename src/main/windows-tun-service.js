'use strict';

// Unprivileged client of the fixed Windows capture service. Provider nodes,
// credentials and native configuration are deliberately absent from this API.
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn } = require('node:child_process');
const tunContract = require('../shared/windows-tun-contract.json');
const { normalizeSplit } = require('./split');
const { runServicePowerShell } = require('./protection-service');
const { parseJsonOutput } = require('./sysproxy');

const RPC = Object.freeze(tunContract.rpc);
const ACTIONS = Object.freeze([...RPC.actions]);
const PHASES = Object.freeze([...RPC.phases]);
const CAPTURE_MODES = Object.freeze([...tunContract.captureModes]);
const digest = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const safeCode = value => typeof value === 'string' && /^[A-Z][A-Z0-9_]{1,80}$/.test(value);
class WindowsTunError extends Error {
  constructor(code, message = code) { super(message); this.code = code; }
}
const need = (value, code) => { if (!value) throw new WindowsTunError(code); };

function policyForTun(value) {
  need(value && typeof value === 'object' && !Array.isArray(value), 'TUN_POLICY_INVALID');
  need(Object.keys(value).length === tunContract.policyFields.length && tunContract.policyFields.every(key => Object.hasOwn(value, key)), 'TUN_POLICY_FIELDS');
  need(typeof value.globalMode === 'boolean', 'TUN_POLICY_INVALID');
  const normalized = normalizeSplit(value);
  need(normalized.errors.length === 0, 'TUN_POLICY_INVALID');
  return Object.fromEntries(tunContract.policyFields.map(key => [key, key === 'globalMode' ? value.globalMode : normalized.values[key]]));
}

function regularBytes(file, maximum) {
  const stat = fs.lstatSync(file);
  need(stat.isFile() && !stat.isSymbolicLink() && stat.size > 0 && stat.size <= maximum, 'TUN_PAYLOAD_FILE_INVALID');
  return fs.readFileSync(file);
}
function loadPayload(directory) {
  const bytes = regularBytes(path.join(directory, 'service-manifest.json'), 32768);
  let manifest; try { manifest = JSON.parse(bytes.toString('utf8')); } catch { throw new WindowsTunError('TUN_MANIFEST_INVALID'); }
  need(manifest.protocolVersion === RPC.protocolVersion && manifest.serviceVersion === RPC.serviceVersion,
    'TUN_MANIFEST_VERSION');
  need(manifest.serviceFile === 'AutopilotTunService.exe' && manifest.clientFile === 'AutopilotTunClient.exe', 'TUN_MANIFEST_INVALID');
  for (const [name, field] of [
    ['AutopilotTunService.exe', 'serviceHash'], ['AutopilotTunClient.exe', 'clientHash'],
    ['windows-tun-contract.json', 'contractHash'], ['product-contract.json', 'productContractHash'],
    ['geoip.metadb', 'geoipHash'],
    ['service-setup.ps1', 'setupSourceHash'],
  ]) {
    need(/^[a-f0-9]{64}$/.test(manifest[field] || ''), 'TUN_MANIFEST_INVALID');
    need(digest(regularBytes(path.join(directory, name), name.endsWith('.metadb') ? 32 * 1024 * 1024 : 4 * 1024 * 1024)) === manifest[field], 'TUN_PAYLOAD_HASH_MISMATCH');
  }
  const installedContract = regularBytes(path.join(directory, 'windows-tun-contract.json'), 32768);
  let parsed; try { parsed = JSON.parse(installedContract.toString('utf8')); } catch { throw new WindowsTunError('TUN_CONTRACT_INVALID'); }
  need(JSON.stringify(parsed) === JSON.stringify(tunContract), 'TUN_CONTRACT_MISMATCH');
  return { directory, manifest, manifestSha256: digest(bytes), client: path.join(directory, manifest.clientFile), setup: path.join(directory, 'service-setup.ps1') };
}

async function elevateInstalledSetup({ script, config }) {
  need(typeof script === 'string' && path.isAbsolute(script) && path.basename(script) === 'service-setup.ps1', 'TUN_SETUP_PATH');
  const payload = Buffer.from(JSON.stringify(config), 'utf8').toString('base64');
  need(payload.length <= 8192, 'TUN_SETUP_CONFIG_SIZE');
  const quote = value => "'" + value.replace(/'/g, "''") + "'";
  const child = `& ${quote(script)} -ConfigBase64 '${payload}'`;
  const encoded = Buffer.from(child, 'utf16le').toString('base64');
  const parent = `$ErrorActionPreference='Stop';try{$p=Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand','${encoded}') -PassThru;@{launched=$true;pid=$p.Id}|ConvertTo-Json -Compress}` +
    `catch{$e=$_.Exception;$denied=$false;while($e){if($e -is [ComponentModel.Win32Exception] -and $e.NativeErrorCode -eq 1223){$denied=$true};$e=$e.InnerException};@{launched=$false;denied=$denied;uncertain=(!$denied)}|ConvertTo-Json -Compress}`;
  try { return parseJsonOutput(await runServicePowerShell(parent)); }
  catch { throw new WindowsTunError('TUN_ADMIN_SETUP_UNCERTAIN'); }
}

function invokeClient(file, input, { timeoutMs = 12000, spawnImpl = spawn } = {}) {
  const body = Buffer.from(JSON.stringify(input), 'utf8');
  need(body.length > 0 && body.length <= RPC.maxRequestBytes, 'TUN_REQUEST_SIZE');
  return new Promise((resolve, reject) => {
    let child, output = [], outputBytes = 0, errorBytes = 0, finished = false;
    const complete = (error, value) => {
      if (finished) return; finished = true; clearTimeout(timer);
      if (error) { try { child?.kill(); } catch {} reject(error); } else resolve(value);
    };
    const timer = setTimeout(() => complete(new WindowsTunError('TUN_CLIENT_TIMEOUT')), timeoutMs);
    try { child = spawnImpl(file, ['--call'], { windowsHide: true, shell: false, stdio: ['pipe', 'pipe', 'pipe'], cwd: path.dirname(file) }); }
    catch { complete(new WindowsTunError('TUN_CLIENT_START_FAILED')); return; }
    child.once('error', () => complete(new WindowsTunError('TUN_CLIENT_START_FAILED')));
    child.stdout.on('data', chunk => {
      outputBytes += chunk.length;
      if (outputBytes > RPC.maxResponseBytes) { complete(new WindowsTunError('TUN_RESPONSE_SIZE')); return; }
      output.push(Buffer.from(chunk));
    });
    child.stderr.on('data', chunk => { errorBytes += chunk.length; if (errorBytes > 32768) complete(new WindowsTunError('TUN_CLIENT_OUTPUT_LIMIT')); });
    child.once('close', code => {
      if (finished) return;
      let result; try { result = JSON.parse(Buffer.concat(output).toString('utf8').replace(/^\uFEFF/, '').trim()); }
      catch { complete(new WindowsTunError('TUN_CLIENT_RESPONSE_INVALID')); return; }
      if (code !== 0 || result?.ok !== true) { complete(new WindowsTunError(safeCode(result?.code) ? result.code : 'TUN_CLIENT_FAILED')); return; }
      complete(null, result);
    });
    child.stdin.on('error', () => complete(new WindowsTunError('TUN_CLIENT_PIPE_FAILED')));
    child.stdin.end(body);
  });
}

function statusValue(value, expected) {
  need(value?.ok === true && value.protocolVersion === RPC.protocolVersion && value.serviceVersion === RPC.serviceVersion,
    'TUN_SERVICE_PROTOCOL');
  need(value.manifestSha256 === expected.manifestSha256 && Number.isSafeInteger(value.pid) && value.pid > 0, 'TUN_SERVICE_IDENTITY');
  need(PHASES.includes(value.phase) && typeof value.cleanupPending === 'boolean' && typeof value.restorationVerified === 'boolean', 'TUN_SERVICE_STATUS');
  const result = { installed: true, ready: true, state: value.phase, phase: value.phase, pid: value.pid,
    sessionId: typeof value.sessionId === 'string' && /^[a-f0-9]{32}$/.test(value.sessionId) ? value.sessionId : null,
    capturePid: Number.isSafeInteger(value.capturePid) && value.capturePid > 0 ? value.capturePid : null,
    backendPid: Number.isSafeInteger(value.backendPid) && value.backendPid > 0 ? value.backendPid : null,
    backendPort: Number.isInteger(value.backendPort) && value.backendPort >= 1024 && value.backendPort <= 65535 ? value.backendPort : null,
    cleanupPending: value.cleanupPending, restorationVerified: value.restorationVerified,
    cleanupOutcome: typeof value.cleanupOutcome === 'string' && /^[a-z0-9-]{1,96}$/.test(value.cleanupOutcome) ? value.cleanupOutcome : null,
    covered: value.phase === 'running' && value.cleanupPending === false,
    code: safeCode(value.code) ? value.code : null };
  if (value.traffic && ['downloadTotal', 'uploadTotal', 'sampledAtMs'].every(key => Number.isSafeInteger(value.traffic[key]) && value.traffic[key] >= 0)) {
    result.traffic = Object.fromEntries(['downloadTotal', 'uploadTotal', 'sampledAtMs'].map(key => [key, value.traffic[key]]));
  }
  if (value.phase === 'running') need(result.capturePid !== null && result.backendPid !== null && result.backendPort !== null && result.sessionId !== null, 'TUN_RUNNING_STATE_INCOMPLETE');
  return result;
}

class WindowsTunService {
  constructor({ dataDir, assetRoot, parentPid = process.pid, platform = process.platform, call, payloadLoader = loadPayload, elevate = elevateInstalledSetup,
    now = Date.now, wait = delay } = {}) {
    need(typeof dataDir === 'string' && path.isAbsolute(dataDir) && path.basename(dataDir) === 'tun', 'TUN_DATA_DIRECTORY');
    need(typeof assetRoot === 'string' && path.isAbsolute(assetRoot), 'TUN_ASSET_DIRECTORY');
    Object.assign(this, { dataDir, assetRoot, parentPid, platform, now, wait, elevate });
    this.loadPayload = () => payloadLoader(this.assetRoot);
    this.call = call || ((input, timeoutMs) => invokeClient(this.loadPayload().client, input, { timeoutMs }));
    this._identityWork = null; this._ensureWork = null; this._sessionId = null; this._stopped = false;
    this._revision = 0; this._statusSequence = 0;
    this._last = { installed: false, ready: false, state: 'missing', phase: 'stopped', covered: false, cleanupPending: false, code: 'TUN_SERVICE_NOT_INSTALLED' };
  }
  identity() {
    if (!this._identityWork) this._identityWork = this.call({ action: 'identity', parentPid: this.parentPid }).then(value => {
      need(value?.ok === true && value.protocolVersion === RPC.protocolVersion && value.parentPid === this.parentPid &&
        typeof value.parentTicks === 'string' && /^[0-9]{10,20}$/.test(value.parentTicks) &&
        /^S-\d-(?:\d+-){1,14}\d+$/.test(value.userSid || '') && /^[a-f0-9]{16}$/.test(value.sidHash || '') &&
        value.serviceName === `AutopilotTun_${value.sidHash}` && value.pipeName === value.serviceName, 'TUN_CLIENT_IDENTITY');
      return value;
    }).catch(error => { this._identityWork = null; throw error; });
    return this._identityWork;
  }
  async _request(action, config) {
    need(!this._stopped && ACTIONS.includes(action), 'TUN_REQUEST_UNAVAILABLE');
    const request = { protocolVersion: RPC.protocolVersion, requestId: crypto.randomBytes(12).toString('hex'), action, ...(config ? { config } : {}) };
    return this.call({ action: 'request', parentPid: this.parentPid, request },
      ['start', 'update', 'stop'].includes(action) ? 50000 : 12000);
  }
  async status() {
    if (this.platform !== 'win32') return (this._last = { ...this._last, ready: false, state: 'unavailable', covered: false, code: 'TUN_WINDOWS_REQUIRED' });
    const revision = this._revision, sequence = ++this._statusSequence;
    const save = value => {
      if (revision !== this._revision || sequence !== this._statusSequence) return this.snapshot();
      // The authenticated broker has finished this generation, including its
      // ownership cleanup. Its old nonce is intentionally no longer startable.
      if (value.ready && ['stopped', 'error'].includes(value.phase) && value.sessionId === null &&
          value.capturePid === null && value.cleanupPending === false) this._sessionId = null;
      return (this._last = value);
    };
    try {
      const payload = this.loadPayload(); await this.identity();
      const query = await this.call({ action: 'query', parentPid: this.parentPid, wake: false });
      need(query?.ok === true && typeof query.installed === 'boolean', 'TUN_SERVICE_QUERY');
      if (!query.installed) return save({ ...this._last, installed: false, ready: false, state: 'missing', covered: false, code: 'TUN_SERVICE_NOT_INSTALLED' });
      if (query.serviceState !== 4) return save({ ...this._last, installed: true, ready: false, state: 'stopped', covered: false, code: 'TUN_SERVICE_STOPPED' });
      const response = statusValue(await this._request('status'), payload);
      need(response.pid === query.pid, 'TUN_SERVICE_SERVER_CHANGED');
      return save(response);
    } catch (error) {
      return save({ ...this._last, ready: false, covered: false, state: error?.code === 'TUN_SERVICE_IDENTITY' ? 'outdated' : 'unavailable', code: safeCode(error?.code) ? error.code : 'TUN_SERVICE_UNAVAILABLE' });
    }
  }
  snapshot() { return structuredClone(this._last); }
  async underlay() {
    need(this.platform === 'win32', 'TUN_WINDOWS_REQUIRED');
    const value = await this.call({ action: 'underlay', parentPid: this.parentPid });
    need(value?.ok === true && value.protocolVersion === RPC.protocolVersion &&
      typeof value.interfaceName === 'string' && value.interfaceName.length > 0 && value.interfaceName.length <= 256 &&
      !/[\x00-\x1f\x7f]/.test(value.interfaceName) && Number.isSafeInteger(value.interfaceIndex) && value.interfaceIndex > 0 &&
      typeof value.luid === 'string' && /^[0-9]{1,20}$/.test(value.luid), 'TUN_UNDERLAY_UNAVAILABLE');
    return { interfaceName: value.interfaceName, interfaceIndex: value.interfaceIndex, luid: value.luid,
      key: `${value.interfaceIndex}:${value.luid}:${value.interfaceName}` };
  }
  async backendIdentity({ backendPid, backendPort }) {
    need(Number.isSafeInteger(backendPid) && backendPid > 0 && Number.isInteger(backendPort) && backendPort >= 1024 && backendPort <= 65535,
      'TUN_BACKEND_IDENTITY');
    const value = await this.call({ action: 'backend', parentPid: this.parentPid, backendPid, backendPort });
    need(value?.ok === true && value.protocolVersion === RPC.protocolVersion && value.pid === backendPid && value.port === backendPort &&
      typeof value.ticks === 'string' && /^[0-9]{10,20}$/.test(value.ticks), 'TUN_BACKEND_IDENTITY');
    return { pid: backendPid, port: backendPort, ticks: value.ticks };
  }
  async inspect({ domain, sourcePort }) {
    need(this._sessionId && this._last.covered === true, 'TUN_ROUTE_UNAVAILABLE');
    need(typeof domain === 'string' && domain.length <= 253 && /^[a-z0-9.-]+$/.test(domain) &&
      Number.isInteger(sourcePort) && sourcePort >= 1024 && sourcePort <= 65535, 'TUN_ROUTE_REQUEST');
    const sessionId = this._sessionId, identity = await this.identity();
    const value = await this._request('inspect', { sessionId, parentPid: this.parentPid, parentTicks: identity.parentTicks, domain, sourcePort });
    need(value?.ok === true && value.protocolVersion === RPC.protocolVersion && value.domain === domain &&
      ['DIRECT', 'VPN'].includes(value.actual) && Number.isSafeInteger(value.checkedAtMs) && value.checkedAtMs > 0 &&
      sessionId === this._sessionId && this._last.covered === true, 'TUN_ROUTE_RESPONSE');
    return { domain, actual: value.actual, checkedAtMs: value.checkedAtMs };
  }
  async ensureInstalled({ requestElevation = false } = {}) {
    need(typeof requestElevation === 'boolean', 'TUN_SETUP_OPTION');
    if (!this._ensureWork) this._ensureWork = this._ensure(requestElevation).finally(() => { this._ensureWork = null; });
    return this._ensureWork;
  }
  async _ensure(requestElevation) {
    const current = await this.status();
    if (current.code === 'CLIENT_DIRECT_PARENT_REQUIRED') {
      throw new WindowsTunError('TUN_INSTALLER_REQUIRED',
        'Whole-device VPN requires the installed Autopilot app. Run Autopilot’s Windows installer, then open the installed app and start VPN.');
    }
    if (current.ready) return current;
    if (current.state === 'stopped' && current.installed) {
      await this.call({ action: 'query', parentPid: this.parentPid, wake: true });
      for (let attempt = 0; attempt < 20; attempt++) { await this.wait(250); const next = await this.status(); if (next.ready) return next; }
      throw new WindowsTunError('TUN_SERVICE_START_TIMEOUT');
    }
    need(requestElevation, 'TUN_ADMIN_SETUP_REQUIRED');
    need(typeof this.elevate === 'function', 'TUN_SETUP_TRANSPORT_UNAVAILABLE');
    const payload = this.loadPayload(), identity = await this.identity();
    await fsp.mkdir(this.dataDir, { recursive: true });
    const stat = await fsp.lstat(this.dataDir); need(stat.isDirectory() && !stat.isSymbolicLink(), 'TUN_STAGE_PATH');
    const directory = await fsp.mkdtemp(path.join(this.dataDir, 'service-setup-'));
    const receipt = path.join(directory, 'setup-state.json');
    let handle = await fsp.open(receipt, 'wx+', 0o600);
    try {
      await handle.sync();
      // The compiled client opens this empty receipt with a no-write sharing
      // pin. Release our creation handle before that exclusive identity check.
      // Polling uses readFile; administrator setup retains the returned file ID.
      await handle.close(); handle = null;
      const prepared = await this.call({ action: 'prepare', parentPid: this.parentPid, directory });
      need(/^\d+:\d+:\d+$/.test(prepared?.receiptIdentity || ''), 'TUN_SETUP_RECEIPT_IDENTITY');
      const config = { protocolVersion: RPC.protocolVersion, serviceVersion: RPC.serviceVersion, userSid: identity.userSid,
        userDataRoot: path.dirname(this.dataDir), parentPid: this.parentPid, parentTicks: identity.parentTicks,
        directory, receiptIdentity: prepared.receiptIdentity, expectedManifestSha256: payload.manifestSha256 };
      const launched = await this.elevate({ script: payload.setup, config });
      need(launched?.launched === true, launched?.denied === true ? 'TUN_ADMIN_SETUP_CANCELLED' : 'TUN_ADMIN_SETUP_UNCERTAIN');
      const end = this.now() + 90000;
      while (this.now() < end) {
        let value; try { value = JSON.parse(await fsp.readFile(receipt, 'utf8')); } catch {}
        if (value?.state === 'failed') throw new WindowsTunError(safeCode(value.code) ? value.code : 'TUN_ADMIN_SETUP_FAILED');
        if (value?.state === 'complete' && value.code === 'SERVICE_SETUP_COMPLETE') {
          this._identityWork = null;
          const ready = await this.status(); need(ready.ready, ready.code || 'TUN_SETUP_NOT_READY'); return ready;
        }
        await this.wait(250);
      }
      throw new WindowsTunError('TUN_ADMIN_SETUP_TIMEOUT');
    } finally { if (handle) await handle.close(); }
  }
  async start({ backendPid, backendTicks, backendPort, policy, sessionId } = {}) {
    need(this._last.ready === true, 'TUN_SERVICE_NOT_READY');
    this._revision++;
    const identity = await this.identity();
    need(Number.isSafeInteger(backendPid) && backendPid > 0 &&
      Number.isInteger(backendPort) && backendPort >= 1024 && backendPort <= 65535, 'TUN_BACKEND_IDENTITY');
    if (backendTicks === undefined) {
      backendTicks = (await this.backendIdentity({ backendPid, backendPort })).ticks;
    }
    need(typeof backendTicks === 'string' && /^[0-9]{10,20}$/.test(backendTicks), 'TUN_BACKEND_IDENTITY');
    const next = sessionId || this._sessionId || crypto.randomBytes(16).toString('hex');
    need(typeof next === 'string' && /^[a-f0-9]{32}$/.test(next) && (!this._sessionId || this._sessionId === next), 'TUN_SESSION_ID');
    const normalizedPolicy = policyForTun(policy);
    // A lost Start reply does not prove the service acquired the lease. Start is
    // idempotent for the same live lease; Update requires that lease to exist.
    const action = this._last.sessionId === next && ['starting', 'running', 'paused'].includes(this._last.phase) ? 'update' : 'start';
    // Retain the intended lease even if a reply is lost after the service starts
    // capture, so Stop can still address exactly that owned session.
    this._sessionId = next;
    try {
      const value = statusValue(await this._request(action, {
        sessionId: next, parentPid: this.parentPid, parentTicks: identity.parentTicks,
        backendPid, backendTicks, backendPort, policy: normalizedPolicy,
      }), this.loadPayload());
      need(value.sessionId === next, 'TUN_SESSION_CHANGED');
      this._last = value; return value;
    } catch (error) {
      this._last = { ...this._last, state: 'unavailable', ready: false, covered: false, code: error?.code || 'TUN_START_UNCERTAIN' };
      throw error;
    }
  }
  async stop() {
    const stopId = this._sessionId || (this._last.ready && this._last.phase === 'error' &&
      !this._last.cleanupPending && this._last.capturePid === null ? crypto.randomBytes(16).toString('hex') : null);
    if (!stopId) return this.snapshot();
    this._revision++;
    const identity = await this.identity();
    try {
      const value = statusValue(await this._request('stop', { sessionId: stopId, parentPid: this.parentPid, parentTicks: identity.parentTicks }), this.loadPayload());
      this._last = value;
      if (!value.cleanupPending && value.phase === 'stopped') this._sessionId = null;
      return value;
    } catch (error) {
      this._last = { ...this._last, state: 'unavailable', ready: false, covered: false, code: error?.code || 'TUN_STOP_UNCERTAIN' };
      throw error;
    }
  }
  async dispose() { try { await this.stop(); } finally { this._stopped = true; } }
}

module.exports = { WindowsTunService, WindowsTunError, policyForTun, statusValue, invokeClient, loadPayload, elevateInstalledSetup, CAPTURE_MODES, ACTIONS, PHASES };
