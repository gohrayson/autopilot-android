import { afterEach, describe, expect, it } from 'vitest';
import { createRequire } from 'node:module';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import zlib from 'node:zlib';

const require = createRequire(import.meta.url);
const m = require('../src/main/windows-protection');
const NOW = 1794830400000;
const NONCE = 'a'.repeat(32);
const profiles = [1, 2, 4].map((mask, i) => ({ name: m.PROFILE_NAMES[i], enabled: true, blockAllInbound: mask === 4, defaultInbound: 'block' }));
const event = (i = 1, patch = {}) => ({ id: String(i), eventId: 5157, at: NOW, direction: 'inbound', endpointRole: 'interface-verified', source: '8.8.8.8', destination: '192.168.1.3', port: 443, protocol: 6, ...patch });
const snapshot = patch => ({ nonce: NONCE, at: NOW, state: 'monitoring', shieldScope: 'public', auditEnabled: true, firewallProfiles: profiles, activeProfiles: ['Public'], firewallServiceRunning: true, firewallPolicyEffective: true, recoveryStatus: 'active', events: [], rules: [], publicShield: true, ...patch });
const dirs = [], instances = [];
afterEach(async () => {
  for (const p of instances.splice(0)) { clearInterval(p._timer); if (p._session?.output) await p._session.output.close().catch(() => {}); if (p._session?.control) await p._session.control.close().catch(() => {}); p._session = null; }
  for (const d of dirs.splice(0)) fs.rmSync(d, { recursive: true, force: true });
});
function temp() { const d = fs.mkdtempSync(path.join(os.tmpdir(), 'autopilot-protection-test-')); dirs.push(d); return d; }
function create(options = {}) {
  const p = m.createWindowsProtection({ dataDir: temp(), now: () => NOW, platform: 'win32', wait: async () => {},
    run: async () => { throw new Error('Real PowerShell is prohibited in unit tests'); }, ...options }); instances.push(p); return p;
}
function configFrom(script) {
  if (script.includes('Start-Process')) {
    const compressed = script.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/)[1];
    return configFrom(zlib.gunzipSync(Buffer.from(compressed, 'base64')).toString('utf8'));
  }
  const b64 = script.match(/-ConfigBase64 '([A-Za-z0-9+/=]+)'$/)[1];
  return JSON.parse(Buffer.from(b64, 'base64').toString('utf8'));
}

describe('observed WFP data and public-address boundaries', () => {
  it.each(['127.0.0.1', '10.1.2.3', '192.168.2.1', '172.16.2.3', '100.64.1.2', '169.254.1.3', '198.18.0.1', '192.0.2.1', '198.51.100.1', '203.0.113.7', '224.0.0.1', '::1', '::ffff:8.8.8.8', 'fe80::1', 'fc00::1', '2001:100::1', '2001:1ff::1', '2001:db8::1', '2002::1', 'bad', '8.8.8.8;evil'])('never traces/auto-blocks special or invalid %s', ip => {
    expect(m.publicAddress(ip)).toBe(false);
  });
  it.each(['8.8.8.8', '1.1.1.1', '2001:4860:4860::8888', '2606:4700:4700::1111'])('allows public unicast %s', ip => expect(m.publicAddress(ip)).toBe(true));
  it('canonicalizes IPv6 and rejects scoped addresses', () => {
    expect(m.address('2001:4860:4860:0000:0000:0000:0000:8888')).toBe('2001:4860:4860::8888');
    expect(m.address('fe80::1%3')).toBe(null);
  });
  it('requires inbound native 5157, bounded fields, fresh timestamp and valid addresses', () => {
    expect(m.event(event(), NOW).disposition).toBe('blocked-by-windows');
    for (const patch of [{ direction: 'outbound' }, { endpointRole: 'unknown' }, { eventId: 5156 }, { port: 70000 }, { source: 'bad' }, { protocol: 999 }, { at: NOW - 300001 }, { id: '"evil' }]) {
      expect(m.event(event(1, patch), NOW)).toBe(null);
    }
  });
  it('does not infer a scan from retransmissions to the same port or old/UDP events', () => {
    const records = [...Array.from({ length: 50 }, (_, i) => m.event(event(i), NOW)), ...Array.from({ length: 20 }, (_, i) => m.event(event(i + 100, { port: i, at: NOW - 60001 }), NOW))];
    expect(m.sources(records, NOW)[0]).toMatchObject({ distinctPorts: 1, classification: 'blocked-connections' });
    expect(m.sources([m.event(event(999, { protocol: 17 }), NOW)], NOW)).toEqual([]);
  });
  it('classifies a bounded distinct-port pattern only as possible scan', () => {
    const records = Array.from({ length: 12 }, (_, i) => m.event(event(i, { port: 1000 + i }), NOW));
    expect(m.sources(records, NOW)[0]).toMatchObject({ distinctPorts: 12, classification: 'possible-port-scan' });
  });
  it('rejects stale/spoofed collector sessions and never reports healthy absent audit/profile evidence', () => {
    expect(() => m.normalizeSnapshot(snapshot(), NOW, 'other')).toThrow();
    expect(() => m.normalizeSnapshot(snapshot({ at: NOW - 20001 }), NOW, NONCE)).toThrow();
    expect(m.normalizeSnapshot(snapshot({ auditEnabled: false }), NOW, NONCE).state).toBe('audit-disabled');
    expect(m.normalizeSnapshot(snapshot({ firewallProfiles: [] }), NOW, NONCE).state).toBe('unavailable');
    expect(m.normalizeSnapshot(snapshot({ auditEnabled: null }), NOW, NONCE).state).toBe('unavailable');
    expect(m.normalizeSnapshot(snapshot({ firewallServiceRunning: false }), NOW, NONCE).state).toBe('unavailable');
    expect(m.normalizeSnapshot(snapshot({ firewallPolicyEffective: false }), NOW, NONCE).publicShield).toBe(false);
  });
  it('deduplicates records and bounds events/rules; validates actual Public shield state', () => {
    const result = m.normalizeSnapshot(snapshot({ events: [event(), event(), ...Array.from({ length: 400 }, (_, i) => event(i + 2))], rules: [{ source: '10.0.0.1', expiresAt: NOW + 1000, enforced: true }, { source: '1.1.1.1', expiresAt: NOW + 2000, enforced: true }, { source: '9.9.9.9', expiresAt: NOW + 2000, enforced: false }] }), NOW, NONCE);
    expect(result.events.length).toBeLessThanOrEqual(300); expect(new Set(result.events.map(e => e.id)).size).toBe(result.events.length);
    expect(result.rules).toEqual([{ source: '1.1.1.1', expiresAt: NOW + 2000 }]); expect(result.publicShield).toBe(true);
    expect(m.normalizeSnapshot(snapshot({ firewallProfiles: profiles.map(p => ({ ...p, blockAllInbound: false })) }), NOW, NONCE).publicShield).toBe(false);
  });
});

describe('defensive lifecycle through actual session files with injected Windows adapter', () => {
  it('read-only refresh never starts UAC and surfaces native permission requirement', async () => {
    const calls = []; const p = create({ run: async script => { const c = configFrom(script); calls.push(c); return JSON.stringify(snapshot({ nonce: c.nonce, state: 'permission-required', auditEnabled: null })); } });
    expect((await p.refresh()).state).toBe('permission-required'); expect(calls.map(c => c.mode)).toEqual(['inspect']); expect(p._session).toBe(null);
  });
  it('missing evidence is unavailable rather than a healthy empty event list', async () => {
    expect((await create().refresh()).state).toBe('unavailable');
  });
  it('non-Windows runtime is explicit and performs no shell operations', async () => {
    const p = create({ platform: 'linux' }); expect((await p.startMonitoring()).code).toBe('PROTECTION_PLATFORM_UNAVAILABLE');
  });
  it('UAC rejection closes pinned handles and removes only owned session files', async () => {
    const dir = temp(); const sentinel = path.join(dir, 'important.txt'); fs.writeFileSync(sentinel, 'kept');
    const p = create({ dataDir: dir, run: async script => configFrom(script).mode === 'prepare' ? JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' }) : JSON.stringify({ launched: false, denied: true }) });
    expect((await p.startMonitoring({ shieldScope: 'public' })).state).toBe('permission-required'); expect(p._session).toBe(null); expect(fs.readdirSync(dir)).toEqual(['important.txt', 'protection-preferences.json']);
  });
  it('actual startup snapshot, observed-source block command and Stop are end-to-end bounded', async () => {
    let cfg, handle; const dir = temp();
    const p = create({ dataDir: dir, run: async script => {
      const c = configFrom(script);
      if (c.mode === 'prepare') return JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' });
      cfg = c; handle = fs.openSync(path.join(c.directory, 'state.json'), 'r+');
      fs.writeFileSync(handle, JSON.stringify(snapshot({ nonce: c.nonce, events: [event()] })));
      return JSON.stringify({ launched: true });
    }, wait: async () => {
      if (cfg) {
        const control = JSON.parse(fs.readFileSync(path.join(cfg.directory, 'control.json'), 'utf8'));
        if (control.stop || control.block) {
          const json = JSON.stringify(snapshot({ nonce: cfg.nonce, state: control.stop ? 'stopped' : 'monitoring', recoveryStatus: control.stop ? 'none' : 'active', publicShield: !control.stop, events: [event()],
            ...(control.block ? { lastCommand: { id: control.block.requestId, result: 'blocked' }, rules: [{ source: '8.8.8.8', expiresAt: NOW + 1800000, enforced: true }] } : {}) }));
          fs.ftruncateSync(handle, 0); fs.writeSync(handle, json, 0);
        }
      }
    } });
    try {
      expect((await p.startMonitoring({ shieldScope: 'public' })).state).toBe('monitoring');
      expect(cfg.shieldScope).toBe('public'); expect(cfg.parentPid).toBe(process.pid);
      const block = await p.blockObservedSource('1'); expect(block).toEqual({ blocked: true, source: '8.8.8.8', expiresAt: NOW + 1800000 });
      const ctl = JSON.parse(fs.readFileSync(path.join(cfg.directory, 'control.json'), 'utf8'));
      expect(ctl.block.eventId).toBe('1'); expect(ctl.block.requestId).toMatch(/^[a-f0-9]{24}$/); expect(ctl.block.source).toBeUndefined();
      await expect(p.blockObservedSource('missing')).rejects.toThrow();
      expect((await p.stopMonitoring()).state).toBe('stopped'); expect(p._session).toBe(null); expect(fs.readdirSync(dir)).toEqual(['protection-preferences.json']);
    } finally { fs.closeSync(handle); }
  });
  it('stale state cannot claim monitoring and protected addresses are not blocked', async () => {
    let now = NOW; const p = create({ now: () => now, getProtectedAddresses: () => ['8.8.8.8'] });
    p._state = m.normalizeSnapshot(snapshot({ events: [event()] }), NOW, NONCE); p._session = { stopping: false };
    await expect(p.blockObservedSource('1')).rejects.toThrow('required');
    now += 21000; expect(p.status().state).toBe('unavailable');
  });
  it('never sends private source addresses to third parties', async () => {
    let calls = 0; const p = create({ fetch: async () => { calls++; throw new Error(); }, reverse: async () => { calls++; return []; } });
    p._state = m.normalizeSnapshot(snapshot({ events: [event(1, { source: '192.168.1.2' })] }), NOW, NONCE);
    expect((await p.trace('1')).status).toBe('local'); expect(calls).toBe(0);
  });
  it('a failed Add intent is never displayed as an enforced rule', () => {
    const p = create();
    p._state = m.normalizeSnapshot(snapshot({ rules: [{ source: '8.8.8.8', expiresAt: NOW + 1000 }], lastCommand: { id: 'b'.repeat(24), result: 'failed' } }), NOW, NONCE);
    expect(p.status().rules).toEqual([]); expect(p.status().lastCommand.result).toBe('failed');
  });
  it('does not start a fresh session after disposal', async () => {
    const p = create(); await p.stop(); expect((await p.startMonitoring()).state).toBe('stopped');
  });
  it('boot and Stop preserve a durable unclean-session recovery marker', async () => {
    const dir = temp(); fs.writeFileSync(path.join(dir, 'protection-recovery.json'), '{"schemaVersion":1}');
    const p = create({ dataDir: dir });
    expect(p.status()).toMatchObject({ state: 'recovery-required', recoveryStatus: 'required' });
    expect((await p.stopMonitoring()).state).toBe('recovery-required');
    expect(fs.existsSync(path.join(dir, 'protection-recovery.json'))).toBe(true);
  });
  it('explicit recovery invokes recover-only collector and clears marker only on confirmed clean rollback', async () => {
    const dir = temp(); fs.writeFileSync(path.join(dir, 'protection-recovery.json'), 'advisory-only');
    let cfg; const p = create({ dataDir: dir, run: async script => {
      const c = configFrom(script);
      if (c.mode === 'prepare') return JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' });
      cfg = c;
      expect(fs.existsSync(path.join(dir, 'protection-recovery.json'))).toBe(true);
      fs.writeFileSync(path.join(c.directory, 'state.json'), JSON.stringify(snapshot({ nonce: c.nonce, state: 'stopped', recoveryStatus: 'none', publicShield: false })));
      return JSON.stringify({ launched: true });
    } });
    expect((await p.recoverPreviousSession()).state).toBe('stopped'); expect(cfg.mode).toBe('recover'); expect(cfg.shieldScope).toBe('none');
    expect(fs.existsSync(path.join(dir, 'protection-recovery.json'))).toBe(false);
  });
  it('failed native rollback remains an error and recoverable across Stop and next boot', async () => {
    const dir = temp(); const p = create({ dataDir: dir, run: async script => {
      const c = configFrom(script);
      if (c.mode === 'prepare') return JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' });
      fs.writeFileSync(path.join(c.directory, 'state.json'), JSON.stringify(snapshot({ nonce: c.nonce, state: 'error', recoveryStatus: 'required' })));
      return JSON.stringify({ launched: true });
    } });
    expect((await p.startMonitoring()).state).toBe('error'); expect(p._session).toBe(null);
    expect((await p.stopMonitoring()).state).toBe('error'); expect(create({ dataDir: dir }).status().state).toBe('recovery-required');
  });
  it('declining recovery UAC cannot erase an existing recovery marker', async () => {
    const dir = temp(); fs.writeFileSync(path.join(dir, 'protection-recovery.json'), 'advisory-only');
    const p = create({ dataDir: dir, run: async script => configFrom(script).mode === 'prepare' ? JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' }) : JSON.stringify({ launched: false, denied: true }) });
    expect((await p.recoverPreviousSession()).state).toBe('recovery-required'); expect(fs.existsSync(path.join(dir, 'protection-recovery.json'))).toBe(true);
  });
  it.each(['throw', 'timeout', 'malformed-json', 'invalid-shape', 'unconfirmed-false'])('uncertain launcher %s stops renewal and preserves recovery when a launched child does not acknowledge cleanup', async failure => {
    let cfg, now = NOW, leaseAt, polls = 0;
    const dir = temp();
    const p = create({ dataDir: dir, now: () => now, run: async script => {
      const c = configFrom(script);
      if (c.mode === 'prepare') return JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' });
      cfg = c;
      // Simulate a child which really launched before its launcher lost output.
      fs.writeFileSync(path.join(c.directory, 'state.json'), JSON.stringify(snapshot({ nonce: c.nonce })));
      if (failure === 'throw') throw new Error('launcher connection lost');
      if (failure === 'timeout') throw Object.assign(new Error('timeout'), { code: 'ETIMEDOUT' });
      if (failure === 'malformed-json') return '{broken';
      if (failure === 'invalid-shape') return '{}';
      return JSON.stringify({ launched: false });
    }, wait: async () => {
      now += 500; polls++;
      if (cfg) {
        const ctl = JSON.parse(fs.readFileSync(path.join(cfg.directory, 'control.json'), 'utf8'));
        expect(ctl.stop).toBe(true);
        if (leaseAt === undefined) leaseAt = ctl.leaseAt;
        expect(ctl.leaseAt).toBe(leaseAt); // Evidence polling never renews it.
        expect(p._timer).toBe(null); expect(p._session.awaitingUac).toBe(false);
      }
    } });
    expect((await p.startMonitoring()).state).toBe('recovery-required'); expect(polls).toBe(12);
    expect(p._timer).toBe(null); expect(p._session).toBe(null);
    const ctl = JSON.parse(fs.readFileSync(path.join(cfg.directory, 'control.json'), 'utf8')); expect(ctl.stop).toBe(true); expect(ctl.leaseAt).toBe(leaseAt);
    expect(fs.existsSync(path.join(dir, 'protection-recovery.json'))).toBe(true);
    expect((await p.stopMonitoring()).state).toBe('recovery-required'); expect(create({ dataDir: dir }).status().state).toBe('recovery-required');
  });
  it('uncertain launcher failure clears recovery only after the child confirms completed clean rollback', async () => {
    let cfg;
    const dir = temp();
    const p = create({ dataDir: dir, run: async script => {
      const c = configFrom(script);
      if (c.mode === 'prepare') return JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' });
      cfg = c; throw new Error('launcher timed out after child start');
    }, wait: async () => {
      const ctl = JSON.parse(fs.readFileSync(path.join(cfg.directory, 'control.json'), 'utf8')); expect(ctl.stop).toBe(true);
      fs.writeFileSync(path.join(cfg.directory, 'state.json'), JSON.stringify(snapshot({ nonce: cfg.nonce, state: 'stopped', recoveryStatus: 'none', publicShield: false })));
    } });
    expect((await p.startMonitoring()).state).toBe('stopped'); expect(p._timer).toBe(null); expect(p._session).toBe(null);
    expect(fs.existsSync(path.join(dir, 'protection-recovery.json'))).toBe(false);
  });
  it('defaults desired protection to all networks while first setup requires explicit Windows approval', async () => {
    let elevated = false;
    const missing = { ready: false, installed: false, state: 'missing', code: 'SERVICE_SETUP_REQUIRED' };
    const p = create({ broker: { status: async () => missing, ensureInstalled: async () => ({ ...missing, denied: true }) }, run: async script => { const c = configFrom(script); if (c.mode !== 'inspect') elevated = true; return JSON.stringify(snapshot({ nonce: c.nonce, state: 'permission-required', recoveryStatus: 'none', auditEnabled: null })); } });
    expect(p.status()).toMatchObject({ desiredEnabled: true, preferences: { enabled: true, shieldScope: 'all', approvedSetup: false }, allProfilesShield: false });
    expect((await p.start({ requestElevation: true })).state).toBe('permission-required'); expect(elevated).toBe(false);
  });
  it('automatic startup prompts setup once per process after denial, while explicit Enable can retry', async () => {
    const calls = [], missing = { ready: false, installed: false, state: 'missing', code: 'SERVICE_SETUP_REQUIRED' };
    const p = create({ broker: { status: async () => missing, ensureInstalled: async o => { calls.push(o.requestElevation); return { ...missing, denied: true }; } }, run: async script => { const c = configFrom(script); return JSON.stringify(snapshot({ nonce: c.nonce, state: 'permission-required', recoveryStatus: 'none', auditEnabled: null })); } });
    await p.start({ requestElevation: true }); await p.start({ requestElevation: true }); await p.startMonitoring();
    expect(calls).toEqual([true, false, true]); expect(p.status().desiredEnabled).toBe(true);
  });
  it('verified service authority launches default all-profile protection even without an advisory setup flag', async () => {
    let launched; const ready = { ready: true, installed: true, state: 'ready', code: 'SERVICE_READY', serviceVersion: '1.0.0' };
    const p = create({ broker: { status: async () => ready, ensureInstalled: async () => ready, launch: async c => {
      launched = c; expect(c).not.toHaveProperty('source'); expect(c).not.toHaveProperty('command'); expect(c).not.toHaveProperty('publicShield');
      fs.writeFileSync(path.join(c.directory, 'state.json'), JSON.stringify(snapshot({ nonce: c.nonce, shieldScope: 'all', firewallProfiles: profiles.map(v => ({ ...v, blockAllInbound: true })) })));
      return { launched: true, pid: 123 };
    } }, run: async script => { const c = configFrom(script); return c.mode === 'prepare' ? JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' }) : JSON.stringify(snapshot({ nonce: c.nonce, state: 'stopped', recoveryStatus: 'none' })); } });
    expect(p.status().preferences.approvedSetup).toBe(false);
    expect(await p.start({ requestElevation: true })).toMatchObject({ state: 'monitoring', allProfilesShield: true, serviceReady: true });
    expect(launched.shieldScope).toBe('all'); expect(p.status().preferences.approvedSetup).toBe(true);
  });
  it('stored setup approval cannot authorize work when the protected service is unavailable', async () => {
    const dir = temp(); fs.writeFileSync(path.join(dir, 'protection-preferences.json'), JSON.stringify({ schemaVersion: 1, enabled: true, shieldScope: 'all', approvedSetup: true }));
    let launches = 0; const missing = { ready: false, installed: false, code: 'SERVICE_SETUP_REQUIRED' };
    const p = create({ dataDir: dir, broker: { status: async () => missing, ensureInstalled: async () => missing, launch: async () => { launches++; } },
      run: async script => { const c = configFrom(script); return JSON.stringify(snapshot({ nonce: c.nonce, state: 'permission-required', recoveryStatus: 'none' })); } });
    expect((await p.start({ requestElevation: false })).state).toBe('permission-required'); expect(launches).toBe(0);
  });
  it('a stalled broker status read cannot block pinned native evidence or Stop acknowledgement', async () => {
    const dir = temp(), sessionDir = path.join(dir, 'protection-fixture'); fs.mkdirSync(sessionDir);
    const stateFile = path.join(sessionDir, 'state.json'), controlFile = path.join(sessionDir, 'control.json');
    fs.writeFileSync(stateFile, JSON.stringify(snapshot())); fs.writeFileSync(controlFile, '{}');
    let finishStatus;
    const p = create({ dataDir: dir, broker: { status: () => new Promise(resolve => { finishStatus = resolve; }), stop: async () => {} } });
    p._session = { nonce: NONCE, directory: sessionDir, output: await fs.promises.open(stateFile, 'r+'), control: await fs.promises.open(controlFile, 'r+'), shieldScope: 'public', stopping: false };
    expect((await p.refresh()).state).toBe('monitoring');
    fs.writeFileSync(stateFile, JSON.stringify(snapshot({ state: 'stopped', recoveryStatus: 'none' })));
    expect((await p.stopMonitoring({ preservePreference: true })).state).toBe('stopped'); expect(p._session).toBe(null);
    await p.stop(); finishStatus({ ready: false, installed: false, code: 'SERVICE_UNAVAILABLE' });
  });
  it('persists a user disable across restart while app shutdown preserves an enabled preference', async () => {
    const dir = temp(), p = create({ dataDir: dir });
    await p.setPreferences({ enabled: true, shieldScope: 'all' }); await p.stop();
    expect(create({ dataDir: dir }).status().preferences).toMatchObject({ enabled: true, shieldScope: 'all' });
    const q = create({ dataDir: dir }); await q.stopMonitoring();
    expect(create({ dataDir: dir }).status().preferences.enabled).toBe(false);
  });
  it('all-profile shield needs observed full-profile blocks and never follows only the current Public profile', () => {
    expect(m.normalizeSnapshot(snapshot({ shieldScope: 'all' }), NOW, NONCE)).toMatchObject({ state: 'unavailable', allProfilesShield: false });
    expect(m.normalizeSnapshot(snapshot({ shieldScope: 'all', firewallProfiles: profiles.map(p => ({ ...p, blockAllInbound: true })) }), NOW, NONCE)).toMatchObject({ state: 'monitoring', allProfilesShield: true });
  });
  it('rejects malformed preference and bootstrap diagnostic data at the runtime boundary', async () => {
    const p = create(); await expect(p.setPreferences({ enabled: 'yes' })).rejects.toThrow(); await expect(p.setPreferences({ shieldScope: 'global-magic' })).rejects.toThrow();
    await expect(p.setPreferences({ approvedSetup: true })).rejects.toThrow();
    expect(m.normalizeSnapshot(snapshot({ bootstrapDiagnostic: { stage: 'snapshot', code: 'COLLECTOR_STAGE_FAILED', exceptionType: 'RuntimeException', nativeCode: -1 } }), NOW, NONCE).bootstrapDiagnostic).toMatchObject({ stage: 'snapshot', code: 'COLLECTOR_STAGE_FAILED' });
    expect(m.normalizeSnapshot(snapshot({ bootstrapDiagnostic: { stage: 'private raw command', code: 'secret' } }), NOW, NONCE).bootstrapDiagnostic).toBe(null);
  });
  it('stops a launched child that never writes its first snapshot instead of renewing forever', async () => {
    let cfg; const dir = temp();
    const p = create({ dataDir: dir, run: async script => {
      const c = configFrom(script); if (c.mode === 'prepare') return JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' });
      cfg = c; return JSON.stringify({ launched: true });
    } });
    expect((await p.startMonitoring()).state).toBe('recovery-required'); expect(p._timer).toBe(null); expect(p._session).toBe(null);
    expect(JSON.parse(fs.readFileSync(path.join(cfg.directory, 'control.json'), 'utf8')).stop).toBe(true);
    expect(fs.existsSync(path.join(dir, 'protection-recovery.json'))).toBe(true);
  });
});

describe('registration trace and immutable elevation payload', () => {
  it('follows only fixed HTTPS RIR origins and publishes registration rather than identity', async () => {
    const calls = []; const p = create({ fetch: async url => {
      calls.push(url);
      if (calls.length === 1) return new Response(null, { status: 302, headers: { location: 'https://rdap.arin.net/registry/ip/8.8.8.8' } });
      return new Response(JSON.stringify({ objectClassName: 'ip network', name: 'GOOGLE', country: 'US', entities: [{ vcardArray: ['private identity'] }] }));
    }, reverse: async () => ['dns.google'] });
    p._state = m.normalizeSnapshot(snapshot({ events: [event()] }), NOW, NONCE);
    expect(await p.trace('1')).toMatchObject({ source: '8.8.8.8', network: 'GOOGLE', country: 'US', reverseDns: 'dns.google', attribution: 'network-registration-only' });
    expect(calls.length).toBe(2); expect(JSON.stringify(p.status().trace)).not.toContain('private identity');
  });
  it.each(['http://rdap.arin.net/registry/ip/8.8.8.8', 'https://evil.example/ip/8.8.8.8', 'https://rdap.arin.net:444/registry/ip/8.8.8.8'])('refuses referral outside exact approved HTTPS origins: %s', async location => {
    let calls = 0; await expect(m.registryTrace('8.8.8.8', { fetch: async () => { calls++; return new Response(null, { status: 302, headers: { location } }); }, signal: new AbortController().signal })).rejects.toThrow('TRACE_ORIGIN');
    expect(calls).toBe(1);
  });
  it('bounds registry response size and rejects personal object schemas', async () => {
    await expect(m.registryTrace('8.8.8.8', { fetch: async () => new Response(JSON.stringify({ objectClassName: 'entity', fn: 'person' })), signal: new AbortController().signal })).rejects.toThrow('TRACE_SCHEMA');
    await expect(m.readBoundedJson(new Response('x'.repeat(1024)), 50)).rejects.toThrow('TRACE_SIZE');
  });
  it('refuses active but unverified VPN routing before any trace request', async () => {
    let requests = 0;
    const p = create({ getRoute: () => ({ active: true, verified: false, port: 7890 }), fetch: async () => { requests++; return new Response('{}'); } });
    p._state = m.normalizeSnapshot(snapshot({ events: [event()] }), NOW, NONCE);
    expect((await p.trace('1')).code).toBe('TRACE_VPN_ROUTE_UNVERIFIED'); expect(requests).toBe(0);
  });
  it('routes all RDAP referrals through one explicit active proxy and disposes it', async () => {
    let closed = false, created;
    const agent = { close: async () => { closed = true; } }, requests = [];
    const p = create({ getRoute: () => ({ active: true, verified: true, port: 7890 }), agentFactory: url => { created = url; return agent; }, fetch: async (url, options) => {
      requests.push({ url, options }); return new Response(JSON.stringify({ objectClassName: 'ip network', name: 'GOOGLE', country: 'US' }));
    } });
    p._state = m.normalizeSnapshot(snapshot({ events: [event()] }), NOW, NONCE);
    expect((await p.trace('1')).network).toBe('GOOGLE'); expect(created).toBe('http://127.0.0.1:7890');
    expect(requests[0].options.dispatcher).toBe(agent); expect(closed).toBe(true);
  });
  it('embeds collector/config bytes, no mutable script path, and stays below Windows limits', () => {
    const config = { mode: 'monitor', nonce: NONCE, directory: 'C:\\Users\\Example\\AppData\\Roaming\\Autopilot\\protection-test', parentPid: 123, parentTicks: '123456789012345678', outputIdentity: '1:0:3', controlIdentity: '1:0:4', shieldScope: 'public' };
    const script = m.launchScript(config);
    expect(configFrom(script)).toEqual(config); expect(script.length).toBeLessThan(24000);
    expect(script).toContain('-Verb RunAs -WindowStyle Hidden'); expect(script).not.toContain('-File ');
    const injected = m.collectorScript({ mode: 'inspect', nonce: "';exit;#" });
    expect(injected).not.toContain("';exit;#"); expect(configFrom(injected).nonce).toBe("';exit;#");
  });
  it('uses the same trusted module prelude before ordinary collector and outer launcher commands', () => {
    const { SYSTEM_MODULE_PRELUDE } = require('../src/main/protection-service');
    for (const mode of ['prepare', 'inspect', 'monitor', 'recover']) { const script = m.collectorScript({ mode, nonce: NONCE }); expect(script.startsWith(SYSTEM_MODULE_PRELUDE)).toBe(true); expect(script.indexOf(SYSTEM_MODULE_PRELUDE)).toBeLessThan(script.indexOf('New-Object')); expect(configFrom(script).mode).toBe(mode); }
    const launcher = m.launchScript({ mode: 'recover', nonce: NONCE }); expect(launcher.indexOf(SYSTEM_MODULE_PRELUDE)).toBeLessThan(launcher.indexOf('New-Object'));
    const child = zlib.gunzipSync(Buffer.from(launcher.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/)[1], 'base64')).toString(); expect(child.startsWith(SYSTEM_MODULE_PRELUDE)).toBe(true);
  });
  it('uses one immutable preparation helper only on the fresh session path and a bounded plain transport', async () => {
    const helper = fs.readFileSync(path.join(import.meta.dirname, '../src/main/protection/service-client.cs'), 'utf8');
    const preparedScript = m.collectorScript({ mode: 'prepare', directory: 'C:\\Users\\Example\\AppData\\Roaming\\Autopilot\\protection\\protection-aB123', parentPid: 123 });
    const embedded = preparedScript.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/)[1];
    expect(zlib.gunzipSync(Buffer.from(embedded, 'base64')).toString('utf8')).toBe(helper);
    expect(preparedScript).toContain('Add-Type -TypeDefinition $s;');
    expect(preparedScript.length).toBeLessThan(24000);
    expect(Buffer.byteLength(preparedScript, 'utf16le') + 512).toBeLessThan(65534);
    for (const mode of ['inspect', 'monitor', 'recover']) expect(m.collectorScript({ mode, nonce: NONCE })).not.toContain(embedded);
    let observed;
    const p = create({ run: async (script, flags) => { const config = configFrom(script); if (config.mode === 'prepare') { observed = flags; return JSON.stringify({ outputIdentity: '1:0:1', controlIdentity: '1:0:2', parentTicks: '123456789012345678' }); } return JSON.stringify({ launched: false, denied: true }); } });
    await p.startMonitoring(); expect(observed).toMatchObject({ plain: true, timeoutMs: 10000 });
  });
  it('uses the bounded literal transport for immutable inspect rather than overflowing EncodedCommand', async () => {
    let observed;
    const p = create({ run: async (script, flags) => { const config = configFrom(script); expect(config.mode).toBe('inspect'); observed = { script, flags }; return JSON.stringify(snapshot({ nonce: config.nonce, state: 'stopped', recoveryStatus: 'none' })); } });
    expect((await p.refresh()).state).toBe('stopped'); expect(observed.flags).toMatchObject({ plain: true, timeoutMs: 10000 });
    expect(observed.script).not.toContain('"'); expect(observed.script.length + 256).toBeLessThan(32767);
    expect(Buffer.from(observed.script, 'utf16le').toString('base64').length + 256).toBeGreaterThan(32767);
  });
});
