'use strict';

const net = require('node:net');

const STATES = Object.freeze(['stopped', 'starting', 'monitoring', 'permission-required', 'audit-disabled', 'unavailable', 'stopping', 'error', 'recovery-required']);
const RECOVERY_STATES = Object.freeze(['none', 'required', 'unknown', 'active']);
const BOOTSTRAP_STAGES = Object.freeze(['ipc', 'privilege', 'parent', 'journal', 'recovery', 'audit', 'firewall', 'events', 'snapshot', 'preferences', 'service', 'directory', 'prepare', 'marker', 'launch', 'ready']);
const BOOTSTRAP_CODES = Object.freeze(['COLLECTOR_CANCELLED', 'COLLECTOR_STAGE_FAILED', 'APPLICATION_STAGE_FAILED']);
const BOOTSTRAP_EXCEPTION_TYPES = Object.freeze(['Error', 'TypeError', 'Exception', 'RuntimeException', 'MethodInvocationException', 'Win32Exception', 'COMException',
  'UnauthorizedAccessException', 'SecurityException', 'PrivilegeNotHeldException', 'IdentityNotMappedException', 'IOException', 'FileNotFoundException',
  'DirectoryNotFoundException', 'InvalidOperationException', 'ObjectDisposedException', 'ArgumentException', 'ArgumentNullException', 'ArgumentOutOfRangeException',
  'EventLogException', 'EventLogNotFoundException', 'EventLogReadingException', 'EventLogProviderDisabledException']);
const SHIELD_SCOPES = Object.freeze(['all', 'public', 'none']);
const PROFILE_NAMES = Object.freeze(['Domain', 'Private', 'Public']);
const MAX_EVENTS = 300;
const MAX_RULES = 32;
const SCAN_WINDOW_MS = 60000;
const SCAN_PORT_COUNT = 12;
const RULE_TTL_MS = 30 * 60000;
function address(value) {
  if (typeof value !== 'string' || !net.isIP(value) || value.includes('%')) return null;
  return net.isIPv6(value) ? new URL(`http://[${value}]/`).hostname.slice(1, -1) : value;
}
function sanitizeBootstrapDiagnostic(value) {
  if (!value || !BOOTSTRAP_STAGES.includes(value.stage) || !BOOTSTRAP_CODES.includes(value.code)) return null;
  return { stage: value.stage, code: value.code, exceptionType: BOOTSTRAP_EXCEPTION_TYPES.includes(value.exceptionType) ? value.exceptionType : null,
    nativeCode: Number.isInteger(value.nativeCode) && value.nativeCode >= -2147483648 && value.nativeCode <= 2147483647 ? value.nativeCode : null };
}

function publicAddress(value) {
  if (typeof value !== 'string' || value.length > 45 || !net.isIP(value) || value.includes('%')) return false;
  if (net.isIPv4(value)) {
    const [a, b, c] = value.split('.').map(Number);
    return !(a === 0 || a === 10 || a === 127 || a >= 224 || (a === 100 && b >= 64 && b <= 127) ||
      (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) || (a === 192 && (b === 168 || b === 0)) ||
      (a === 198 && (b === 18 || b === 19 || (b === 51 && c === 100))) || (a === 203 && b === 0 && c === 113));
  }
  // Global unicast only. Reject IPv4-mapped, special-use, ULA, link-local, multicast and documentation ranges.
  const s = address(value);
  if (!/^[23][0-9a-f]{0,3}:/.test(s)) return false;
  return !/^2001:(?:[01]?[0-9a-f]{0,2}:|db8:)/.test(s) && !/^2002:/.test(s) && !/^3fff:/.test(s);
}

function event(value, now) {
  if (!value || typeof value !== 'object' || !/^\d{1,19}$/.test(String(value.id)) || value.direction !== 'inbound' || value.eventId !== 5157 || value.endpointRole !== 'interface-verified') return null;
  const source = address(value.source), destination = address(value.destination);
  if (!source || !destination) return null;
  if (!Number.isInteger(value.port) || value.port < 0 || value.port > 65535 || ![6, 17, 1, 58].includes(value.protocol)) return null;
  if (!Number.isSafeInteger(value.at) || value.at < now - 300000 || value.at > now + 10000) return null;
  return { id: String(value.id), eventId: 5157, at: value.at, direction: 'inbound', source, destination,
    port: value.port, protocol: value.protocol, endpointRole: 'interface-verified', disposition: 'blocked-by-windows', publicSource: publicAddress(source) };
}

function profiles(values) {
  if (!Array.isArray(values) || values.length !== 3) return [];
  const clean = values.map(v => v && PROFILE_NAMES.includes(v.name) && typeof v.enabled === 'boolean' &&
    typeof v.blockAllInbound === 'boolean' && ['block', 'allow'].includes(v.defaultInbound) ?
    { name: v.name, enabled: v.enabled, blockAllInbound: v.blockAllInbound, defaultInbound: v.defaultInbound } : null);
  return clean.every(Boolean) && new Set(clean.map(v => v.name)).size === 3 ? clean : [];
}

function sources(events, now) {
  const grouped = new Map();
  for (const e of events) {
    if (e.at < now - SCAN_WINDOW_MS || e.protocol !== 6) continue;
    const g = grouped.get(e.source) || { source: e.source, ports: new Set(), attempts: 0, lastAt: 0, publicSource: e.publicSource };
    g.ports.add(e.port); g.attempts++; g.lastAt = Math.max(g.lastAt, e.at); grouped.set(e.source, g);
  }
  return [...grouped.values()].map(g => ({ source: g.source, distinctPorts: g.ports.size, attempts: g.attempts, lastAt: g.lastAt,
    publicSource: g.publicSource, classification: g.ports.size >= SCAN_PORT_COUNT ? 'possible-port-scan' : 'blocked-connections' }))
    .sort((a, b) => b.distinctPorts - a.distinctPorts).slice(0, 32);
}

function normalizeSnapshot(v, now, nonce) {
  if (!v || typeof v !== 'object' || v.nonce !== nonce || !STATES.includes(v.state) || !Number.isSafeInteger(v.at) ||
    v.at < now - 20000 || v.at > now + 10000) throw new Error('PROTECTION_STALE_OR_INVALID');
  const seen = new Set();
  const events = Array.isArray(v.events) ? v.events.slice(0, MAX_EVENTS).map(e => event(e, now)).filter(e => e && !seen.has(e.id) && seen.add(e.id)) : [];
  const firewallProfiles = profiles(v.firewallProfiles);
  const auditEnabled = typeof v.auditEnabled === 'boolean' ? v.auditEnabled : null;
  let state = v.state;
  const firewallServiceRunning = typeof v.firewallServiceRunning === 'boolean' ? v.firewallServiceRunning : null;
  const firewallPolicyEffective = v.firewallPolicyEffective === true && firewallServiceRunning === true;
  const shieldScope = SHIELD_SCOPES.includes(v.shieldScope) ? v.shieldScope : 'none';
  const allProfilesShield = firewallPolicyEffective && firewallProfiles.length === 3 && firewallProfiles.every(p => p.enabled && p.blockAllInbound && p.defaultInbound === 'block');
  if (state === 'monitoring' && (auditEnabled !== true || !firewallProfiles.length || !firewallPolicyEffective)) state = auditEnabled === false ? 'audit-disabled' : 'unavailable';
  if (state === 'monitoring' && shieldScope === 'all' && !allProfilesShield) state = 'unavailable';
  if (state === 'monitoring' && !SHIELD_SCOPES.includes(v.shieldScope)) state = 'unavailable';
  const codes = Object.freeze({ stopped: 'PROTECTION_STOPPED', starting: 'PROTECTION_STARTING', monitoring: 'PROTECTION_MONITORING',
    'permission-required': 'PROTECTION_PERMISSION_REQUIRED', 'audit-disabled': 'PROTECTION_AUDIT_DISABLED', unavailable: 'PROTECTION_UNAVAILABLE',
    stopping: 'PROTECTION_STOPPING', error: 'PROTECTION_ERROR', 'recovery-required': 'PROTECTION_RECOVERY_REQUIRED' });
  const rules = (Array.isArray(v.rules) ? v.rules : []).slice(0, MAX_RULES).filter(r => r && r.enforced === true && publicAddress(r.source) &&
    Number.isSafeInteger(r.expiresAt) && r.expiresAt <= now + RULE_TTL_MS + 10000 && r.expiresAt > now)
    .map(r => ({ source: r.source, expiresAt: r.expiresAt }));
  return { state, code: codes[state], checkedAt: v.at, auditEnabled, firewallProfiles, events, sources: sources(events, now), rules,
    auditPolicyFlags: Number.isInteger(v.auditPolicyFlags) && v.auditPolicyFlags >= 0 && v.auditPolicyFlags <= 7 ? v.auditPolicyFlags : null,
    auditBaselineFlags: Number.isInteger(v.auditBaselineFlags) && v.auditBaselineFlags >= 0 && v.auditBaselineFlags <= 7 ? v.auditBaselineFlags : null,
    activeProfiles: Array.isArray(v.activeProfiles) ? [...new Set(v.activeProfiles.filter(v => PROFILE_NAMES.includes(v)))].slice(0, 3) : [],
    firewallServiceRunning, firewallPolicyEffective, recoveryStatus: RECOVERY_STATES.includes(v.recoveryStatus) ? v.recoveryStatus : 'unknown',
    shieldScope, allProfilesShield,
    bootstrapDiagnostic: sanitizeBootstrapDiagnostic(v.bootstrapDiagnostic),
    unattributedEvents: Number.isInteger(v.unattributedEvents) && v.unattributedEvents >= 0 && v.unattributedEvents <= MAX_EVENTS ? v.unattributedEvents : 0,
    evidence: { windowMs: 120000, limit: MAX_EVENTS, atLimit: v.evidenceAtLimit === true },
    publicShield: v.publicShield === true && firewallPolicyEffective && firewallProfiles.some(p => p.name === 'Public' && p.enabled && p.blockAllInbound && p.defaultInbound === 'block'),
    permissionRequired: state === 'permission-required', error: state === 'error' || state === 'unavailable' ? 'Windows protection evidence is unavailable. Check Windows Firewall and permissions.' : null,
    lastCommand: v.lastCommand && /^[a-f0-9]{24}$/.test(v.lastCommand.id) && ['blocked', 'rejected', 'failed'].includes(v.lastCommand.result)
      ? { id: v.lastCommand.id, result: v.lastCommand.result } : null };
}

module.exports = { STATES, RECOVERY_STATES, BOOTSTRAP_STAGES, BOOTSTRAP_CODES, BOOTSTRAP_EXCEPTION_TYPES, sanitizeBootstrapDiagnostic, SHIELD_SCOPES, PROFILE_NAMES, MAX_EVENTS, MAX_RULES, SCAN_WINDOW_MS, SCAN_PORT_COUNT, RULE_TTL_MS, address, publicAddress, event, profiles, sources, normalizeSnapshot };
