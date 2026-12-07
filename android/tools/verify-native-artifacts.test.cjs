'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');
const native = require('./verify-native-artifacts.cjs');

function fixture() {
  const bytes = { android: Buffer.from('synthetic AAR'), windows: Buffer.from('synthetic native EXE'), source: Buffer.from('synthetic complete source tar.gz') };
  const record = (kind, file) => ({ file, sizeBytes: bytes[kind].length, sha256: crypto.createHash('sha256').update(bytes[kind]).digest('hex') });
  const manifest = { schemaVersion: 1, version: 'v1.19.32-autopilot-fragment.1', upstreamCommit: 'a'.repeat(40), wrapperCommit: 'b'.repeat(40), capabilities: [native.REQUIRED_CAPABILITY],
    android: record('android', 'libmihomo-android-v0.3.11-autopilot-fragment.1.aar'), windows: record('windows', 'mihomo-autopilot-fragment.1-windows-amd64.exe'), source: record('source', 'autopilot-fragment.1-corresponding-source.tar.gz') };
  const patch = { schemaVersion: 1, version: manifest.version, upstream: { commit: manifest.upstreamCommit }, wrapper: { commit: manifest.wrapperCommit }, capabilities: [...manifest.capabilities] };
  const provenance = { schemaVersion: 1, version: manifest.version, upstream: { commit: manifest.upstreamCommit } };
  const files = new Map([[native.NATIVE_MANIFEST, Buffer.from(JSON.stringify(manifest))], [native.NATIVE_PATCH, Buffer.from(JSON.stringify(patch))],
    ['android/app/libs/' + manifest.android.file, bytes.android], ['android/native/' + manifest.source.file, bytes.source], ['vendor/mihomo/mihomo.exe', bytes.windows]]);
  const read = name => { const value = files.get(name); if (!value) throw new Error('synthetic missing file'); return value; };
  return { manifest, patch, provenance, bytes, files, read };
}

test('shared validator requires canonical native identity, capability and exact bounded artifact records', () => {
  const f = fixture();
  assert.equal(native.validateNativeManifest(f.manifest, f.patch, f.provenance), f.manifest);
  for (const mutate of [
    m => { m.schemaVersion = 2; }, m => { m.extra = true; }, m => { m.version = 'v1.19.32'; },
    m => { m.upstreamCommit = 'c'.repeat(40); }, m => { m.wrapperCommit = 'c'.repeat(40); },
    m => { m.capabilities = []; }, m => { m.capabilities.push(native.REQUIRED_CAPABILITY); }, m => { m.capabilities = ['unpatched']; },
    m => { m.android.file = 'libmihomo-android-v0.3.11.aar'; }, m => { m.source.file = '../private.tar.gz'; }, m => { m.windows.file = 'other.exe'; },
    m => { m.android.sha256 = '0'; }, m => { m.android.sizeBytes = 0; }, m => { m.android.sizeBytes = native.MAX_NATIVE_AAR + 1; },
    m => { m.source.sizeBytes = native.MAX_NATIVE_SOURCE + 1; }, m => { m.windows.sizeBytes = native.MAX_WINDOWS + 1; },
    m => { m.android.extra = true; },
  ]) {
    const manifest = structuredClone(f.manifest); mutate(manifest);
    assert.throws(() => native.validateNativeManifest(manifest, f.patch));
  }
  for (const provenance of [null, {}, { ...f.provenance, schemaVersion: 2 }, { ...f.provenance, version: 'old' }, { ...f.provenance, upstream: { commit: 'c'.repeat(40) } }]) assert.throws(() => native.validateNativeManifest(f.manifest, f.patch, provenance), /provenance/);
  assert.throws(() => native.validateNativeManifest(f.manifest, { ...f.patch, capabilities: ['other'] }), /capability/);
});

test('shared artifact verification checks exact bytes for AAR, Windows and corresponding source', () => {
  const f = fixture();
  const verified = native.verifyNativeArtifacts(f.read, { includeSource: true, includeWindows: true });
  assert.deepEqual(verified.aar, f.bytes.android); assert.deepEqual(verified.source, f.bytes.source); assert.deepEqual(verified.windows, f.bytes.windows);
  for (const [name, bytes] of [...f.files].filter(([name]) => !name.endsWith('.json'))) {
    f.files.set(name, Buffer.alloc(bytes.length, 45));
    assert.throws(() => native.verifyNativeArtifacts(f.read, { includeSource: true, includeWindows: true }), /SHA-256/);
    f.files.delete(name);
    assert.throws(() => native.verifyNativeArtifacts(f.read, { includeSource: true, includeWindows: true }), /missing/);
    f.files.set(name, bytes);
  }
  assert.throws(() => native.verifyNativeFile(Buffer.concat([f.bytes.android, Buffer.from('x')]), f.manifest.android, 'Android AAR'), /size/);
});

test('JSON pins reject missing, malformed, oversized and identity-inconsistent metadata', () => {
  for (const value of [null, Buffer.from('{'), Buffer.alloc(16385, 32)]) {
    const f = fixture(); f.files.set(native.NATIVE_MANIFEST, value);
    assert.throws(() => native.readNativePin(f.read), /valid native/);
  }
  const f = fixture(); f.files.set(native.NATIVE_PATCH, Buffer.from(JSON.stringify({ ...f.patch, version: 'old' })));
  assert.throws(() => native.readNativePin(f.read), /source commits/);
});

test('CLI validates metadata before download and rejects changed candidate bytes before installation', t => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), 'autopilot-native-pin-'));
  t.after(() => fs.rmSync(temporary, { recursive: true, force: true }));
  const project = path.join(temporary, 'android'), f = fixture();
  fs.mkdirSync(path.join(project, 'native'), { recursive: true });
  for (const name of [native.NATIVE_MANIFEST, native.NATIVE_PATCH]) fs.writeFileSync(path.join(temporary, ...name.split('/')), f.read(name));
  const cli = path.join(__dirname, 'verify-native-artifacts.cjs');
  const run = args => spawnSync(process.execPath, [cli, '--project', project, ...args], { encoding: 'utf8', windowsHide: true });
  const metadata = run(['--metadata-only']);
  assert.equal(metadata.status, 0, metadata.stderr); assert.deepEqual(JSON.parse(metadata.stdout), { manifest: f.manifest, verified: [] });
  const missing = run([]); assert.notEqual(missing.status, 0); assert.match(missing.stderr, /ENOENT/);
  const candidate = path.join(temporary, 'candidate.download'); fs.writeFileSync(candidate, f.bytes.android);
  const valid = run(['--platform', 'android', '--artifact', candidate]);
  assert.equal(valid.status, 0, valid.stderr); assert.deepEqual(JSON.parse(valid.stdout).verified, ['android']);
  assert.equal(fs.existsSync(path.join(project, 'app/libs', f.manifest.android.file)), false);
  fs.writeFileSync(candidate, Buffer.alloc(f.bytes.android.length, 45));
  const corrupt = run(['--artifact', candidate]); assert.notEqual(corrupt.status, 0); assert.match(corrupt.stderr, /SHA-256/);
  fs.writeFileSync(candidate, Buffer.from('short'));
  const truncated = run(['--artifact', candidate]); assert.notEqual(truncated.status, 0); assert.match(truncated.stderr, /pinned bounded size/);
  for (const [name, bytes] of f.files) {
    const target = path.join(temporary, ...name.split('/')); fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, bytes);
  }
  const all = run(['--platform', 'all']); assert.equal(all.status, 0, all.stderr); assert.deepEqual(JSON.parse(all.stdout).verified, ['android', 'windows', 'source']);
});

test('CLI refuses ambiguous or incomplete validation arguments', () => {
  for (const args of [['--project'], ['--platform', 'ios'], ['--artifact', 'a', '--platform', 'all'], ['--artifact', 'a', '--metadata-only'], ['--metadata-only', '--metadata-only'], ['--unknown']]) assert.throws(() => native.parseArgs(args));
});
