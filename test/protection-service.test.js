import { afterEach, describe, expect, it } from 'vitest';
import { createRequire } from 'node:module';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import vm from 'node:vm';
import { execFileSync } from 'node:child_process';
const require = createRequire(import.meta.url);
const m = require('../src/main/protection-service');
const hash = b => crypto.createHash('sha256').update(b).digest('hex');
const SID = 'S-1-5-21-123456789-234567890-345678901-1001', TICKS = '638989754000000000';
const dirs = [];
afterEach(() => { for (const d of dirs.splice(0)) fs.rmSync(d, { recursive: true, force: true }); });
function fixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'autopilot-service-')); dirs.push(root);
  const assetRoot = path.join(root, 'assets'), sourceRoot = path.join(root, 'source'), dataDir = path.join(root, 'userData', 'protection');
  fs.mkdirSync(assetRoot); fs.mkdirSync(sourceRoot); fs.mkdirSync(dataDir, { recursive: true });
  const service = Buffer.from('fixture exe'), collector = Buffer.from('fixture protected collector'), source = Buffer.from('fixture host');
  const manifest = { protocolVersion: 1, serviceVersion: '1.0.0', serviceFile: 'AutopilotProtectionService.exe', collectorFile: 'collector.ps1', serviceHash: hash(service), collectorHash: hash(collector), sourceHash: hash(source) };
  fs.writeFileSync(path.join(assetRoot, manifest.serviceFile), service); fs.writeFileSync(path.join(assetRoot, 'service-manifest.json'), JSON.stringify(manifest));
  fs.writeFileSync(path.join(sourceRoot, 'collector.ps1'), collector); fs.writeFileSync(path.join(sourceRoot, 'service-host.cs'), source);
  fs.writeFileSync(path.join(sourceRoot, 'service-setup.ps1'), 'param([string]$ConfigBase64)\n# fixed trusted installer');
  fs.writeFileSync(path.join(sourceRoot, 'service-client.cs'), 'public static class FixedClient {}');
  return { root, assetRoot, sourceRoot, dataDir, manifest };
}
function decode(script) { const b64 = script.match(/\$c=\[Text.Encoding\]::UTF8.GetString\(\[Convert\]::FromBase64String\('([A-Za-z0-9+/=]+)'\)\)/)?.[1]; if (!b64) throw Error('Unexpected client script'); return JSON.parse(Buffer.from(b64, 'base64').toString()); }
function decodeSetup(script) { const compressed = script.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/)[1], child = zlib.gunzipSync(Buffer.from(compressed, 'base64')).toString(); return JSON.parse(Buffer.from(child.match(/-ConfigBase64 '([A-Za-z0-9+/=]+)'$/)[1], 'base64').toString()); }
function harness(initial = 'missing', options = {}) {
  const f = fixture(), calls = [], requests = []; let state = initial;
  const run = async (script, flags) => {
    if (flags?.plain) { calls.push({ action: 'elevate' }); const config = decodeSetup(script); if (options.deny) return JSON.stringify({ launched: false, denied: true, uncertain: false }); if (options.uncertain) return JSON.stringify({ launched: false, denied: false, uncertain: true }); state = 'ready'; fs.writeFileSync(path.join(config.stagingDirectory, 'setup-state.json'), JSON.stringify({ state: 'complete' })); return JSON.stringify({ launched: true, pid: 101 }); }
    const c = decode(script); calls.push(c);
    if (c.action === 'identity') return JSON.stringify({ sid: SID, parentTicks: TICKS });
    if (c.action === 'prepare') return JSON.stringify({ serviceIdentity: '1:2:3', collectorIdentity: '1:2:4', receiptIdentity: '1:2:5' });
    if (c.action === 'query') { if (c.wake && options.wakeFailure) return JSON.stringify({ ok: false, code: 'SERVICE_START_FAILED' }); if (c.wake && !options.staysStopped) state = 'ready'; if (options.queryError || (options.uncertainAfterWake && calls.some(q => q.wake))) throw Error('sensitive transport output'); return JSON.stringify({ installed: state !== 'missing', serviceState: state === 'stopped' ? 1 : 4, pid: state === 'stopped' ? 0 : 500 }); }
    if (c.action === 'request') { const request = JSON.parse(Buffer.from(c.request, 'base64').toString()); requests.push(request); if (request.action === 'launch') return JSON.stringify({ protocolVersion: 1, ok: true, launched: true, pid: 501 }); return JSON.stringify({ protocolVersion: 1, ok: true, state: 'ready', pid: options.wrongPid ? 999 : 500, serviceVersion: '1.0.0', serviceHash: state === 'outdated' ? '0'.repeat(64) : f.manifest.serviceHash, collectorHash: f.manifest.collectorHash, ...options.statusPatch }); }
    throw Error('Unexpected call');
  };
  const broker = m.createProtectionService({ ...f, platform: 'win32', run, wait: async () => {}, parentPid: 100 });
  return { ...f, broker, calls, requests };
}
function config(dataDir) { return { mode: 'monitor', nonce: 'a'.repeat(32), directory: path.join(dataDir, 'protection-aabbcc'), shieldScope: 'all', parentPid: 100, parentTicks: TICKS, outputIdentity: '1:2:3', controlIdentity: '1:2:4', protectedAddresses: ['192.0.2.1', '2001:db8::1'] }; }

describe('protection broker adapter contract and privilege boundaries', () => {
  it('loads only the shared fixed system modules before each client and setup process loader', () => {
    expect(m.SYSTEM_MODULES).toEqual(['Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management']); expect(Object.isFrozen(m.SYSTEM_MODULES)).toBe(true);
    for (const name of m.SYSTEM_MODULES) expect(m.SYSTEM_MODULE_PRELUDE).toContain(`Import-Module ($PSHOME+'\\Modules\\${name}\\${name}.psd1') -ErrorAction Stop;`);
    expect(m.SYSTEM_MODULE_PRELUDE).not.toMatch(/Join-Path|New-Object|\$env:|PSModulePath/);
    const script = m.clientScript('public static class Fixed {}', { action: 'identity', parentPid: 123 });
    expect(script.indexOf(m.SYSTEM_MODULE_PRELUDE)).toBeLessThan(script.indexOf('New-Object')); expect(decode(script)).toEqual({ action: 'identity', parentPid: 123 });
    const setup = m.setupLauncher('param([string]$ConfigBase64)\n# immutable fixed setup', { userDataRoot: 'C:\\User\\Autopilot' });
    expect(setup.startsWith(m.SYSTEM_MODULE_PRELUDE)).toBe(true);
    const child = zlib.gunzipSync(Buffer.from(setup.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/)[1], 'base64')).toString();
    expect(child.startsWith(m.SYSTEM_MODULE_PRELUDE)).toBe(true); expect(child.indexOf(m.SYSTEM_MODULE_PRELUDE)).toBeLessThan(child.indexOf('New-Object'));
  });
  it('counts actual Windows argument quoting and rejects oversized commands before execFile', async () => {
    expect(m.quoteWindowsArgument('')).toBe('""'); expect(m.quoteWindowsArgument('plain')).toBe('plain');
    expect(m.quoteWindowsArgument('with spaces')).toBe('"with spaces"'); expect(m.quoteWindowsArgument('a"b')).toBe('"a\\"b"');
    expect(m.quoteWindowsArgument('space \\')).toBe('"space \\\\"'); expect(m.serializedWindowsCommandLength('p', ['🚀'])).toBe(5);
    const filename = path.join(import.meta.dirname, '../src/main/protection-service.js'), localRequire = createRequire(filename), module = { exports: {} }, calls = [];
    vm.runInNewContext(fs.readFileSync(filename, 'utf8'), { require: name => name === 'node:child_process' ? { execFile: (file, args, options, callback) => { calls.push({ file, args, options }); callback(null, 'FIXED'); } } : localRequire(name), module, exports: module.exports, Buffer, process, setTimeout, __dirname: path.dirname(filename) });
    const actual = module.exports;
    expect(await actual.runServicePowerShell('x'.repeat(9800))).toBe('FIXED'); expect(calls).toHaveLength(1); expect(calls[0].options.timeout).toBe(12000);
    const fixedArgs = ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command'], base = actual.serializedWindowsCommandLength(calls[0].file, [...fixedArgs, 'x']) - 1;
    expect(await actual.runServicePowerShell('x'.repeat(32767 - base), { plain: true })).toBe('FIXED'); expect(calls).toHaveLength(2);
    await expect(actual.runServicePowerShell('x'.repeat(32768 - base), { plain: true })).rejects.toMatchObject({ code: 'SERVICE_COMMAND_SIZE' });
    await expect(actual.runServicePowerShell('x'.repeat(20000))).rejects.toMatchObject({ code: 'SERVICE_COMMAND_SIZE' }); expect(calls).toHaveLength(2);
    const source = fs.readFileSync(path.join(import.meta.dirname, '../src/main/protection/service-client.cs'), 'utf8'), oversized = actual.clientScript(source, { action: 'prepare', directory: 'C:\\' + 'a'.repeat(2044), parentPid: 2147483647, parentTicks: TICKS, serviceHash: 'a'.repeat(64), serviceSize: 262144, collectorHash: 'b'.repeat(64), collectorSize: 131072 });
    await expect(actual.runServicePowerShell(oversized)).rejects.toMatchObject({ code: 'SERVICE_COMMAND_SIZE' }); expect(calls).toHaveLength(2);
    const userDataRoot = 'C:\\' + 'a'.repeat(1980), identity = actual.sidIdentity({ sid: SID, parentTicks: TICKS }), config = { protocolVersion: 1, serviceVersion: '1.0.0', ...identity, parentPid: 2147483647, userDataRoot, stagingDirectory: userDataRoot + '\\protection\\service-setup-Ab123', serviceHash: 'a'.repeat(64), collectorHash: 'b'.repeat(64), serviceIdentity: '4294967295:4294967295:4294967295', collectorIdentity: '4294967295:4294967295:4294967294', receiptIdentity: '4294967295:4294967295:4294967293' };
    expect(config.stagingDirectory.length).toBeLessThanOrEqual(2048); const setupSource = fs.readFileSync(path.join(import.meta.dirname, '../src/main/protection/service-setup.ps1'), 'utf8'); let tooLarge;
    try { actual.setupLauncher(setupSource, config); } catch (error) { tooLarge = error; } expect(tooLarge).toMatchObject({ code: 'SERVICE_SETUP_PAYLOAD_SIZE' }); expect(calls).toHaveLength(2);
    const setup = actual.setupLauncher(setupSource, { ...config, userDataRoot: 'C:\\Fixture\\Autopilot', stagingDirectory: 'C:\\Fixture\\Autopilot\\protection\\service-setup-Ab123' });
    expect(actual.serializedWindowsCommandLength(calls[0].file, [...fixedArgs, setup])).toBeLessThanOrEqual(32767); expect(await actual.runServicePowerShell(setup, { plain: true })).toBe('FIXED'); expect(calls).toHaveLength(3);
  });
  it('reuses byte-identical verified helper/manifest across unchanged packaging builds', () => {
    const repository = path.join(import.meta.dirname, '..'), root = fs.mkdtempSync(path.join(os.tmpdir(), 'autopilot-service-build-')); dirs.push(root);
    for (const name of ['scripts/build-protection-service.cjs', 'assets/protection/AutopilotProtectionService.exe', 'assets/protection/service-manifest.json', 'src/main/protection/service-host.cs', 'src/main/protection/collector.ps1']) { const target = path.join(root, name); fs.mkdirSync(path.dirname(target), { recursive: true }); fs.copyFileSync(path.join(repository, name), target); }
    const exe = path.join(root, 'assets/protection/AutopilotProtectionService.exe'), file = path.join(root, 'assets/protection/service-manifest.json');
    const beforeExe = fs.readFileSync(exe), beforeManifest = fs.readFileSync(file);
    const output = execFileSync(process.execPath, [path.join(root, 'scripts/build-protection-service.cjs')], { encoding: 'utf8', windowsHide: true });
    expect(output).toContain('"compiled":false'); expect(fs.readFileSync(exe)).toEqual(beforeExe); expect(fs.readFileSync(file)).toEqual(beforeManifest);
  });
  it('exports one runtime catalog and derives per-user service/pipe names', () => {
    expect(m.SERVICE_STATES).toEqual(['missing', 'stopped', 'ready', 'outdated', 'unavailable']); expect(Object.isFrozen(m.SERVICE_STATES)).toBe(true);
    const id = m.sidIdentity({ sid: SID, parentTicks: TICKS }); expect(id.sidHash).toBe(hash(SID).slice(0, 16)); expect(id.serviceName).toBe(id.pipeName);
    expect(() => m.sidIdentity({ sid: `${SID}';Start-Process calc`, parentTicks: TICKS })).toThrow();
  });
  it('defers optional payload reads so absent helper cannot crash import/constructor or report healthy', async () => {
    const f = fixture(); fs.rmSync(f.assetRoot, { recursive: true }); const p = m.createProtectionService({ ...f, platform: 'win32', run: () => { throw Error('must not execute'); } });
    expect(await p.status()).toMatchObject({ state: 'unavailable', ready: false, code: 'SERVICE_PAYLOAD_INVALID' });
    await expect(p.ensureInstalled({ requestElevation: true })).rejects.toMatchObject({ code: 'SERVICE_PAYLOAD_INVALID' });
  });
  it('validates all privileged hashes against current embedded bytes', async () => {
    for (const target of ['AutopilotProtectionService.exe', 'service-manifest.json']) { const f = fixture(); fs.appendFileSync(path.join(f.assetRoot, target), 'tampered'); const p = m.createProtectionService({ ...f, platform: 'win32' }); expect((await p.status()).code).toBe('SERVICE_PAYLOAD_INVALID'); }
    for (const target of ['collector.ps1', 'service-host.cs']) { const f = fixture(); fs.appendFileSync(path.join(f.sourceRoot, target), 'tampered'); const p = m.createProtectionService({ ...f, platform: 'win32' }); expect((await p.status()).code).toBe('SERVICE_PAYLOAD_INVALID'); }
  });
  it('read-only missing status/ensure never request elevation', async () => {
    const h = harness(); expect(await h.broker.ensureInstalled({ requestElevation: false })).toMatchObject({ state: 'missing', ready: false }); expect(h.calls.some(c => c.action === 'elevate')).toBe(false);
  });
  it('ready unchanged service is reused across launches without another UAC', async () => {
    const h = harness('ready'); expect((await h.broker.ensureInstalled({ requestElevation: true })).ready).toBe(true); expect((await h.broker.ensureInstalled({ requestElevation: true })).ready).toBe(true); expect(h.calls.some(c => c.action === 'elevate')).toBe(false);
  });
  it('wakes only a stopped installed service using its limited start permission', async () => {
    const h = harness('stopped'); expect((await h.broker.ensureInstalled()).ready).toBe(true); expect(h.calls.filter(c => c.wake)).toHaveLength(1); expect(h.calls.some(c => c.action === 'elevate')).toBe(false);
  });
  it.each([{ wakeFailure: true }, { staysStopped: true }])('allows explicit approved repair of a positively identified stopped broken service: %j', async options => {
    const h = harness('stopped', options); expect(await h.broker.ensureInstalled()).toMatchObject({ state: 'stopped', installed: true, ready: false, code: options.wakeFailure ? 'SERVICE_START_FAILED' : 'SERVICE_START_TIMEOUT' });
    expect(h.calls.some(c => c.action === 'elevate')).toBe(false); expect((await h.broker.ensureInstalled({ requestElevation: true })).ready).toBe(true); expect(h.calls.filter(c => c.action === 'elevate')).toHaveLength(1);
  });
  it('never turns a stopped service followed by authorization/query failure into setup permission', async () => {
    const h = harness('stopped', { wakeFailure: true, uncertainAfterWake: true }); await expect(h.broker.ensureInstalled({ requestElevation: true })).rejects.toBeDefined(); expect(h.calls.some(c => c.action === 'elevate')).toBe(false);
  });
  it('requires explicit setup consent for changed protected payload', async () => {
    const h = harness('outdated'); expect(await h.broker.ensureInstalled()).toMatchObject({ state: 'outdated', code: 'SERVICE_PAYLOAD_OUTDATED' }); expect(h.calls.some(c => c.action === 'elevate')).toBe(false);
    expect((await h.broker.ensureInstalled({ requestElevation: true })).ready).toBe(true); expect(h.calls.filter(c => c.action === 'elevate')).toHaveLength(1);
  });
  it('performs one shared first setup with pinned staged files and a concrete success receipt', async () => {
    const h = harness(); const [a, b] = await Promise.all([h.broker.ensureInstalled({ requestElevation: true }), h.broker.ensureInstalled({ requestElevation: true })]);
    expect(a.ready && b.ready).toBe(true); expect(h.calls.filter(c => c.action === 'elevate')).toHaveLength(1); const prepare = h.calls.find(c => c.action === 'prepare'); expect(path.dirname(prepare.directory)).toBe(h.dataDir);
    expect(fs.readFileSync(path.join(prepare.directory, 'collector.ps1'))).toEqual(fs.readFileSync(path.join(h.sourceRoot, 'collector.ps1')));
    expect(prepare).toMatchObject({ parentPid: 100, parentTicks: TICKS, serviceHash: h.manifest.serviceHash, collectorHash: h.manifest.collectorHash });
    expect(prepare.serviceSize).toBe(fs.statSync(path.join(prepare.directory, 'service.exe')).size);
    expect(prepare.collectorSize).toBe(fs.statSync(path.join(prepare.directory, 'collector.ps1')).size);
  });
  it('reports UAC cancellation only on explicit native denial, retaining missing service status', async () => {
    const h = harness('missing', { deny: true }); expect(await h.broker.ensureInstalled({ requestElevation: true })).toMatchObject({ state: 'missing', denied: true, code: 'SERVICE_SETUP_DENIED' });
  });
  it('never treats uncertain launch as denial or retries privilege operation blindly', async () => {
    const h = harness('missing', { uncertain: true }); await expect(h.broker.ensureInstalled({ requestElevation: true })).rejects.toMatchObject({ code: 'SERVICE_LAUNCH_UNCERTAIN' }); expect(h.calls.filter(c => c.action === 'elevate')).toHaveLength(1);
  });
  it('cannot use UAC to work around unavailable or mismatched SCM server identity', async () => {
    for (const options of [{ wrongPid: true }, { queryError: true }]) { const h = harness('ready', options); expect((await h.broker.status()).state).toBe('unavailable'); await expect(h.broker.ensureInstalled({ requestElevation: true })).rejects.toBeDefined(); expect(h.calls.some(c => c.action === 'elevate')).toBe(false); }
  });
  it('bounds and validates service data before it reaches renderer status', async () => {
    for (const statusPatch of [{ serviceVersion: { untrusted: true } }, { serviceVersion: '1.'.repeat(50) }, { collectorHash: 'injected' }, { protocolVersion: 2 }]) { const h = harness('ready', { statusPatch }); expect(await h.broker.status()).toMatchObject({ state: 'unavailable', ready: false }); }
  });
  it('launches only the clean collector DTO and returns the confirmed child PID', async () => {
    const h = harness('ready'); const c = config(h.dataDir); expect(await h.broker.launch(c)).toEqual({ launched: true, pid: 501 }); const launch = h.requests.find(r => r.action === 'launch'); expect(launch.config).toEqual(c); expect(Object.keys(launch.config)).toEqual(m.LAUNCH_KEYS); expect(launch).not.toHaveProperty('source');
  });
  it('disposal never stops/removes the automatic SCM service', async () => {
    const h = harness('ready'); await h.broker.status(); const before = h.calls.length; await h.broker.stop(); expect(h.calls.length).toBe(before); await expect(h.broker.launch(config(h.dataDir))).rejects.toMatchObject({ code: 'SERVICE_CLIENT_STOPPED' }); expect(h.calls.some(c => ['stop', 'remove'].includes(c.action))).toBe(false);
  });
  it.each([
    { mode: 'exec' }, { nonce: 'x'.repeat(32) }, { shieldScope: 'public;calc' }, { parentPid: 0 }, { parentTicks: 10 },
    { outputIdentity: 'bad' }, { controlIdentity: '1:2:3;evil' }, { protectedAddresses: ['1.1.1.1;calc'] },
    { protectedAddresses: ['fe80::1%3'] }, { protectedAddresses: Array(33).fill('1.1.1.1') }, { source: 'evil' },
  ])('rejects malformed launch field without invoking PowerShell: %j', async patch => {
    const h = harness('ready'); await expect(h.broker.launch({ ...config(h.dataDir), ...patch })).rejects.toMatchObject({ code: 'SERVICE_INVALID_LAUNCH' }); expect(h.calls).toHaveLength(0);
  });
  it('rejects paths outside the immediate canonical owned protection session directory', () => {
    const f = fixture(); for (const directory of [f.root, path.join(f.dataDir, 'other'), path.join(f.dataDir, 'protection-a', 'child'), path.join(f.dataDir, 'protection-a') + `${path.sep}..${path.sep}protection-b`]) expect(() => m.validateLaunch({ ...config(f.dataDir), directory }, f.dataDir)).toThrow();
  });
  it('keeps variable data out of PowerShell code and bounds the embedded setup command', () => {
    const f = fixture(), payload = `'; Start-Process calc; #`; const script = m.clientScript('public static class Fixed {}', { action: 'query', serviceName: payload }); expect(script).not.toContain(payload); expect(decode(script).serviceName).toBe(payload);
    const setup = fs.readFileSync(path.join(import.meta.dirname, '../src/main/protection/service-setup.ps1'), 'utf8'); const generated = m.setupLauncher(setup, { userDataRoot: f.root, serviceHash: 'a'.repeat(64) }); expect(generated.length).toBeLessThan(29000); expect(decodeSetup(generated).userDataRoot).toBe(f.root); expect(generated).toContain('-Verb RunAs -WindowStyle Hidden');
  });
});
