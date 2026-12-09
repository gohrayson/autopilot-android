'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const zlib = require('node:zlib');
const { execFile } = require('node:child_process');
const { parseJsonOutput } = require('./sysproxy');
const { SHIELD_SCOPES } = require('./protection/model');

const PROTOCOL_VERSION = 1, SERVICE_VERSION = '1.0.0';
const SERVICE_STATES = Object.freeze(['missing', 'stopped', 'ready', 'outdated', 'unavailable']);
const LAUNCH_KEYS = Object.freeze(['mode', 'nonce', 'directory', 'shieldScope', 'parentPid', 'parentTicks', 'outputIdentity', 'controlIdentity', 'protectedAddresses']);
const SYSTEM_MODULES = Object.freeze(['Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management']);
const SYSTEM_MODULE_PRELUDE = SYSTEM_MODULES.map(name => `Import-Module ($PSHOME+'\\Modules\\${name}\\${name}.psd1') -ErrorAction Stop;`).join('');
const hash = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
class ProtectionServiceError extends Error {
  constructor(code) { super(code === 'SERVICE_SETUP_DENIED' ? 'Windows administrator approval was not granted.'
    : code === 'SERVICE_PAYLOAD_OUTDATED' ? 'The protected Windows component needs an administrator-approved update.'
      : 'The protected Windows component could not be verified.'); this.code = code; this.name = 'ProtectionServiceError'; }
}
function quoteWindowsArgument(value) {
  if (!value.length) return '""';
  if (!/[ \t"]/.test(value)) return value;
  return '"' + value.replace(/(\\*)"/g, '$1$1\\"').replace(/(\\+)$/, '$1$1') + '"';
}
function serializedWindowsCommandLength(executable, args) { return [executable, ...args].map(quoteWindowsArgument).join(' ').length + 1; }
function runServicePowerShell(script, { plain = false, timeoutMs = 12000 } = {}) {
  if (typeof script !== 'string' || !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) return Promise.reject(new TypeError('Invalid protected component command'));
  const ps = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32/WindowsPowerShell/v1.0/powershell.exe');
  const args = ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', plain ? '-Command' : '-EncodedCommand', plain ? script : Buffer.from(script, 'utf16le').toString('base64')];
  if (serializedWindowsCommandLength(ps, args) > 32767) return Promise.reject(new ProtectionServiceError('SERVICE_COMMAND_SIZE'));
  return new Promise((resolve, reject) => execFile(ps, args,
    { windowsHide: true, timeout: timeoutMs, encoding: 'utf8', maxBuffer: 1024 * 1024 }, (error, stdout) => error ? reject(new ProtectionServiceError(plain ? 'SERVICE_LAUNCH_UNCERTAIN' : 'SERVICE_IO_FAILED')) : resolve(stdout)));
}
function sidIdentity(value) {
  if (!value || typeof value.sid !== 'string' || !/^S-1-(?:\d+-){1,14}\d+$/.test(value.sid) ||
      typeof value.parentTicks !== 'string' || !/^\d{10,20}$/.test(value.parentTicks)) throw new ProtectionServiceError('SERVICE_IDENTITY_FAILED');
  const sidHash = hash(Buffer.from(value.sid, 'utf8')).slice(0, 16);
  return { userSid: value.sid, parentTicks: value.parentTicks, sidHash, serviceName: `AutopilotProtection_${sidHash}`, pipeName: `AutopilotProtection_${sidHash}` };
}
function manifest(value, service, collector, source) {
  if (!value || value.protocolVersion !== PROTOCOL_VERSION || value.serviceVersion !== SERVICE_VERSION || value.serviceFile !== 'AutopilotProtectionService.exe'
      || value.collectorFile !== 'collector.ps1' || !/^[a-f0-9]{64}$/.test(value.serviceHash || '') || !/^[a-f0-9]{64}$/.test(value.collectorHash || '')
      || value.serviceHash !== hash(service) || value.collectorHash !== hash(collector) || value.sourceHash !== hash(source)) throw new ProtectionServiceError('SERVICE_PAYLOAD_INVALID');
  return value;
}
function validateLaunch(config, dataDir) {
  if (!config || typeof config !== 'object' || Array.isArray(config) || Object.keys(config).length !== LAUNCH_KEYS.length || LAUNCH_KEYS.some(key => !Object.hasOwn(config, key))) throw new ProtectionServiceError('SERVICE_INVALID_LAUNCH');
  if (!['monitor', 'recover'].includes(config.mode) || !SHIELD_SCOPES.includes(config.shieldScope) || !/^[a-f0-9]{32}$/.test(config.nonce || '')
      || !Number.isInteger(config.parentPid) || config.parentPid < 1 || !/^\d{10,20}$/.test(config.parentTicks || '')
      || !/^\d+:\d+:\d+$/.test(config.outputIdentity || '') || !/^\d+:\d+:\d+$/.test(config.controlIdentity || '')
      || typeof config.directory !== 'string' || config.directory !== path.resolve(config.directory) || path.dirname(config.directory) !== path.resolve(dataDir)
      || !/^protection-[A-Za-z0-9]+$/.test(path.basename(config.directory)) || !Array.isArray(config.protectedAddresses) || config.protectedAddresses.length > 32) throw new ProtectionServiceError('SERVICE_INVALID_LAUNCH');
  const net = require('node:net');
  if (config.protectedAddresses.some(ip => typeof ip !== 'string' || ip.length > 45 || ip.includes('%') || !net.isIP(ip))) throw new ProtectionServiceError('SERVICE_INVALID_LAUNCH');
  return Object.fromEntries(LAUNCH_KEYS.map(key => [key, config[key]]));
}
function gzipLoader(source, suffix = '') {
  const compressed = zlib.gzipSync(Buffer.from(source, 'utf8')).toString('base64');
  return `$b=[Convert]::FromBase64String('${compressed}');$m=New-Object IO.MemoryStream(,$b);$g=New-Object IO.Compression.GZipStream($m,[IO.Compression.CompressionMode]::Decompress);$r=New-Object IO.StreamReader($g,[Text.Encoding]::UTF8);$s=$r.ReadToEnd();$r.Dispose();$g.Dispose();$m.Dispose();${suffix || 'Add-Type -TypeDefinition $s;'}`;
}
function clientScript(source, data) {
  const b64 = Buffer.from(JSON.stringify(data), 'utf8').toString('base64');
  return `$ErrorActionPreference='Stop';${SYSTEM_MODULE_PRELUDE}${gzipLoader(source)}$c=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${b64}'))|ConvertFrom-Json;try{` +
    `if($c.action -eq 'identity'){@{sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value;parentTicks=[string](Get-Process -Id ([int]$c.parentPid)).StartTime.ToUniversalTime().Ticks}|ConvertTo-Json -Compress}` +
    `elseif($c.action -eq 'prepare'){[AutopilotProtectionClient]::PrepareSetup([string]$c.directory,[int]$c.parentPid,[string]$c.parentTicks,[string]$c.serviceHash,[int]$c.serviceSize,[string]$c.collectorHash,[int]$c.collectorSize)|ConvertTo-Json -Compress}` +
    `elseif($c.action -eq 'query'){$q=[AutopilotProtectionClient]::Query([string]$c.serviceName,[bool]$c.wake);@{installed=($q[0] -eq 1);serviceState=$q[1];pid=$q[2]}|ConvertTo-Json -Compress}` +
    `elseif($c.action -eq 'request'){[AutopilotProtectionClient]::Request([string]$c.serviceName,[string]$c.pipeName,[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$c.request)))}` +
    `else{throw 'SERVICE_UNSUPPORTED_CLIENT_ACTION'}}catch{$e=$_.Exception;$code='SERVICE_IO_FAILED';while($e){if($e.Message -cmatch '^[A-Z][A-Z0-9_]{1,70}$'){$code=$e.Message};$e=$e.InnerException};@{ok=$false;code=$code}|ConvertTo-Json -Compress}`;
}
function setupLauncher(source, config) {
  const data = Buffer.from(JSON.stringify(config), 'utf8').toString('base64');
  const child = SYSTEM_MODULE_PRELUDE + gzipLoader(source, `& ([scriptblock]::Create($s)) -ConfigBase64 '${data}'`);
  const encoded = Buffer.from(child, 'utf16le').toString('base64');
  if (encoded.length > 29000) throw new ProtectionServiceError('SERVICE_SETUP_PAYLOAD_SIZE');
  const parent = SYSTEM_MODULE_PRELUDE + gzipLoader(child, '$child=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($s));') +
    `try{$p=Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand',$child) -PassThru;@{launched=$true;pid=$p.Id}|ConvertTo-Json -Compress}` +
    `catch{$e=$_.Exception;$denied=$false;while($e){if($e -is [ComponentModel.Win32Exception] -and $e.NativeErrorCode -eq 1223){$denied=$true};$e=$e.InnerException};@{launched=$false;denied=$denied;uncertain=(!$denied)}|ConvertTo-Json -Compress}`;
  if (parent.length > 29000) throw new ProtectionServiceError('SERVICE_SETUP_PAYLOAD_SIZE');
  return parent;
}

class ProtectionService {
  constructor({ dataDir, run = runServicePowerShell, assetRoot = path.resolve(__dirname, '../../assets/protection'),
    sourceRoot = path.join(__dirname, 'protection'), platform = process.platform, parentPid = process.pid, wait = delay, now = Date.now } = {}) {
    if (typeof dataDir !== 'string' || !path.isAbsolute(dataDir) || path.basename(dataDir) !== 'protection') throw new TypeError('Protection service requires the application protection directory');
    Object.assign(this, { dataDir, run, assetRoot, sourceRoot, platform, parentPid, wait, now });
    this._identityWork = null; this._ensureWork = null; this._disposed = false;
    this._last = { state: 'missing', installed: false, ready: false, protocolVersion: 1, serviceVersion: null, pid: null, code: 'SERVICE_NOT_INSTALLED', error: null };
  }
  _payload() {
    try { const service = fs.readFileSync(path.join(this.assetRoot, 'AutopilotProtectionService.exe')), collector = fs.readFileSync(path.join(this.sourceRoot, 'collector.ps1')),
      source = fs.readFileSync(path.join(this.sourceRoot, 'service-host.cs')), value = JSON.parse(fs.readFileSync(path.join(this.assetRoot, 'service-manifest.json'), 'utf8'));
      return { service, collector, manifest: manifest(value, service, collector, source), setup: fs.readFileSync(path.join(this.sourceRoot, 'service-setup.ps1'), 'utf8'), client: fs.readFileSync(path.join(this.sourceRoot, 'service-client.cs'), 'utf8') };
    } catch (error) { if (error instanceof ProtectionServiceError) throw error; throw new ProtectionServiceError('SERVICE_PAYLOAD_INVALID'); }
  }
  async _call(data, timeoutMs = 12000) {
    if (this._disposed) throw new ProtectionServiceError('SERVICE_CLIENT_STOPPED');
    const result = parseJsonOutput(await this.run(clientScript(this._payload().client, data), { timeoutMs }));
    if (result?.ok === false) throw new ProtectionServiceError(typeof result.code === 'string' && /^[A-Z][A-Z0-9_]{1,70}$/.test(result.code) ? result.code : 'SERVICE_IO_FAILED');
    return result;
  }
  _identity() {
    if (!this._identityWork) this._identityWork = this._call({ action: 'identity', parentPid: this.parentPid }).then(sidIdentity).catch(error => { this._identityWork = null; throw error; });
    return this._identityWork;
  }
  async _request(action, config) {
    const identity = await this._identity();
    const request = { protocolVersion: 1, requestId: crypto.randomBytes(12).toString('hex'), action, ...(config ? { config } : {}) };
    const result = await this._call({ action: 'request', serviceName: identity.serviceName, pipeName: identity.pipeName, request: Buffer.from(JSON.stringify(request)).toString('base64') });
    if (!result || result.protocolVersion !== 1 || result.ok !== true) throw new ProtectionServiceError('SERVICE_PROTOCOL_INVALID');
    return result;
  }
  async status() {
    if (this.platform !== 'win32') return (this._last = { ...this._last, state: 'unavailable', ready: false, code: 'SERVICE_PLATFORM_UNAVAILABLE', error: 'The protected component requires Windows.' });
    try {
      const expected = this._payload().manifest, identity = await this._identity();
      const query = await this._call({ action: 'query', serviceName: identity.serviceName, wake: false });
      if (query.installed === false) return (this._last = { ...this._last, state: 'missing', installed: false, ready: false, pid: null, code: 'SERVICE_NOT_INSTALLED', error: null });
      if (query.installed !== true || !Number.isInteger(query.serviceState) || !Number.isInteger(query.pid)) throw new ProtectionServiceError('SERVICE_STATUS_INVALID');
      if (query.serviceState !== 4) return (this._last = { ...this._last, state: 'stopped', installed: true, ready: false, pid: null, code: 'SERVICE_STOPPED', error: null });
      const response = await this._request('status');
      if (typeof response.serviceVersion !== 'string' || !/^\d+\.\d+\.\d+$/.test(response.serviceVersion) || response.serviceVersion.length > 16
          || !/^[a-f0-9]{64}$/.test(response.collectorHash || '') || !/^[a-f0-9]{64}$/.test(response.serviceHash || '')) throw new ProtectionServiceError('SERVICE_STATUS_INVALID');
      const matches = response.state === 'ready' && response.serviceVersion === SERVICE_VERSION && response.collectorHash === expected.collectorHash && response.serviceHash === expected.serviceHash;
      if (!Number.isInteger(response.pid) || response.pid < 1 || response.pid !== query.pid) throw new ProtectionServiceError('SERVICE_SERVER_CHANGED');
      return (this._last = { state: matches ? 'ready' : 'outdated', installed: true, ready: matches, protocolVersion: 1, serviceVersion: response.serviceVersion, pid: response.pid,
        code: matches ? 'SERVICE_READY' : 'SERVICE_PAYLOAD_OUTDATED', error: matches ? null : 'The protected Windows component needs an administrator-approved update.' });
    } catch (error) { return (this._last = { ...this._last, state: 'unavailable', ready: false, code: error?.code || 'SERVICE_IO_FAILED', error: 'The protected Windows component could not be verified.' }); }
  }
  ensureInstalled({ requestElevation = false } = {}) {
    if (typeof requestElevation !== 'boolean') return Promise.reject(new TypeError('Invalid Windows setup option'));
    if (!this._ensureWork) this._ensureWork = this._ensureInstalled(requestElevation).finally(() => { this._ensureWork = null; });
    return this._ensureWork;
  }
  async _ensureInstalled(requestElevation) {
    let current = await this.status();
    if (current.ready) return current;
    if (current.state === 'stopped') {
      const identity = await this._identity(); let wakeFailure;
      try { await this._call({ action: 'query', serviceName: identity.serviceName, wake: true }); }
      catch (error) { wakeFailure = error?.code || 'SERVICE_START_FAILED'; }
      const deadline = this.now() + 12000;
      for (let i = 0; i < 16 && this.now() < deadline; i++) { if (!wakeFailure) await this.wait(250); current = await this.status(); if (wakeFailure || current.ready || current.state === 'outdated' || current.state === 'unavailable' || current.state === 'missing') break; }
      if (current.ready) return current;
      // Repair is available only after a fresh, successful SCM query positively
      // identifies the installed stopped service. Auth/query uncertainty never
      // becomes permission to replace an unknown privileged component.
      if (current.state === 'stopped') current = this._last = { ...current, code: wakeFailure || 'SERVICE_START_TIMEOUT', error: 'The protected Windows component is stopped and needs an administrator-approved repair.' };
    }
    if (!requestElevation) return current;
    if (!['missing', 'outdated', 'stopped'].includes(current.state)) throw new ProtectionServiceError(current.code || 'SERVICE_IO_FAILED');
    const payload = this._payload(), identity = await this._identity();
    await fs.promises.mkdir(this.dataDir, { recursive: true });
    const dirInfo = await fs.promises.lstat(this.dataDir); if (!dirInfo.isDirectory() || dirInfo.isSymbolicLink()) throw new ProtectionServiceError('SERVICE_STAGE_PATH');
    const directory = await fs.promises.mkdtemp(path.join(this.dataDir, 'service-setup-'));
    const handles = [];
    try {
      for (const [name, bytes] of [['service.exe', payload.service], ['collector.ps1', payload.collector], ['setup-state.json', Buffer.alloc(0)]]) {
        const file = await fs.promises.open(path.join(directory, name), 'wx+', 0o600); handles.push(file); if (bytes.length) await file.writeFile(bytes); await file.sync();
      }
      const ids = await this._call({ action: 'prepare', directory, parentPid: this.parentPid, parentTicks: identity.parentTicks,
        serviceHash: payload.manifest.serviceHash, serviceSize: payload.service.length,
        collectorHash: payload.manifest.collectorHash, collectorSize: payload.collector.length });
      for (const key of ['serviceIdentity', 'collectorIdentity', 'receiptIdentity']) if (!/^\d+:\d+:\d+$/.test(ids?.[key] || '')) throw new ProtectionServiceError('SERVICE_STAGE_IDENTITY');
      const config = { protocolVersion: 1, serviceVersion: SERVICE_VERSION, ...identity, parentPid: this.parentPid, userDataRoot: path.dirname(this.dataDir), stagingDirectory: directory,
        serviceHash: payload.manifest.serviceHash, collectorHash: payload.manifest.collectorHash, ...ids };
      const launch = parseJsonOutput(await this.run(setupLauncher(payload.setup, config), { plain: true, timeoutMs: 120000 }));
      if (launch?.launched === false && launch.denied === true && launch.uncertain === false) return (this._last = { ...current, denied: true, code: 'SERVICE_SETUP_DENIED', error: 'Windows administrator approval was not granted.' });
      if (launch?.launched !== true || !Number.isInteger(launch.pid) || launch.pid < 1) throw new ProtectionServiceError('SERVICE_LAUNCH_UNCERTAIN');
      const deadline = this.now() + 90000;
      while (!this._disposed && this.now() < deadline) {
        await this.wait(250);
        const stat = await handles[2].stat(); if (stat.size > 16384) throw new ProtectionServiceError('SERVICE_SETUP_RECEIPT');
        if (!stat.size) continue;
        const bytes = Buffer.alloc(stat.size); await handles[2].read(bytes, 0, bytes.length, 0);
        let result; try { result = JSON.parse(bytes.toString('utf8')); } catch { continue; }
        if (result.state === 'failed') throw new ProtectionServiceError(typeof result.code === 'string' && /^[A-Z][A-Z0-9_]{1,70}$/.test(result.code) ? result.code : 'SERVICE_SETUP_FAILED');
        if (result.state === 'complete') { current = await this.status(); if (!current.ready) throw new ProtectionServiceError('SERVICE_SETUP_NOT_READY'); return current; }
      }
      throw new ProtectionServiceError('SERVICE_SETUP_TIMEOUT');
    } finally { for (const handle of handles) await handle.close().catch(() => {}); }
  }
  async launch(config) {
    const value = validateLaunch(config, this.dataDir);
    const status = await this.ensureInstalled({ requestElevation: false });
    if (!status.ready) throw new ProtectionServiceError(status.code || 'SERVICE_NOT_INSTALLED');
    const response = await this._request('launch', value);
    if (response.launched !== true || !Number.isInteger(response.pid) || response.pid < 1) throw new ProtectionServiceError('SERVICE_LAUNCH_UNCERTAIN');
    return { launched: true, pid: response.pid };
  }
  async stop() { this._disposed = true; }
}

module.exports = { ProtectionService, createProtectionService: options => new ProtectionService(options), ProtectionServiceError,
  PROTOCOL_VERSION, SERVICE_VERSION, SERVICE_STATES, LAUNCH_KEYS, SYSTEM_MODULES, SYSTEM_MODULE_PRELUDE, serializedWindowsCommandLength, quoteWindowsArgument, sidIdentity, validateLaunch, manifest, clientScript, setupLauncher, runServicePowerShell };
