'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const { spawnSync } = require('node:child_process');
const publisher = require('./publish-update.cjs');
const sourceFixtures = require('./source-fixtures.cjs');

const GRADLE = "applicationId 'app.autopilot.android'\nversionName '0.1.2'\nversionCode 3\nminSdk 26\n";
const VERSION = publisher.parseVersion(GRADLE);
const ENGINE = 'package app.autopilot.android; class VpnEngine {}';
const HASH = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
const ROOT = path.resolve('/fixture');
const BASE = 'https://api.github.com/repos/gohrayson/autopilot-android';

// Minimal uncompressed ZIP fixture; central-directory/local names are exercised.
function zip(entries) {
  const locals = [], central = []; let offset = 0;
  for (const [name, value, attributes = {}] of entries) {
    const filename = Buffer.from(name), bytes = Buffer.from(value);
    const header = Buffer.alloc(30); header.writeUInt32LE(0x04034b50); header.writeUInt16LE(20, 4);
    header.writeUInt32LE(bytes.length, 18); header.writeUInt32LE(bytes.length, 22); header.writeUInt16LE(filename.length, 26);
    const directory = Buffer.alloc(46); directory.writeUInt32LE(0x02014b50); directory.writeUInt16LE(20, 6);
    directory.writeUInt32LE((((attributes.unixMode || 0) * 0x10000) + (attributes.dosAttributes || 0)) >>> 0, 38);
    directory.writeUInt32LE(bytes.length, 20); directory.writeUInt32LE(bytes.length, 24); directory.writeUInt16LE(filename.length, 28); directory.writeUInt32LE(offset, 42);
    locals.push(header, filename, bytes); central.push(directory, filename); offset += header.length + filename.length + bytes.length;
  }
  const directory = Buffer.concat(central), end = Buffer.alloc(22); end.writeUInt32LE(0x06054b50);
  end.writeUInt16LE(entries.length, 8); end.writeUInt16LE(entries.length, 10); end.writeUInt32LE(directory.length, 12); end.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, directory, end]);
}
function nativeFixture(source = Buffer.from('synthetic complete corresponding native source tar.gz bytes')) {
  const aar = Buffer.from('synthetic custom Android AAR bytes'), windows = Buffer.from('synthetic custom Windows native core bytes');
  const record = (file, bytes) => ({ file, sha256: HASH(bytes), sizeBytes: bytes.length });
  const manifest = { schemaVersion: 1, version: 'v1.19.32-autopilot-fragment.1', upstreamCommit: 'a'.repeat(40), wrapperCommit: 'b'.repeat(40), capabilities: ['tcp-write-fragment-v1'],
    windows: record('mihomo-autopilot-fragment.1-windows-amd64.exe', windows), android: record('libmihomo-android-v0.3.11-autopilot-fragment.1.aar', aar), source: record('autopilot-fragment.1-corresponding-source.tar.gz', source) };
  const patch = { schemaVersion: 1, version: manifest.version, upstream: { commit: manifest.upstreamCommit }, wrapper: { commit: manifest.wrapperCommit }, capabilities: [...manifest.capabilities] };
  const sources = [['android/native/artifact-manifest.json', JSON.stringify(manifest)], ['android/native/mihomo-patch.json', JSON.stringify(patch)], ['android/native/' + manifest.source.file, source]];
  return { manifest, patch, aar, windows, source, sources };
}
const NATIVE = nativeFixture();
const FIXTURE_SOURCES = sourceFixtures.REQUIRED_SOURCE_FILES.map(name => [name, fs.readFileSync(path.join(__dirname, '../..', ...name.split('/')))]);
const SOURCES = [['android/app/build.gradle', GRADLE], ['android/app/src/main/java/app/autopilot/android/VpnEngine.java', ENGINE], ...NATIVE.sources, ...FIXTURE_SOURCES];
const sourceReader = sources => { const files = new Map(sources.map(([name, bytes]) => [name, Buffer.from(bytes)])); return name => files.get(name) || null; };
function installNative(files, native = NATIVE) {
  files.set(path.join(ROOT, 'android/app/libs', native.manifest.android.file), native.aar);
  files.set(path.join(ROOT, 'vendor/mihomo/mihomo.exe'), native.windows);
}
function fixture() {
  const apk = Buffer.from('signed APK fixture bytes');
  const files = new Map(SOURCES.map(([name, content]) => [path.join(ROOT, ...name.split('/')), Buffer.from(content)]));
  installNative(files);
  files.set(path.join(ROOT, 'dist/android/Autopilot-Android-0.1.2.apk'), apk);
  files.set(path.join(ROOT, 'dist/android/Autopilot-Android-0.1.2-source.zip'), zip(SOURCES));
  let verified = false;
  const read = (name, encoding) => {
    const bytes = files.get(name); if (!bytes) throw new Error('not found');
    return encoding ? bytes.toString(encoding) : bytes;
  };
  const prepared = publisher.prepareRelease({ root: ROOT, read, now: new Date('2026-10-21T12:00:00Z'), notes: 'Fix native configuration and add updates.', verifyApk: (file, version) => { assert.equal(file, path.join(ROOT, 'dist/android/Autopilot-Android-0.1.2.apk')); assert.deepEqual(version, VERSION); verified = true; } });
  assert.equal(verified, true);
  return prepared;
}

function versionInfo(key, value) {
  const name = Buffer.from(`${key}\0`, 'utf16le'), text = Buffer.from(`${value}\0`, 'utf16le');
  const valueAt = Math.ceil((6 + name.length) / 4) * 4, size = Math.ceil((valueAt + text.length) / 4) * 4;
  const result = Buffer.alloc(size); result.writeUInt16LE(size); result.writeUInt16LE(value.length + 1, 2); result.writeUInt16LE(1, 4);
  name.copy(result, 6); text.copy(result, valueAt); return result;
}
function windowsExe(version = '0.4.0', product = 'Autopilot') {
  const header = Buffer.alloc(128); header.write('MZ'); header.writeUInt32LE(64, 0x3c); header.writeUInt32LE(0x4550, 64); Buffer.from('efbeadde4e756c6c736f6674496e7374', 'hex').copy(header, 96);
  return Buffer.concat([header, versionInfo('ProductName', product), versionInfo('FileVersion', version), versionInfo('ProductVersion', version)]);
}
function unifiedFixture({ desktopVersion = '0.4.0', exeVersion = '0.4.0', contractVersion = '0.4.0', desktopContractVersion = contractVersion } = {}) {
  const gradle = GRADLE.replace('0.1.2', '0.4.0').replace('versionCode 3', 'versionCode 10');
  const geo = Buffer.alloc(4 * 1024 * 1024 + 7, 37), geoName = 'android/app/src/main/assets/geoip.metadb', geoManifest = 'android/app/src/main/assets/geoip-manifest.json';
  const contract = Buffer.from(JSON.stringify({ schemaVersion: 1, productVersion: contractVersion, androidVersionCode: 10 }));
  const source = [[SOURCES[0][0], gradle], SOURCES[1], [geoName, geo], [geoManifest, JSON.stringify({ name: 'geoip.metadb', size: geo.length, sha256: HASH(geo) })], ['android/app/src/main/assets/product-contract.json', contract], ...NATIVE.sources, ...FIXTURE_SOURCES];
  const desktop = { version: desktopVersion, productName: 'Autopilot', build: { appId: 'local.autopilot.proxy', productName: 'Autopilot', win: { target: ['portable', 'nsis'] } } };
  const files = new Map(source.map(([name, content]) => [path.join(ROOT, ...name.split('/')), Buffer.from(content)]));
  installNative(files);
  files.set(path.join(ROOT, 'package.json'), Buffer.from(JSON.stringify(desktop)));
  files.set(path.join(ROOT, 'src/shared/product-contract.json'), Buffer.from(JSON.stringify({ schemaVersion: 1, productVersion: desktopContractVersion, androidVersionCode: 10 })));
  files.set(path.join(ROOT, 'dist/android/Autopilot-Android-0.4.0.apk'), Buffer.from('signed unified APK fixture bytes'));
  files.set(path.join(ROOT, 'dist/android/Autopilot-Android-0.4.0-source.zip'), zip(source));
  files.set(path.join(ROOT, 'dist/Autopilot-0.4.0-setup.exe'), windowsExe(exeVersion));files.set(path.join(ROOT, 'dist/Autopilot-0.4.0-portable.exe'), windowsExe(exeVersion));
  const read = (name, encoding) => { const bytes = files.get(name); if (!bytes) throw new Error(`not found fixture ${name}`); return encoding ? bytes.toString(encoding) : bytes; };
  return { files, read, source, version: publisher.parseVersion(gradle), prepare: () => publisher.prepareRelease({ root: ROOT, read, now: new Date('2026-10-23T00:00:00Z'), notes: 'Unify desktop and Android functionality.', verifyApk() {} }) };
}

function releaseRecord(prepared, id = 71, patch = {}) {
  return { id, name: `Autopilot${prepared.windowsManifest ? '' : ' Android'} ${prepared.manifest.versionName}`, draft: true, prerelease: false,
    tag_name: prepared.tag, url: `${BASE}/releases/${id}`, upload_url: `https://uploads.github.com/repos/gohrayson/autopilot-android/releases/${id}/assets{?name,label}`, ...patch };
}

function fakeApi(prepared, { existingPublic = false, draftExisting = false, mismatch = false, badUploadOrigin = false, duplicate = false, publicationResponse = {}, tagInvisible = false, releasePages = null } = {}) {
  const calls = [];
  let release = (draftExisting || existingPublic) ? makeRelease(!existingPublic) : null;
  let assets = [];
  function makeRelease(draft = true) { return releaseRecord(prepared, 71, { draft, upload_url: `${badUploadOrigin ? 'https://attacker.invalid' : 'https://uploads.github.com'}/repos/gohrayson/autopilot-android/releases/71/assets{?name,label}` }); }
  function remote(asset, index) { return { id: 100 + index, name: asset.name, state: 'uploaded', size: asset.size, digest: `sha256:${mismatch ? '0'.repeat(64) : asset.sha256}`, browser_download_url: `https://github.com/gohrayson/autopilot-android/releases/download/${prepared.tag}/${asset.name}` }; }
  if (draftExisting) assets = prepared.assets.map(remote);
  if (duplicate && assets.length) assets.push({ ...assets[0], id: 999 });
  return { calls, api: {
    async get(suffix) {
      calls.push(['GET', suffix]);
      if (suffix.startsWith('/releases/tags/')) return tagInvisible ? null : release;
      const page = /^\/releases\?per_page=100&page=([1-9]\d*)$/.exec(suffix);
      if (page) return releasePages !== null ? releasePages[Number(page[1]) - 1] ?? [] : release ? [release] : [];
      if (suffix === '/releases/71/assets?per_page=100') return assets;
      if (suffix.startsWith('/releases/assets/')) return assets.find(asset => asset.id === Number(suffix.split('/').at(-1)));
      if (suffix === '/releases/71') return { ...release, assets };
      throw new Error(`Unexpected fake GET ${suffix}`);
    },
    async post(suffix, value) { calls.push(['POST', suffix, value]); release = makeRelease(); return release; },
    async upload(template, id, asset) { calls.push(['UPLOAD', asset.name]); const value = remote(asset, assets.length); assets.push(value); return value; },
    async patch(suffix, value) {
      calls.push(['PATCH', suffix, value]);
      // Model the observed GitHub draft rewrite when tag_name is omitted.
      release = { ...release, ...value, ...(!Object.hasOwn(value, 'tag_name') ? { tag_name: 'untagged-fixture' } : {}), ...publicationResponse };
      return release;
    },
  } };
}

test('default arguments are read-only and conflicting publication flags fail', () => {
  assert.deepEqual(publisher.parseArgs([]), { mode: 'dry-run', notesFile: null });
  assert.equal(publisher.parseArgs(['--draft', '--notes-file', 'notes with spaces.txt']).mode, 'draft');
  assert.throws(() => publisher.parseArgs(['--draft', '--publish']), /only one/);
  assert.throws(() => publisher.parseArgs(['--notes-file']), /incomplete/);
});
test('release preparation emits the exact app updater contract and hashes the bytes', () => {
  const prepared = fixture();
  assert.equal(prepared.manifest.apkUrl, 'https://github.com/gohrayson/autopilot-android/releases/download/android-v0.1.2/Autopilot-Android-0.1.2.apk');
  assert.equal(prepared.manifest.sha256, HASH(prepared.assets[0].bytes));
  assert.equal(prepared.sourceEntries, SOURCES.length);
  assert.deepEqual(JSON.parse(prepared.assets[1].bytes), prepared.manifest);
  assert.equal(prepared.assets.at(-1).bytes.toString().split('\n').filter(Boolean).length, prepared.assets.length - 1);
  assert.equal(prepared.assets[3].name, NATIVE.manifest.android.file);
  assert.equal(prepared.assets[4].bytes.toString(), `${HASH(NATIVE.aar)}  ${NATIVE.manifest.android.file}\n`);
});
test('APK signer, package, version and SDK are pinned', () => {
  const signer = `Signer #1 certificate SHA-256 digest: ${publisher.CERTIFICATE}`;
  const badging = "package: name='app.autopilot.android' versionCode='3' versionName='0.1.2'\nsdkVersion:'26'\n";
  publisher.verifyApkMetadata(signer, badging, VERSION);
  assert.throws(() => publisher.verifyApkMetadata(signer.replace(publisher.CERTIFICATE, '0'.repeat(64)), badging, VERSION), /signer/);
  for (const bad of [badging.replace("versionCode='3'", "versionCode='2'"), badging.replace("name='app.autopilot.android'", "name='app.autopilot.android.debug'"), badging.replace("sdkVersion:'26'", "sdkVersion:'29'")]) assert.throws(() => publisher.verifyApkMetadata(signer, bad, VERSION), /does not match/);
  assert.throws(() => publisher.verifyApkMetadata(signer, badging + 'application-debuggable', VERSION), /debuggable/);
});
test('actual aapt2 35 minSdkVersion output is accepted alongside the legacy spelling', () => {
  const signer = `Signer #1 certificate SHA-256 digest: ${publisher.CERTIFICATE}`;
  // Captured from SDK build-tools/35.0.0/aapt2.exe dump badging on the signed APK.
  const badging = "package: name='app.autopilot.android' versionCode='3' versionName='0.1.2' platformBuildVersionName='15' platformBuildVersionCode='35' compileSdkVersion='35' compileSdkVersionCodename='15'\nminSdkVersion:'26'\ntargetSdkVersion:'35'\nuses-permission: name='android.permission.INTERNET'\n";
  publisher.verifyApkMetadata(signer, badging, VERSION);
  publisher.verifyApkMetadata(signer, badging.replace(/\n/g, '\r\n'), VERSION);
  publisher.verifyApkMetadata(signer, badging.replace('minSdkVersion:', 'sdkVersion:'), VERSION);
  for (const extra of ["minSdkVersion:'26'\n", "minSdkVersion:'29'\n", "sdkVersion:'26'\n", "sdkVersion:'29'\n", "sdkVersion:'invalid'\n"]) assert.throws(() => publisher.verifyApkMetadata(signer, badging + extra, VERSION), /does not match/);
  assert.throws(() => publisher.verifyApkMetadata(signer, badging.replace("minSdkVersion:'26'", "minSdkVersion:'29'"), VERSION), /does not match/);
});
test('dry-run preparation rejects a mislabeled old signed APK before touching publication', () => {
  const files = new Map([[path.join(ROOT, 'android/app/build.gradle'), GRADLE], [path.join(ROOT, 'dist/android/Autopilot-Android-0.1.2.apk'), Buffer.from('old APK')]]);
  const signer = `Signer #1 certificate SHA-256 digest: ${publisher.CERTIFICATE}`;
  const oldBadging = "package: name='app.autopilot.android' versionCode='2' versionName='0.1.1'\nsdkVersion:'26'\n";
  assert.throws(() => publisher.prepareRelease({ root: ROOT, read: name => files.get(name), verifyApk: (file, version) => publisher.verifyApkMetadata(signer, oldBadging, version) }), /does not match/);
});
test('source archives reject stale files, account/signing data, traversal and duplicates', () => {
  const readLocal = name => Buffer.from(new Map(SOURCES).get(name) || 'private');
  assert.equal(publisher.verifySourceZip(zip(SOURCES), VERSION, readLocal), SOURCES.length);
  assert.throws(() => publisher.verifySourceZip(zip([[SOURCES[0][0], GRADLE.replace('0.1.2', '0.1.1')], SOURCES[1]]), VERSION, readLocal), /stale/);
  for (const name of ['android/private.jks', 'android/provider.enc', 'android/.env', 'android/.data/account.json', 'android/../secrets.txt', 'android/build/config.json']) assert.throws(() => publisher.verifySourceZip(zip([...SOURCES, [name, 'private']]), VERSION, readLocal), /Private/);
  assert.throws(() => publisher.verifySourceZip(zip([...SOURCES, SOURCES[0]]), VERSION, readLocal), /duplicate/);
});
test('manifest rejects unsupported fields, unsafe notes and foreign download origins', () => {
  const manifest = fixture().manifest;
  assert.throws(() => publisher.validateManifest({ ...manifest, token: 'secret' }), /fields/);
  assert.throws(() => publisher.validateManifest({ ...manifest, notes: '\u202e hidden' }), /Unsafe/);
  assert.throws(() => publisher.validateManifest({ ...manifest, notes: 'x'.repeat(4097) }), /oversized/);
  assert.throws(() => publisher.validateManifest({ ...manifest, apkUrl: 'https://attacker.invalid/app.apk' }), /URL/);
});

test('source fixture catalog is bounded, immutable and restricted to exact reserved test paths and sizes', () => {
  assert.ok(sourceFixtures.SOURCE_FIXTURES.length <= 16);
  assert.equal(Object.isFrozen(sourceFixtures.SOURCE_FIXTURES), true);
  assert.equal(sourceFixtures.validateFixtureSet(sourceReader(SOURCES)).size, sourceFixtures.SOURCE_FIXTURES.length + 1);
  for (const patch of [{ path: 'android/app/src/main/res/raw/production-key.pem' }, { path: 'android/app/src/test/resources/other.p12' },
    { path: 'android/source-fixtures/../production.pem' }, { sizeBytes: 0 }, { sizeBytes: 65537 }, { sha256: '0'.repeat(64) }]) {
    const changed = sourceFixtures.SOURCE_FIXTURES.map((entry, index) => ({ ...entry, ...(index === 0 ? patch : {}) }));
    assert.throws(() => sourceFixtures.validateFixtureManifest(changed), /manifest|scope/);
  }
  assert.throws(() => sourceFixtures.validateFixtureManifest([...sourceFixtures.SOURCE_FIXTURES, sourceFixtures.SOURCE_FIXTURES[0]]), /inventory/);
});

test('every approved fixture and executing manifest must match pins even when ZIP and local bytes agree', () => {
  for (const entry of sourceFixtures.SOURCE_FIXTURES) {
    const changed = SOURCES.map(([name, content]) => { const bytes = Buffer.from(content); if (name === entry.path) bytes[0] ^= 1; return [name, bytes]; });
    assert.throws(() => publisher.verifySourceZip(zip(changed), VERSION, sourceReader(changed)), /SHA-256/);
    const missing = SOURCES.filter(([name]) => name !== entry.path);
    assert.throws(() => publisher.verifySourceZip(zip(missing), VERSION, sourceReader(SOURCES)), /missing required offline TLS fixtures/);
    assert.throws(() => publisher.verifySourceZip(zip(SOURCES), VERSION, sourceReader(missing)), /missing required fixture/);
  }
  const manifestChanged = SOURCES.map(([name, value]) => [name, name === sourceFixtures.MANIFEST_PATH ? Buffer.from(value.toString().replace("'use strict'", "'use other!'")) : value]);
  assert.throws(() => publisher.verifySourceZip(zip(manifestChanged), VERSION, sourceReader(manifestChanged)), /source manifest SHA-256/);
  const noManifest = SOURCES.filter(([name]) => name !== sourceFixtures.MANIFEST_PATH);
  assert.throws(() => publisher.verifySourceZip(zip(noManifest), VERSION, sourceReader(SOURCES)), /source manifest/);
});

test('source ZIP cannot extend fixture exceptions into production, unknown names, casing, traversal or links', () => {
  const key = sourceFixtures.SOURCE_FIXTURES[1], keyBytes = sourceReader(SOURCES)(key.path);
  for (const name of ['android/app/src/main/res/raw/test-key.pem', 'android/source-fixtures/other-key.pem', 'android/app/src/test/resources/other.p12',
    'android/source-fixtures/route-inspector/../route-inspector/trusted-key.pem', key.path + ':secret', key.path + '.', key.path + ' ', key.path.replaceAll('/', '\\')]) {
    const expanded = [...SOURCES, [name, keyBytes]];
    assert.throws(() => publisher.verifySourceZip(zip(expanded), VERSION, sourceReader(expanded)), /Private/);
  }
  for (const attributes of [{ unixMode: 0o120777 }, { unixMode: 0o040755 }, { dosAttributes: 0x400 }]) {
    assert.throws(() => publisher.verifySourceZip(zip(SOURCES.map(([name, bytes]) => [name, bytes, name === key.path ? attributes : {}])), VERSION, sourceReader(SOURCES)), /reparse/);
  }
  const wrongCase = SOURCES.map(([name, bytes]) => [name === key.path ? name.replace('trusted-key', 'Trusted-key') : name, bytes]);
  assert.throws(() => publisher.verifySourceZip(zip(wrongCase), VERSION, sourceReader(SOURCES)), /casing/);
  assert.throws(() => sourceFixtures.validateFixtureBytes('android/app/src/main/res/raw/test-key.pem', keyBytes), /unapproved/);
});

function temporaryFixtureTree(t) {
  const parent = fs.realpathSync(os.tmpdir()), root = fs.mkdtempSync(path.join(parent, 'autopilot-source-fixtures-'));
  t.after(() => {
    const resolved = fs.realpathSync(root); assert.equal(path.dirname(resolved), parent); assert.ok(path.basename(resolved).startsWith('autopilot-source-fixtures-'));
    fs.rmSync(resolved, { recursive: true, force: true });
  });
  for (const [name, bytes] of SOURCES) { const target = path.join(root, ...name.split('/')); fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, bytes); }
  return { root, android: path.join(root, 'android') };
}

test('filesystem fixtures reject missing/modified/miscased bytes and linked fixture directories', t => {
  const { root, android } = temporaryFixtureTree(t), key = path.join(root, ...sourceFixtures.SOURCE_FIXTURES[1].path.split('/'));
  assert.equal(sourceFixtures.readFilesystemFixtures(android).size, sourceFixtures.SOURCE_FIXTURES.length + 1);
  const original = fs.readFileSync(key);
  const renamed = path.join(path.dirname(key), 'Trusted-key.pem'); fs.renameSync(key, renamed);
  assert.throws(() => sourceFixtures.readFilesystemFixtures(android), /casing|missing/); fs.renameSync(renamed, key);
  fs.unlinkSync(key); assert.throws(() => sourceFixtures.readFilesystemFixtures(android), /missing/);
  fs.writeFileSync(key, Buffer.concat([original, Buffer.from('extra')])); assert.throws(() => sourceFixtures.readFilesystemFixtures(android), /size|SHA-256/);
  fs.writeFileSync(key, original);
  const directory = path.join(android, 'source-fixtures'), relocated = path.join(root, 'relocated-fixtures');
  fs.renameSync(directory, relocated); fs.symlinkSync(relocated, directory, process.platform === 'win32' ? 'junction' : 'dir');
  assert.throws(() => sourceFixtures.readFilesystemFixtures(android), /reparse|symlink/);
});

test('PowerShell source exporter preserves only exact pinned fixtures and refuses tampered/missing/unknown fixtures', { skip: process.platform !== 'win32' }, t => {
  const { root, android } = temporaryFixtureTree(t);
  for (const tool of ['package-source.ps1', 'set-source-zip-modes.cjs']) fs.copyFileSync(path.join(__dirname, tool), path.join(android, 'tools', tool));
  const publicTestKey = sourceReader(SOURCES)(sourceFixtures.SOURCE_FIXTURES[1].path);
  fs.writeFileSync(path.join(android, 'real-user-key.pem'), publicTestKey);
  const invoke = output => spawnSync(path.join(process.env.SystemRoot, 'System32/WindowsPowerShell/v1.0/powershell.exe'),
    ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', path.join(android, 'tools/package-source.ps1'), '-OutputPath', output],
    { encoding: 'utf8', windowsHide: true, timeout: 30000, maxBuffer: 2 * 1024 * 1024 });
  const output = path.join(root, 'fixture-source.zip'), result = invoke(output);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  const readLocal = name => { try { return fs.readFileSync(path.join(root, ...name.split('/'))); } catch { return null; } };
  assert.equal(publisher.verifySourceZip(fs.readFileSync(output), VERSION, readLocal), SOURCES.length + 2);
  const key = path.join(root, ...sourceFixtures.SOURCE_FIXTURES[1].path.split('/')), original = fs.readFileSync(key);
  fs.writeFileSync(key, Buffer.concat([original, Buffer.from('changed')]));
  const tampered = path.join(root, 'tampered.zip'); assert.notEqual(invoke(tampered).status, 0); assert.equal(fs.existsSync(tampered), false);
  fs.unlinkSync(key); const missing = path.join(root, 'missing.zip'); assert.notEqual(invoke(missing).status, 0); assert.equal(fs.existsSync(missing), false);
  fs.writeFileSync(key, original);
  fs.writeFileSync(path.join(android, 'source-fixtures/route-inspector/unknown.pem'), publicTestKey);
  assert.notEqual(invoke(path.join(root, 'unknown.zip')).status, 0);
});
test('credential lookup is noninteractive, shell-free and never printed', () => {
  let invoked = false;
  const token = publisher.credentials({}, (file, args, options) => {
    invoked = true; assert.equal(file, 'git'); assert.deepEqual(args, ['credential', 'fill']); assert.equal(options.shell, false);
    assert.equal(options.env.GIT_TERMINAL_PROMPT, '0'); assert.equal(options.env.GCM_INTERACTIVE, 'Never');
    assert.equal(options.input, 'protocol=https\nhost=github.com\n\n');
    return { status: 0, stdout: 'protocol=https\nhost=github.com\nusername=test\npassword=fixture-only\n' };
  });
  assert.equal(invoked, true); assert.equal(token, 'fixture-only');
  assert.equal(publisher.credentials({ GH_TOKEN: 'environment-only' }, () => assert.fail('must not call git')), 'environment-only');
});
test('credentials only reach exact GitHub API/upload origins and redirects are not followed', async () => {
  const requests = [];
  const api = publisher.createGitHubApi('fixture-token', async (url, options) => { requests.push({ url, options }); return { ok: true, status: 200, json: async () => ({}) }; });
  await api.get('/releases/tags/android-v0.1.2');
  assert.equal(requests[0].options.redirect, 'manual');
  assert.equal(requests[0].options.headers.Authorization, 'Bearer fixture-token');
  for (const url of ['https://attacker.invalid/repos/gohrayson/autopilot-android/releases', 'https://api.github.com.attacker.invalid/repos/gohrayson/autopilot-android/releases', 'https://api.github.com/repos/somebody/other/releases']) assert.throws(() => publisher.trustedApiUrl(url), /untrusted/);
  assert.throws(() => publisher.trustedUploadUrl('https://uploads.github.com/repos/gohrayson/other/releases/71/assets{?name,label}', 71, 'a.apk'), /untrusted/);
  await assert.rejects(publisher.createGitHubApi('fixture-token', async () => ({ ok: false, status: 302 })).get('/releases/tags/v1'), /HTTP 302/);
});
test('draft mode uploads and verifies all assets without publishing', async () => {
  const prepared = fixture(), fake = fakeApi(prepared);
  const result = await publisher.publishRelease(prepared, fake.api);
  assert.equal(result.published, false);
  assert.equal(fake.calls.filter(call => call[0] === 'UPLOAD').length, prepared.assets.length);
  assert.equal(fake.calls.some(call => call[0] === 'PATCH'), false);
  assert.equal(fake.calls.filter(call => call[0] === 'GET' && call[1].startsWith('/releases/assets/')).length, prepared.assets.length);
});
test('publish becomes visible only after every remote digest and final draft are verified', async () => {
  const prepared = fixture(), fake = fakeApi(prepared);
  const result = await publisher.publishRelease(prepared, fake.api, { publish: true });
  assert.equal(result.published, true);
  assert.deepEqual(fake.calls.at(-1), ['PATCH', '/releases/71', { tag_name: prepared.tag, draft: false, prerelease: false, make_latest: 'true', body: prepared.manifest.notes }]);
  assert.deepEqual(fake.calls.at(-2), ['GET', '/releases/71']);
});

test('publication explicitly preserves the immutable updater tag when omitted-tag PATCH would rewrite it', async () => {
  const prepared = fixture(), omitted = fakeApi(prepared, { draftExisting: true });
  const rewritten = await omitted.api.patch('/releases/71', { draft: false, prerelease: false });
  assert.equal(rewritten.tag_name, 'untagged-fixture');
  const protectedDraft = fakeApi(prepared, { draftExisting: true });
  assert.equal((await publisher.publishRelease(prepared, protectedDraft.api, { publish: true })).published, true);
  const final = await protectedDraft.api.get('/releases/71');
  assert.equal(final.tag_name, prepared.tag); assert.equal(final.draft, false); assert.equal(final.prerelease, false);
  assert.ok(prepared.manifest.apkUrl.includes('/releases/download/' + final.tag_name + '/'));
});

test('publication rejects changed release IDs, tags, API origins or nonstable response flags', async () => {
  const prepared = fixture();
  for (const publicationResponse of [{ id: 72 }, { tag_name: 'untagged-fixture' }, { url: `${BASE}/releases/72` }, { draft: true }, { prerelease: true }, { prerelease: undefined }]) {
    const fake = fakeApi(prepared, { draftExisting: true, publicationResponse });
    await assert.rejects(publisher.publishRelease(prepared, fake.api, { publish: true }), /publication response/);
    assert.equal(fake.calls.filter(call => call[0] === 'PATCH').length, 1);
  }
});
test('matching drafts resume without duplicate uploads; public releases are immutable', async () => {
  const prepared = fixture(), resumed = fakeApi(prepared, { draftExisting: true });
  await publisher.publishRelease(prepared, resumed.api, { publish: true });
  assert.equal(resumed.calls.some(call => call[0] === 'UPLOAD' || call[0] === 'POST'), false);
  const existing = fakeApi(prepared, { existingPublic: true });
  await assert.rejects(publisher.publishRelease(prepared, existing.api, { publish: true }), /overwrite existing public/);
  assert.equal(existing.calls.length, 1);
});
test('an exact draft invisible to tag lookup resumes via release listing without duplicate POST or uploads', async () => {
  const prepared = unifiedFixture().prepare(), fake = fakeApi(prepared, { draftExisting: true, tagInvisible: true });
  assert.equal((await publisher.publishRelease(prepared, fake.api)).published, false);
  assert.ok(fake.calls.some(call => call[0] === 'GET' && call[1] === '/releases?per_page=100&page=1'));
  assert.equal(fake.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
  assert.equal((await publisher.publishRelease(prepared, fake.api, { publish: true })).published, true);
  assert.equal(fake.calls.some(call => call[0] === 'POST' || call[0] === 'UPLOAD'), false);
  assert.equal(fake.calls.filter(call => call[0] === 'PATCH').length, 1);
  assert.equal(fake.calls.at(-1)[2].tag_name, prepared.tag);
});

test('draft discovery checks later pages and completes enumeration before creating a new release', async () => {
  const prepared = fixture();
  const first = Array.from({ length: 100 }, (_, i) => releaseRecord(prepared, 1000 + i, { name: `Other release ${i}`, tag_name: `other-v${i}`, draft: false }));
  const resumed = fakeApi(prepared, { draftExisting: true, tagInvisible: true, releasePages: [first, [releaseRecord(prepared)]] });
  await publisher.publishRelease(prepared, resumed.api);
  assert.ok(resumed.calls.some(call => call[1] === '/releases?per_page=100&page=2'));
  assert.equal(resumed.calls.some(call => call[0] === 'POST' || call[0] === 'UPLOAD'), false);
  const created = fakeApi(prepared, { tagInvisible: true, releasePages: [first, []] });
  await publisher.publishRelease(prepared, created.api);
  const pageIndex = created.calls.findIndex(call => call[1] === '/releases?per_page=100&page=2');
  const postIndex = created.calls.findIndex(call => call[0] === 'POST');
  assert.ok(pageIndex >= 0 && postIndex > pageIndex);
  assert.equal(created.calls.filter(call => call[0] === 'POST').length, 1);
});

test('duplicate matching drafts and public conflicts are refused even when tag lookup returns 404', async () => {
  const prepared = fixture();
  for (const records of [[releaseRecord(prepared), releaseRecord(prepared, 72)], [releaseRecord(prepared, 72, { draft: false })],
    [releaseRecord(prepared), releaseRecord(prepared, 72, { draft: false })]]) {
    const fake = fakeApi(prepared, { draftExisting: true, tagInvisible: true, releasePages: [records] });
    await assert.rejects(publisher.publishRelease(prepared, fake.api, { publish: true }), /Ambiguous|conflicting public/);
    assert.equal(fake.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
  }
  const visible = fakeApi(prepared, { draftExisting: true, releasePages: [[releaseRecord(prepared), releaseRecord(prepared, 72)]] });
  await assert.rejects(publisher.publishRelease(prepared, visible.api), /Ambiguous/);
  assert.equal(visible.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
  const fullFirstPage = [releaseRecord(prepared), ...Array.from({ length: 99 }, (_, i) => releaseRecord(prepared, 1000 + i, { name: `Other ${i}`, tag_name: `other-${i}` }))];
  for (const later of [releaseRecord(prepared, 72), releaseRecord(prepared, 72, { draft: false })]) {
    const paged = fakeApi(prepared, { draftExisting: true, tagInvisible: true, releasePages: [fullFirstPage, [later]] });
    await assert.rejects(publisher.publishRelease(prepared, paged.api), /Ambiguous|conflicting public/);
    assert.equal(paged.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
  }
});

test('draft discovery requires exact name, tag, stable draft, ID and canonical API/upload identity', async () => {
  const prepared = fixture();
  for (const patch of [{ name: 'A different release' }, { tag_name: 'untagged-fixture' }, { prerelease: true },
    { id: 0 }, { url: 'https://api.github.com/repos/other/project/releases/71' },
    { upload_url: null }, { upload_url: 'https://uploads.github.com/repos/other/project/releases/71/assets{?name,label}' }]) {
    const fake = fakeApi(prepared, { draftExisting: true, tagInvisible: true, releasePages: [[releaseRecord(prepared, 71, patch)]] });
    await assert.rejects(publisher.publishRelease(prepared, fake.api, { publish: true }), /identity|untrusted/);
    assert.equal(fake.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
  }
  const disagreement = fakeApi(prepared, { draftExisting: true, releasePages: [[]] });
  await assert.rejects(publisher.publishRelease(prepared, disagreement.api), /disagree/);
  assert.equal(disagreement.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
});

test('malformed, repeated or page-bound release listings fail closed before creation or upload', async () => {
  const prepared = fixture();
  const pages = Array.from({ length: 10 }, (_, page) => Array.from({ length: 100 }, (_, i) =>
    releaseRecord(prepared, 1000 + page * 100 + i, { name: `Other ${page}-${i}`, tag_name: `other-${page}-${i}` })));
  const oversized = [[...pages[0], releaseRecord(prepared, 999999, { name: 'Other overflow', tag_name: 'other-overflow' })]];
  for (const releasePages of [[false], oversized, [pages[0], [pages[0][0]]], pages]) {
    const fake = fakeApi(prepared, { tagInvisible: true, releasePages });
    await assert.rejects(publisher.publishRelease(prepared, fake.api), /enumerate|repeated|page bound/);
    assert.equal(fake.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
    assert.equal(fake.calls.some(call => call[1] === '/releases?per_page=100&page=11'), false);
  }
});

test('a listed candidate is rechecked by ID and known bad assets are refused before filling missing assets', async () => {
  const prepared = fixture(), changed = fakeApi(prepared, { draftExisting: true, tagInvisible: true });
  const changedGet = changed.api.get;
  changed.api.get = async suffix => {
    const result = await changedGet(suffix);
    return suffix === '/releases/71' ? { ...result, tag_name: 'changed-after-listing' } : result;
  };
  await assert.rejects(publisher.publishRelease(prepared, changed.api), /identity/);
  assert.equal(changed.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
  for (const unexpected of [true, false]) {
    const fake = fakeApi(prepared, { draftExisting: true, tagInvisible: true }), original = fake.api.get;
    fake.api.get = async suffix => {
      const result = await original(suffix);
      if (suffix !== '/releases/71/assets?per_page=100') return result;
      const partial = result.slice(1).map(item => ({ ...item }));
      if (unexpected) partial.push({ ...result[0], id: 999, name: 'unreviewed-file.txt' });
      else partial.at(-1).digest = 'sha256:' + '0'.repeat(64);
      return partial;
    };
    await assert.rejects(publisher.publishRelease(prepared, fake.api), /unexpected|differs/);
    assert.equal(fake.calls.some(call => ['POST', 'UPLOAD', 'PATCH'].includes(call[0])), false);
  }
});

test('hash mismatch, foreign upload origin and duplicate draft assets block publication', async () => {
  const prepared = fixture();
  for (const options of [{ mismatch: true }, { badUploadOrigin: true }, { draftExisting: true, duplicate: true }]) {
    const fake = fakeApi(prepared, options);
    await assert.rejects(publisher.publishRelease(prepared, fake.api, { publish: true }));
    assert.equal(fake.calls.some(call => call[0] === 'PATCH'), false);
  }
});

test('unified release keeps Android schema and adds verified setup/portable/windows manifest with full checksums', () => {
  const prepared = unifiedFixture().prepare();
  assert.equal(prepared.tag, 'android-v0.4.0');assert.deepEqual(Object.keys(prepared.manifest), ['schemaVersion', 'packageName', 'versionName', 'versionCode', 'minSdk', 'apkUrl', 'sha256', 'sizeBytes', 'notes', 'publishedAt']);
  assert.deepEqual(prepared.assets.map(asset => asset.name), ['Autopilot-Android-0.4.0.apk', 'latest.json', 'Autopilot-Android-0.4.0-source.zip', NATIVE.manifest.android.file, NATIVE.manifest.android.file + '.sha256', 'Autopilot-0.4.0-setup.exe', 'Autopilot-0.4.0-portable.exe', 'windows-latest.json', 'SHA256SUMS']);
  assert.deepEqual(Object.keys(prepared.windowsManifest).sort(), ['schemaVersion','packageName','arch','versionName','installerUrl','sha256','sizeBytes','notes','publishedAt'].sort());
  assert.equal(prepared.windowsManifest.packageName, 'local.autopilot.proxy');assert.equal(prepared.windowsManifest.arch, 'x64');
  const installer = prepared.assets.find(asset => asset.name.endsWith('-setup.exe'));
  assert.equal(prepared.windowsManifest.sha256, HASH(installer.bytes));assert.equal(prepared.windowsManifest.sizeBytes, installer.bytes.length);
  assert.equal(prepared.windowsManifest.installerUrl, 'https://github.com/gohrayson/autopilot-android/releases/download/android-v0.4.0/Autopilot-0.4.0-setup.exe');
  assert.deepEqual(JSON.parse(prepared.assets.find(asset => asset.name === 'windows-latest.json').bytes), prepared.windowsManifest);
  assert.equal(prepared.assets.at(-1).bytes.toString(), prepared.assets.slice(0,-1).map(asset => `${HASH(asset.bytes)}  ${asset.name}\n`).join(''));
});
test('unified version mismatch and stale Windows product identity stop preparation before publication', () => {
  for (const options of [{ desktopVersion:'0.3.3' },{exeVersion:'0.3.3'},{contractVersion:'0.3.3'},{desktopContractVersion:'0.3.3'}]) assert.throws(() => unifiedFixture(options).prepare(), /match|differs/);
  const f=unifiedFixture();f.files.set(path.join(ROOT,'dist/Autopilot-0.4.0-setup.exe'),windowsExe('0.4.0','Other product'));assert.throws(f.prepare,/identity/);
  const missing=unifiedFixture();missing.files.delete(path.join(ROOT,'dist/Autopilot-0.4.0-portable.exe'));assert.throws(missing.prepare,/not found/);
});
test('Windows identity checks require an actual PE/NSIS header and unambiguous resource version', () => {
  assert.deepEqual(publisher.verifyWindowsExecutable(windowsExe(),'0.4.0','setup'),{sha256:HASH(windowsExe()),sizeBytes:windowsExe().length});
  for (const mutate of [bytes=>bytes.fill(0,0,2),bytes=>bytes.writeUInt32LE(0xffffffff,0x3c),bytes=>bytes.writeUInt32LE(0,64),bytes=>bytes.fill(0,96,112)]) {const bytes=windowsExe();mutate(bytes);assert.throws(()=>publisher.verifyWindowsExecutable(bytes,'0.4.0','setup'),/header|PE\/NSIS/);}
  assert.throws(()=>publisher.verifyWindowsExecutable(Buffer.concat([windowsExe(),versionInfo('ProductName','Autopilot')]),'0.4.0','setup'),/ambiguous/);
  assert.throws(()=>publisher.verifyWindowsExecutable(windowsExe(),'0.4.1','portable'),/identity/);
});
test('Windows update manifest is exact and hashes the installer under the same immutable tag', () => {
  const m=unifiedFixture().prepare().windowsManifest;publisher.validateWindowsManifest(m);
  for (const patch of [{token:'secret'},{arch:'arm64'},{packageName:'other'},{versionName:'0.4.1'},{installerUrl:m.installerUrl.replace('android-v0.4.0','other-tag')},{sha256:'0'},{sizeBytes:0},{notes:'\u202eunsafe'},{publishedAt:'not a date'}]) assert.throws(()=>publisher.validateWindowsManifest({...m,...patch}));
});
test('only exact pinned GeoIP entry may exceed ordinary source limit and it must match manifest/hash/local bytes', () => {
  const f=unifiedFixture(),readLocal=name=>f.read(path.join(ROOT,...name.split('/')));
  assert.equal(publisher.verifySourceZip(zip(f.source),f.version,readLocal),f.source.length);
  for(const name of ['android/app/src/main/assets/other.metadb','android/app/src/main/assets/GEOIP.metadb']) assert.throws(()=>publisher.verifySourceZip(zip([...f.source,[name,Buffer.alloc(4*1024*1024+1)]]),f.version,readLocal),/Unsafe|casing/);
  const bad=f.source.map(([name,bytes])=>name.endsWith('geoip-manifest.json')?[name,JSON.stringify({name:'geoip.metadb',size:4*1024*1024+7,sha256:'0'.repeat(64)})]:[name,bytes]);
  assert.throws(()=>publisher.verifySourceZip(zip(bad),f.version,name=>Buffer.from(new Map(bad).get(name))),/pinned manifest/);
  const oversize=f.source.map(([name,bytes])=>name.endsWith('/geoip.metadb')?[name,Buffer.alloc(12*1024*1024+1)]:[name,bytes]);assert.throws(()=>publisher.verifySourceZip(zip(oversize),f.version,readLocal),/Unsafe/);
  assert.throws(()=>publisher.verifySourceZip(zip(f.source.filter(([name])=>!name.endsWith('geoip-manifest.json'))),f.version,readLocal),/must include/);
});
test('unified draft uploads all assets once and publication remains immutable with verified remote digests',async()=>{
  const prepared=unifiedFixture().prepare(),draft=fakeApi(prepared);const result=await publisher.publishRelease(prepared,draft.api);
  assert.equal(result.published,false);assert.equal(result.windowsUpdateUrl,'https://github.com/gohrayson/autopilot-android/releases/latest/download/windows-latest.json');assert.equal(draft.calls.filter(call=>call[0]==='UPLOAD').length,prepared.assets.length);assert.equal(draft.calls.some(call=>call[0]==='PATCH'),false);
  const resumed=fakeApi(prepared,{draftExisting:true});await publisher.publishRelease(prepared,resumed.api,{publish:true});assert.equal(resumed.calls.some(call=>call[0]==='UPLOAD'||call[0]==='POST'),false);assert.equal(resumed.calls.at(-1)[0],'PATCH');
  const publicRelease=fakeApi(prepared,{existingPublic:true});await assert.rejects(publisher.publishRelease(prepared,publicRelease.api,{publish:true}),/overwrite/);assert.equal(publicRelease.calls.length,1);
  const mismatched=fakeApi(prepared,{draftExisting:true,mismatch:true});await assert.rejects(publisher.publishRelease(prepared,mismatched.api,{publish:true}),/differs/);assert.equal(mismatched.calls.some(call=>call[0]==='PATCH'),false);
});

test('publisher requires pinned native identities and exact AAR, Windows and corresponding-source bytes', () => {
  for (const name of ['android/app/libs/' + NATIVE.manifest.android.file, 'vendor/mihomo/mihomo.exe', 'android/native/' + NATIVE.manifest.source.file]) {
    const f = unifiedFixture(), key = path.join(ROOT, ...name.split('/'));
    const original = f.files.get(key); f.files.set(key, Buffer.alloc(original.length, 45));
    assert.throws(f.prepare, /SHA-256/);
    f.files.delete(key); assert.throws(f.prepare, /missing/);
  }
  const f = unifiedFixture();
  f.files.set(path.join(ROOT, 'android/native/mihomo-patch.json'), Buffer.from(JSON.stringify({ ...NATIVE.patch, capabilities: [] })));
  assert.throws(f.prepare, /capability/);
});

test('source ZIP requires pinned manifest, patch and full native source, with only the exact tar path above ordinary limit', () => {
  const large = nativeFixture(Buffer.alloc(4 * 1024 * 1024 + 1, 37));
  const source = [...SOURCES.slice(0, 2), ...large.sources, ...FIXTURE_SOURCES];
  const readLocal = name => { const bytes = new Map(source).get(name); return bytes === undefined ? null : Buffer.from(bytes); };
  assert.equal(publisher.verifySourceZip(zip(source), VERSION, readLocal), source.length);
  for (const required of large.sources.map(([name]) => name)) assert.throws(() => publisher.verifySourceZip(zip(source.filter(([name]) => name !== required)), VERSION, readLocal), /must include/);
  for (const name of ['android/native/other.tar.gz', 'android/native/Autopilot-fragment.1-corresponding-source.tar.gz']) assert.throws(() => publisher.verifySourceZip(zip([...source, [name, large.source]]), VERSION, readLocal), /Unsafe|casing/);
  const wrongPin = source.map(([name, bytes]) => name.endsWith('artifact-manifest.json') ? [name, JSON.stringify({ ...large.manifest, source: { ...large.manifest.source, sha256: '0'.repeat(64) } })] : [name, bytes]);
  assert.throws(() => publisher.verifySourceZip(zip(wrongPin), VERSION, name => Buffer.from(new Map(wrongPin).get(name))), /SHA-256/);
  const oversize = zip(source), end = oversize.length - 22;
  let at = oversize.readUInt32LE(end + 16);
  while (at < end) {
    const length = oversize.readUInt16LE(at + 28), name = oversize.subarray(at + 46, at + 46 + length).toString();
    if (name === 'android/native/' + large.manifest.source.file) { oversize.writeUInt32LE(128 * 1024 * 1024 + 1, at + 24); break; }
    at += 46 + length + oversize.readUInt16LE(at + 30) + oversize.readUInt16LE(at + 32);
  }
  assert.throws(() => publisher.verifySourceZip(oversize, VERSION, readLocal), /Unsafe/);
});
