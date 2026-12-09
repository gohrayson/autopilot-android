'use strict';
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { SHIELD_SCOPES } = require('./model');
const DEFAULT_PREFERENCES = Object.freeze({ schemaVersion: 1, enabled: true, shieldScope: 'all', approvedSetup: false });
const PREFERENCE_FIELDS = Object.freeze(['enabled', 'shieldScope']);
function validatePreferencePatch(patch) {
  return Boolean(patch && typeof patch === 'object' && !Array.isArray(patch) && [Object.prototype, null].includes(Object.getPrototypeOf(patch)) &&
    Object.keys(patch).every(k => PREFERENCE_FIELDS.includes(k)) && (!Object.hasOwn(patch, 'enabled') || typeof patch.enabled === 'boolean') &&
    (!Object.hasOwn(patch, 'shieldScope') || SHIELD_SCOPES.includes(patch.shieldScope)));
}
function readPreferences(file) {
  try {
    const st = fs.lstatSync(file); if (!st.isFile() || st.isSymbolicLink() || st.size > 4096) throw new Error('Invalid protection preferences');
    const p = JSON.parse(fs.readFileSync(file, 'utf8'));
    if (!p || p.schemaVersion !== 1 || typeof p.enabled !== 'boolean' || !SHIELD_SCOPES.includes(p.shieldScope) || typeof p.approvedSetup !== 'boolean' || Object.keys(p).some(k => !Object.hasOwn(DEFAULT_PREFERENCES, k))) throw new Error('Invalid protection preferences');
    return { preferences: { schemaVersion: 1, enabled: p.enabled, shieldScope: p.shieldScope, approvedSetup: p.approvedSetup }, error: null };
  } catch (e) { return { preferences: { ...DEFAULT_PREFERENCES }, error: e.code === 'ENOENT' ? null : 'PROTECTION_PREFERENCES_UNAVAILABLE' }; }
}
async function writePreferences(file, preferences) {
  await fs.promises.mkdir(path.dirname(file), { recursive: true });
  const temp = file + '.' + crypto.randomBytes(12).toString('hex') + '.tmp', handle = await fs.promises.open(temp, 'wx', 0o600);
  try { await handle.writeFile(JSON.stringify(preferences)); await handle.sync(); } finally { await handle.close(); }
  await fs.promises.rename(temp, file);
}
module.exports = { DEFAULT_PREFERENCES, PREFERENCE_FIELDS, validatePreferencePatch, readPreferences, writePreferences };
