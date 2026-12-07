#!/usr/bin/env node
'use strict';

// Shared by the publisher, Android build entry points and hosted workflow.
// Artifact bytes never authorize their own version, capability or source pins.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const REQUIRED_CAPABILITY = 'tcp-write-fragment-v1';
const MAX_WINDOWS = 512 * 1024 * 1024;
const MAX_NATIVE_AAR = 192 * 1024 * 1024;
const MAX_NATIVE_SOURCE = 128 * 1024 * 1024;
const NATIVE_MANIFEST = 'android/native/artifact-manifest.json';
const NATIVE_PATCH = 'android/native/mihomo-patch.json';
const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const exact = (value, fields) => object(value) && Object.keys(value).length === fields.length && fields.every(key => Object.hasOwn(value, key));
function fail(message) { throw new Error(message); }
function sha256(bytes) { return crypto.createHash('sha256').update(bytes).digest('hex'); }

function validateNativeManifest(manifest, patch, provenance) {
  const fields = ['schemaVersion', 'version', 'upstreamCommit', 'wrapperCommit', 'capabilities', 'windows', 'android', 'source'];
  if (!exact(manifest, fields) || manifest.schemaVersion !== 1 || !object(patch) || patch.schemaVersion !== 1) fail('Native artifact manifest or patch schema is invalid.');
  if (typeof manifest.version !== 'string' || !/^v\d+\.\d+\.\d+-autopilot-fragment\.\d+$/.test(manifest.version) || manifest.version !== patch.version ||
      typeof manifest.upstreamCommit !== 'string' || !/^[a-f0-9]{40}$/.test(manifest.upstreamCommit) || manifest.upstreamCommit !== patch.upstream?.commit ||
      typeof manifest.wrapperCommit !== 'string' || !/^[a-f0-9]{40}$/.test(manifest.wrapperCommit) || manifest.wrapperCommit !== patch.wrapper?.commit) fail('Native artifact version or source commits differ from mihomo-patch.json.');
  const capabilities = value => Array.isArray(value) && value.length > 0 && value.length <= 16 &&
    value.every(item => typeof item === 'string' && /^[a-z0-9-]{1,64}$/.test(item)) && new Set(value).size === value.length;
  if (!capabilities(manifest.capabilities) || !capabilities(patch.capabilities) || !manifest.capabilities.includes(REQUIRED_CAPABILITY) ||
      JSON.stringify([...manifest.capabilities].sort()) !== JSON.stringify([...patch.capabilities].sort())) fail('Native fragmentation capability differs from mihomo-patch.json.');
  const record = (value, extension, limit) => exact(value, ['file', 'sha256', 'sizeBytes']) &&
    typeof value.file === 'string' && /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(value.file) && !value.file.includes('..') &&
    value.file.endsWith(extension) && typeof value.sha256 === 'string' && /^[a-f0-9]{64}$/.test(value.sha256) &&
    Number.isSafeInteger(value.sizeBytes) && value.sizeBytes > 0 && value.sizeBytes <= limit;
  if (!record(manifest.android, '.aar', MAX_NATIVE_AAR) || !record(manifest.source, '.tar.gz', MAX_NATIVE_SOURCE) ||
      !record(manifest.windows, '.exe', MAX_WINDOWS)) fail('Native artifact filename, SHA-256 or size is invalid.');
  const suffix = manifest.version.slice(manifest.version.indexOf('-autopilot-') + 1);
  if (manifest.android.file !== 'libmihomo-android-v0.3.11-' + suffix + '.aar' ||
      manifest.source.file !== suffix + '-corresponding-source.tar.gz' ||
      manifest.windows.file !== 'mihomo-' + suffix + '-windows-amd64.exe') fail('Native artifact filenames differ from the pinned custom version.');
  if (provenance !== undefined && (!object(provenance) || provenance.schemaVersion !== 1 || provenance.version !== manifest.version || provenance.upstream?.commit !== manifest.upstreamCommit)) fail('Native artifact version or upstream commit differs from source-provenance.json.');
  return manifest;
}

function readNativePin(readLocal) {
  let manifestBytes, patchBytes, manifest, patch;
  try {
    manifestBytes = Buffer.from(readLocal(NATIVE_MANIFEST)); patchBytes = Buffer.from(readLocal(NATIVE_PATCH));
    if (manifestBytes.length > 16384 || patchBytes.length > 256 * 1024) fail('oversized');
    manifest = JSON.parse(manifestBytes.toString('utf8')); patch = JSON.parse(patchBytes.toString('utf8'));
  } catch { fail('A valid native/artifact-manifest.json and native/mihomo-patch.json are required.'); }
  validateNativeManifest(manifest, patch);
  return { manifest, patch, manifestBytes, patchBytes };
}

function verifyNativeFile(bytes, record, kind) {
  if (!Buffer.isBuffer(bytes) || bytes.length !== record.sizeBytes || sha256(bytes) !== record.sha256) fail('Pinned native ' + kind + ' size or SHA-256 differs from artifact-manifest.json.');
  return bytes;
}

function verifyNativeArtifacts(readLocal, { includeSource = true, includeWindows = false } = {}) {
  const pin = readNativePin(readLocal);
  const readArtifact = (filename, record, kind) => {
    let bytes; try { bytes = Buffer.from(readLocal(filename)); } catch { fail('Pinned native ' + kind + ' is missing: ' + filename + '.'); }
    return verifyNativeFile(bytes, record, kind);
  };
  const aar = readArtifact('android/app/libs/' + pin.manifest.android.file, pin.manifest.android, 'Android AAR');
  const source = includeSource ? readArtifact('android/native/' + pin.manifest.source.file, pin.manifest.source, 'complete corresponding source archive') : undefined;
  const windows = includeWindows ? readArtifact('vendor/mihomo/mihomo.exe', pin.manifest.windows, 'Windows core') : undefined;
  return { ...pin, aar, source, windows };
}

function readRegularFile(filename, maxBytes, expectedSize) {
  const stat = fs.lstatSync(filename);
  if (!stat.isFile() || stat.isSymbolicLink() || stat.size < 1 || stat.size > maxBytes || (expectedSize !== undefined && stat.size !== expectedSize)) fail('Native artifact must be a regular file with the pinned bounded size: ' + path.basename(filename) + '.');
  return fs.readFileSync(filename);
}

function parseArgs(args) {
  const options = { project: path.resolve(__dirname, '..'), platform: 'android', artifact: null, metadataOnly: false };
  const seen = new Set();
  for (let at = 0; at < args.length; at++) {
    const flag = args[at];
    if (seen.has(flag)) fail('Duplicate native verification argument: ' + flag + '.');
    seen.add(flag);
    if (flag === '--metadata-only') options.metadataOnly = true;
    else if (['--project', '--platform', '--artifact'].includes(flag) && args[at + 1] && !args[at + 1].startsWith('--')) options[flag.slice(2)] = args[++at];
    else fail('Unknown or incomplete native verification argument: ' + flag + '.');
  }
  if (!['android', 'windows', 'source', 'all'].includes(options.platform) || (options.artifact && (options.metadataOnly || options.platform === 'all'))) fail('Choose android, windows, source or all; --artifact requires one platform and byte verification.');
  options.project = path.resolve(options.project);
  if (options.artifact) options.artifact = path.resolve(options.artifact);
  return options;
}

function main(args = process.argv.slice(2), { log = value => process.stdout.write(value + '\n') } = {}) {
  const options = parseArgs(args);
  const pin = readNativePin(name => readRegularFile(path.join(options.project, name.slice('android/'.length)), name === NATIVE_MANIFEST ? 16384 : 256 * 1024));
  const verified = [];
  if (!options.metadataOnly) {
    const locations = {
      android: path.join(options.project, 'app', 'libs', pin.manifest.android.file),
      windows: path.join(options.project, '..', 'vendor', 'mihomo', 'mihomo.exe'),
      source: path.join(options.project, 'native', pin.manifest.source.file),
    };
    for (const kind of options.platform === 'all' ? ['android', 'windows', 'source'] : [options.platform]) {
      const record = pin.manifest[kind];
      verifyNativeFile(readRegularFile(options.artifact || locations[kind], record.sizeBytes, record.sizeBytes), record, kind);
      verified.push(kind);
    }
  }
  const result = { manifest: pin.manifest, verified };
  log(JSON.stringify(result));
  return result;
}

module.exports = { validateNativeManifest, readNativePin, verifyNativeFile, verifyNativeArtifacts, readRegularFile, parseArgs, main,
  REQUIRED_CAPABILITY, MAX_WINDOWS, MAX_NATIVE_AAR, MAX_NATIVE_SOURCE, NATIVE_MANIFEST, NATIVE_PATCH };
if (require.main === module) {
  try { main(); } catch (error) { process.stderr.write('Native artifact verification: ' + error.message + '\n'); process.exitCode = 1; }
}
