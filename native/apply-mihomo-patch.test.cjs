// SPDX-License-Identifier: GPL-3.0-or-later
'use strict';

// Hosted-only tests: each case executes the Node applier against an owned temp
// source tree. The reference checkout may be pristine or already patched.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const crypto = require('node:crypto');
const {spawnSync} = require('node:child_process');
const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, 'mihomo-patch.json'), 'utf8'));
const sourceRoot = process.env.AUTOPILOT_MIHOMO_SOURCE;
if (!sourceRoot) throw new Error('AUTOPILOT_MIHOMO_SOURCE must name the pinned pristine or patched Mihomo checkout; no tests are skipped');
const sha = data => crypto.createHash('sha256').update(data).digest('hex');
function original(source) {
  const bytes = fs.readFileSync(path.join(sourceRoot, source.path));
  if (sha(bytes) === source.sha256) return bytes;
  assert.equal(sha(bytes), source.patchedSha256, `reference source has drifted: ${source.path}`);
  const lines = bytes.toString('utf8').split('\n');
  let delta = 0;
  const reverse = [...source.hunks].sort((a, b) => a.startLine - b.startLine).map(hunk => {
    const entry = {start: hunk.startLine - 1 + delta, hunk};
    delta += hunk.insert.length - hunk.remove.length;
    return entry;
  });
  for (const {start, hunk} of reverse.reverse()) {
    assert.deepEqual(lines.slice(start, start + hunk.insert.length), hunk.insert);
    lines.splice(start, hunk.insert.length, ...hunk.remove);
  }
  const restored = Buffer.from(lines.join('\n'));
  assert.equal(sha(restored), source.sha256);
  return restored;
}
function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'autopilot-fragment-applier-'));
  t.after(() => fs.rmSync(root, {recursive: true, force: true}));
  for (const source of manifest.sources) {
    const target = path.join(root, source.path);
    fs.mkdirSync(path.dirname(target), {recursive: true});
    fs.writeFileSync(target, original(source));
  }
  return root;
}
function run(root, tools = __dirname) {
  const result = spawnSync(process.execPath, [path.join(tools, 'apply-mihomo-patch.cjs'), root], {encoding: 'utf8', timeout: 15000});
  assert.equal(result.error, undefined);
  return result;
}
function unchanged(root, reference) {
  for (const source of manifest.sources) assert.equal(sha(fs.readFileSync(path.join(root, source.path))), reference.get(source.path), source.path);
}
function fingerprints(root) { return new Map(manifest.sources.map(source => [source.path, sha(fs.readFileSync(path.join(root, source.path)))])); }
function toolFixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'autopilot-fragment-tools-'));
  t.after(() => fs.rmSync(root, {recursive: true, force: true}));
  for (const file of ['apply-mihomo-patch.cjs', 'mihomo-patch.json']) fs.copyFileSync(path.join(__dirname, file), path.join(root, file));
  fs.cpSync(path.join(__dirname, 'mihomo-overlay'), path.join(root, 'mihomo-overlay'), {recursive: true});
  return root;
}

test('exact archive preimages produce pinned native hooks and overlays; repeat application rejects', t => {
  const root = fixture(t); const result = run(root);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /AUTOPILOT_NATIVE_PATCH_APPLIED version=v1\.19\.32-autopilot-fragment\.1/);
  for (const source of manifest.sources) assert.equal(sha(fs.readFileSync(path.join(root, source.path))), source.patchedSha256 || source.sha256);
  for (const overlay of manifest.overlay) assert.equal(sha(fs.readFileSync(path.join(root, overlay.path))), overlay.sha256);
  const before = fingerprints(root); const repeat = run(root); assert.notEqual(repeat.status, 0); unchanged(root, before);
});

test('any native source drift rejects before creating overlay outputs', t => {
  const root = fixture(t); fs.appendFileSync(path.join(root, 'adapter/outbound/vless.go'), '\n// drift\n');
  const before = fingerprints(root); const result = run(root);
  assert.notEqual(result.status, 0); assert.match(result.stderr, /source pin mismatch/); unchanged(root, before);
  assert.equal(fs.existsSync(path.join(root, manifest.overlay[0].path)), false);
});

test('wrong git HEAD and output collisions reject without patching source', t => {
  const root = fixture(t); fs.mkdirSync(path.join(root, '.git')); fs.writeFileSync(path.join(root, '.git/HEAD'), '0'.repeat(40) + '\n');
  const before = fingerprints(root); let result = run(root); assert.notEqual(result.status, 0); assert.match(result.stderr, /git commit differs/); unchanged(root, before);
  fs.writeFileSync(path.join(root, '.git/HEAD'), manifest.upstream.commit + '\n');
  const collision = path.join(root, manifest.overlay[0].path); fs.mkdirSync(path.dirname(collision), {recursive: true}); fs.writeFileSync(collision, 'owned existing file');
  result = run(root); assert.notEqual(result.status, 0); assert.match(result.stderr, /output already exists/); unchanged(root, before); assert.equal(fs.readFileSync(collision, 'utf8'), 'owned existing file');
});

test('tampered overlay and exact-line hunk positions fail preflight', t => {
  const root = fixture(t); const before = fingerprints(root); const tools = toolFixture(t);
  fs.appendFileSync(path.join(tools, 'mihomo-overlay', manifest.overlay[0].path), '\n// altered overlay\n');
  let result = run(root, tools); assert.notEqual(result.status, 0); assert.match(result.stderr, /overlay digest mismatch/); unchanged(root, before);
  fs.copyFileSync(path.join(__dirname, 'mihomo-overlay', manifest.overlay[0].path), path.join(tools, 'mihomo-overlay', manifest.overlay[0].path));
  const altered = JSON.parse(JSON.stringify(manifest)); altered.sources.find(source => source.hunks.length).hunks[0].startLine++;
  fs.writeFileSync(path.join(tools, 'mihomo-patch.json'), JSON.stringify(altered));
  result = run(root, tools); assert.notEqual(result.status, 0); assert.match(result.stderr, /hunk preimage mismatch/); unchanged(root, before);
});
