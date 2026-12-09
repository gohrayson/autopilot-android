'use strict';

// Fixed, unelevated executable protocol. Values use stdin; no shell, PowerShell,
// encoded command, dynamic source, secret environment variable or PATH lookup.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { execFile, execFileSync } = require('node:child_process');
const { TextDecoder } = require('node:util');
const OPERATIONS = Object.freeze(['read', 'write', 'reassert']);
const NAME = 'AutopilotProxyHelper.exe';
const MAX_INPUT = 65536, MAX_OUTPUT = 524288, MAX_TEXT = 16384, MAX_TIMEOUT = 60000;
const CODES = Object.freeze({ unavailable: 'PROXY_HELPER_UNAVAILABLE', integrity: 'PROXY_HELPER_INTEGRITY_FAILED',
  input: 'PROXY_HELPER_INPUT_INVALID', response: 'PROXY_HELPER_RESPONSE_INVALID', native: 'PROXY_HELPER_NATIVE_FAILED',
  canceled: 'PROXY_HELPER_CANCELED', timeout: 'PROXY_HELPER_TIMEOUT', conflict: 'PROXY_HELPER_CONFLICT' });
const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const keys = (value, list) => object(value) && Object.keys(value).length === list.length && list.every(key => Object.hasOwn(value, key));
const text = value => typeof value === 'string' && value.length <= MAX_TEXT && value.isWellFormed() && !/[\x00-\x1f\x7f]/.test(value);
class NativeProxyError extends Error {
  constructor(kind) { super('Windows proxy operation could not complete. The system proxy was not confirmed.'); this.name = kind === 'canceled' ? 'AbortError' : 'NativeProxyError'; this.code = CODES[kind] || CODES.native; }
}
const fail = kind => { throw new NativeProxyError(kind); };
function values(value, routing = true) {
  if (!keys(value, routing ? ['enable', 'server', 'override', 'autoConfigUrl'] : ['enable', 'server', 'override']) || typeof value.enable !== 'boolean' ||
      ![value.server, value.override, ...(routing ? [value.autoConfigUrl] : [])].every(v => v === null || text(v))) fail('input');
  return { enable: value.enable, server: value.server, override: value.override, ...(routing ? { autoConfigUrl: value.autoConfigUrl } : {}) };
}
function request(operation, value, expected) {
  if (!OPERATIONS.includes(operation)) fail('input');
  if (operation === 'read') return { operation };
  if (operation === 'reassert') { if (!text(value) || !value.trim() || !Number.isInteger(expected) || expected < 1 || expected > 2147483647) fail('input'); return { operation, server: value, expectedPid: expected }; }
  const desired = values(value, false);
  if (desired.enable && (!desired.server || !desired.server.trim())) fail('input');
  return { operation, values: desired, expected: values(expected) };
}
function decode(raw, operation) {
  let result;
  try {
    const bytes = Buffer.isBuffer(raw) ? raw : Buffer.from(String(raw), 'utf8');
    if (!bytes.length || bytes.length > MAX_OUTPUT) fail('response');
    result = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
  } catch { fail('response'); }
  if (keys(result, ['ok', 'code']) && result.ok === false && ['PROXY_HELPER_INPUT_INVALID', 'PROXY_HELPER_NATIVE_FAILED'].includes(result.code)) fail(result.code === CODES.input ? 'input' : 'native');
  if (!keys(result, operation === 'read' ? ['ok', 'values'] : ['ok', 'values', 'status']) || result.ok !== true) fail('response');
  let normalized; try { normalized = values(result.values); } catch { fail('response'); }
  if (operation === 'read') return normalized;
  const allowed = operation === 'write' ? ['written', 'conflict'] : ['applied', 'repaired', 'conflict', 'unverified'];
  if (!allowed.includes(result.status)) fail('response');
  if (operation === 'write' && result.status === 'conflict') fail('conflict');
  return { ...normalized, status: result.status };
}
function defaultPaths() {
  const packaged = typeof process.resourcesPath === 'string' && !!process.resourcesPath;
  const base = packaged ? path.join(process.resourcesPath, 'app.asar') : process.cwd();
  return { helperPath: path.join(packaged ? base + '.unpacked' : base, 'assets/native-proxy', NAME),
    manifestPath: path.join(base, 'assets/native-proxy/manifest.json'), sourcePath: path.join(base, 'src/main/native-proxy/proxy-helper.cs') };
}
function createNativeProxyBackend({ helperPath, manifestPath, sourcePath, runtimeDir = null,
  platform = process.platform, arch = process.arch, execFileImpl = execFile, execFileSyncImpl = execFileSync } = {}) {
  const defaults = defaultPaths(); helperPath ??= defaults.helperPath; manifestPath ??= defaults.manifestPath; sourcePath ??= defaults.sourcePath;
  if (![helperPath, manifestPath, sourcePath].every(p => typeof p === 'string' && path.isAbsolute(p)) ||
      runtimeDir !== null && (typeof runtimeDir !== 'string' || !path.isAbsolute(runtimeDir)) ||
      typeof execFileImpl !== 'function' || typeof execFileSyncImpl !== 'function') throw new TypeError('Native proxy paths and runners are required');
  let manifest = null;
  const hash = data => crypto.createHash('sha256').update(data).digest('hex');
  function regular(file, max) { const stat = fs.lstatSync(file); if (!stat.isFile() || stat.isSymbolicLink() || stat.size < 1 || stat.size > max) fail('integrity'); return fs.readFileSync(file); }
  function prepare() {
    if (platform !== 'win32' || arch !== 'x64') fail('unavailable');
    try {
      if (!manifest) {
        const candidate = JSON.parse(regular(manifestPath, 4096).toString('utf8'));
        if (!keys(candidate, ['schemaVersion', 'protocolVersion', 'arch', 'name', 'sourceHash', 'sha256', 'sizeBytes', 'operations']) ||
            candidate.schemaVersion !== 1 || candidate.protocolVersion !== 1 || candidate.arch !== 'x64' || candidate.name !== NAME ||
            !/^[a-f0-9]{64}$/.test(candidate.sourceHash) || !/^[a-f0-9]{64}$/.test(candidate.sha256) ||
            !Number.isSafeInteger(candidate.sizeBytes) || candidate.sizeBytes < 1024 || candidate.sizeBytes > 1048576 ||
            JSON.stringify(candidate.operations) !== JSON.stringify(OPERATIONS) || hash(regular(sourcePath, 131072)) !== candidate.sourceHash) fail('integrity');
        manifest = Object.freeze(candidate);
      }
      const matches = file => { try { const bytes = regular(file, 1048576); return bytes.length === manifest.sizeBytes && hash(bytes) === manifest.sha256; } catch { return false; } };
      if (!runtimeDir) { if (!matches(helperPath)) fail('integrity'); return helperPath; }
      const directory = path.join(runtimeDir, manifest.sha256), target = path.join(directory, NAME);
      if (matches(target)) return target;
      if (!matches(helperPath)) fail('integrity');
      fs.mkdirSync(directory, { recursive: true });
      const temporary = path.join(directory, '.' + NAME + '-' + process.pid + '-' + crypto.randomUUID() + '.tmp');
      try {
        fs.copyFileSync(helperPath, temporary, fs.constants.COPYFILE_EXCL);
        if (!matches(temporary)) fail('integrity');
        if (matches(target)) return target;
        fs.renameSync(temporary, target);
      } finally { try { fs.unlinkSync(temporary); } catch {} }
      if (!matches(target)) fail('integrity'); return target;
    } catch (error) { if (error instanceof NativeProxyError) throw error; fail('integrity'); }
  }
  function optionsOf({ signal, timeoutMs = 5000 } = {}) {
    if (signal?.aborted) fail('canceled');
    if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > MAX_TIMEOUT) fail('input');
    return { signal, timeoutMs };
  }
  const classify = (error, signal) => {
    if (signal?.aborted || error?.name === 'AbortError' || error?.code === 'ABORT_ERR') fail('canceled');
    if (error?.killed || error?.code === 'ETIMEDOUT') fail('timeout');
    fail('native');
  };
  function checked(raw, operation, desired) {
    const result = decode(raw, operation);
    if (operation === 'write') {
      const equivalent = (a, b) => a === b || a == null && b === '';
      if (result.enable !== desired.enable || !equivalent(desired.server, result.server) || !equivalent(desired.override, result.override)) fail('native');
    }
    return result;
  }
  function wireOf(operation, value, expected) { const wire = JSON.stringify(request(operation, value, expected)); if (Buffer.byteLength(wire) > MAX_INPUT) fail('input'); return wire; }
  function execute(operation, value, expected, options) {
    let wire, executable, normalized;
    try { wire = wireOf(operation, value, expected); normalized = optionsOf(options); executable = prepare(); } catch (error) { return Promise.reject(error); }
    return new Promise((resolve, reject) => {
      try {
        const child = execFileImpl(executable, [], { windowsHide: true, timeout: normalized.timeoutMs, maxBuffer: MAX_OUTPUT,
          encoding: 'buffer', stdio: ['pipe', 'pipe', 'pipe'], ...(normalized.signal ? { signal: normalized.signal } : {}) }, (error, stdout) => {
          try {
            if (normalized.signal?.aborted) fail('canceled');
            // Native failures have fixed typed JSON too; never disclose stderr or argv.
            if (error) { try { decode(stdout, operation); } catch (typed) { if (typed.code === CODES.input) throw typed; } classify(error, normalized.signal); }
            resolve(checked(stdout, operation, value));
          } catch (failed) { reject(failed); }
        });
        if (!child?.stdin || typeof child.stdin.end !== 'function') fail('native');
        child.stdin.on?.('error', () => {}); child.stdin.end(wire, 'utf8');
      } catch (error) { if (error instanceof NativeProxyError) reject(error); else { try { classify(error, normalized.signal); } catch (failed) { reject(failed); } } }
    });
  }
  function executeSync(operation, value, expected, options) {
    const wire = wireOf(operation, value, expected), normalized = optionsOf(options), executable = prepare();
    let output;
    try { output = execFileSyncImpl(executable, [], { input: wire, windowsHide: true, timeout: normalized.timeoutMs,
      maxBuffer: MAX_OUTPUT, stdio: ['pipe', 'pipe', 'pipe'], ...(normalized.signal ? { signal: normalized.signal } : {}) }); }
    catch (error) { try { decode(error.stdout, operation); } catch (typed) { if (typed.code === CODES.input) throw typed; } classify(error, normalized.signal); }
    if (normalized.signal?.aborted) fail('canceled'); return checked(output, operation, value);
  }
  return Object.freeze({ read: options => execute('read', null, null, options),
    write: (value, expected, options) => execute('write', value, expected, options),
    reassert: (server, options) => execute('reassert', server, options?.expectedPid, options),
    readSync: options => executeSync('read', null, null, options),
    writeSync: (value, expected, options) => executeSync('write', value, expected, options) });
}
module.exports = { createNativeProxyBackend, NativeProxyError, OPERATIONS, CODES, NAME, MAX_INPUT, MAX_OUTPUT };
