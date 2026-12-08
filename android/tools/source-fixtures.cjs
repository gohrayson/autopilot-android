'use strict';

// Deliberately public, generated offline TLS test material. This executable
// manifest is the only private-file exception for source export/publication.
// Nothing supplied by a ZIP, JSON file or caller can extend the approved set.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const MANIFEST_PATH = 'android/tools/source-fixtures.cjs';
const MANIFEST_SHA256 = crypto.createHash('sha256').update(fs.readFileSync(__filename)).digest('hex');
const MAX_FIXTURE_COUNT = 16, MAX_FIXTURE_BYTES = 64 * 1024;
const SOURCE_FIXTURES = Object.freeze([
  { path: 'android/source-fixtures/route-inspector/trusted-cert.pem', sizeBytes: 2224, sha256: '037b285ea60296e2354419db26fffe4652e287832d726081ba4ca4568e71ec95', kind: 'certificate-chain', purpose: 'Owned offline route.autopilot.example TLS server and test CA chain.' },
  { path: 'android/source-fixtures/route-inspector/trusted-key.pem', sizeBytes: 1703, sha256: 'be97a10eb6bd6bacdc7386f3b96a4e67602acac270a084af7f9cdbb62672766f', kind: 'synthetic-private-key', purpose: 'Publicly committed RSA test key for route.autopilot.example only.' },
  { path: 'android/source-fixtures/route-inspector/untrusted-cert.pem', sizeBytes: 1114, sha256: '3b230066e3830ac500c3e2aa4d221db30b8c568f09217e831d3a069f9c231f82', kind: 'certificate', purpose: 'Owned offline self-signed untrusted-route.autopilot.example TLS server.' },
  { path: 'android/source-fixtures/route-inspector/untrusted-key.pem', sizeBytes: 1703, sha256: '7f44efa0658fdfeca5746f587a166787f716a87adb6b3c8a8d3b384121b066f2', kind: 'synthetic-private-key', purpose: 'Publicly committed RSA test key for untrusted-route.autopilot.example only.' },
  { path: 'android/app/src/debug/res/raw/route_inspector_fixture_ca.pem', sizeBytes: 1085, sha256: '499a8057564ee9d8b7ddd6745854d6538c8d2de656469bd0627ea8044a306119', kind: 'debug-ca-certificate', purpose: 'Public offline route fixture CA; debug resources only, no CA private key.' },
  { path: 'android/app/src/test/resources/route-inspector-untrusted.p12', sizeBytes: 2422, sha256: '8edfeb9f6b96ae2d8239023a3b6dcad9a734768c43ecb36b7256ad4aff827691', kind: 'synthetic-pkcs12', purpose: 'JVM loopback TLS failure test only: route-fixture.example, public password fixture-only.' },
  { path: 'android/app/src/debug/AndroidManifest.xml', sizeBytes: 312, sha256: '3dd1a05c1122abaaf403bf112ccc03cf5e8adcb4c5de887fdded6acb6751e145', kind: 'debug-manifest', purpose: 'Debug-only fixture network policy binding; release manifest is unaffected.' },
  { path: 'android/app/src/debug/res/xml/route_inspector_fixture_security.xml', sizeBytes: 578, sha256: 'ae020b9323f31a4e2406edec5a962b4a218a9ff44f18e18865b3114b1aaf59ac', kind: 'debug-trust-policy', purpose: 'Exact reserved route.autopilot.example trust only; system trust otherwise, no cleartext.' },
].map(entry => Object.freeze(entry)));
const APPROVED = new Map(SOURCE_FIXTURES.map(entry => [entry.path, entry]));
const FOLDED = new Map(SOURCE_FIXTURES.map(entry => [entry.path.toLowerCase(), entry.path]));
const REQUIRED_SOURCE_FILES = Object.freeze([...SOURCE_FIXTURES.map(entry => entry.path), MANIFEST_PATH,
  'android/source-fixtures/route-inspector/generate-certificates.ps1']);

function fail(message) { throw new Error(`Source TLS fixtures: ${message}`); }

// A reviewable, immutable manifest, not a configurable allowlist. Keep this
// validator available to tests/tooling without accepting manifests in export.
function validateFixtureManifest(candidate = SOURCE_FIXTURES) {
  if (!Array.isArray(candidate) || candidate.length !== SOURCE_FIXTURES.length || candidate.length > MAX_FIXTURE_COUNT) fail('invalid approved manifest inventory.');
  for (let index = 0; index < candidate.length; index++) {
    const entry = candidate[index], expected = SOURCE_FIXTURES[index];
    if (!entry || typeof entry !== 'object' || Array.isArray(entry) || Object.keys(entry).sort().join(',') !== 'kind,path,purpose,sha256,sizeBytes') fail('invalid approved manifest fields.');
    if (typeof entry.path !== 'string' || /[\\:\x00-\x1f\x7f]/.test(entry.path) || entry.path.split('/').some(part => !part || part === '.' || part === '..' || /[. ]$/.test(part))
        || !['android/source-fixtures/', 'android/app/src/debug/', 'android/app/src/androidTest/'].some(root => entry.path.startsWith(root)) && entry.path !== 'android/app/src/test/resources/route-inspector-untrusted.p12') fail('unapproved fixture path scope.');
    if (!Number.isSafeInteger(entry.sizeBytes) || entry.sizeBytes < 1 || entry.sizeBytes > MAX_FIXTURE_BYTES || entry.sizeBytes !== expected.sizeBytes) fail('invalid approved manifest size.');
    if (typeof entry.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(entry.sha256) || entry.sha256 !== expected.sha256) fail('invalid approved manifest SHA-256.');
    if (entry.path !== expected.path || entry.kind !== expected.kind || entry.purpose !== expected.purpose) fail('unapproved manifest path, kind or purpose.');
  }
  return SOURCE_FIXTURES;
}

function fixtureForPath(name) {
  if (typeof name !== 'string') fail('invalid fixture path.');
  const expected = FOLDED.get(name.toLowerCase());
  if (expected && name !== expected) fail(`unexpected fixture path casing: ${name}.`);
  return APPROVED.get(name) || null;
}

function validateFixtureBytes(name, value) {
  const fixture = fixtureForPath(name);
  if (!fixture) fail(`unapproved fixture path: ${name}.`);
  if (!Buffer.isBuffer(value) && !(value instanceof Uint8Array)) fail(`missing required fixture: ${name}.`);
  const bytes = Buffer.from(value);
  if (bytes.length !== fixture.sizeBytes || bytes.length > MAX_FIXTURE_BYTES) fail(`size differs from approved fixture: ${name}.`);
  if (crypto.createHash('sha256').update(bytes).digest('hex') !== fixture.sha256) fail(`SHA-256 differs from approved fixture: ${name}.`);
  return bytes;
}

function validateManifestSource(value) {
  if (!Buffer.isBuffer(value) && !(value instanceof Uint8Array)) fail('missing source manifest.');
  const bytes = Buffer.from(value);
  if (bytes.length > MAX_FIXTURE_BYTES || crypto.createHash('sha256').update(bytes).digest('hex') !== MANIFEST_SHA256) fail('source manifest SHA-256 differs from the executing approved catalog.');
  return bytes;
}

function certificates(bytes, count) {
  const text = bytes.toString('ascii');
  const blocks = text.match(/-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g) || [];
  if (blocks.length !== count || text.replace(/-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g, '').trim()) fail('unexpected certificate PEM contents.');
  return blocks.map(block => new crypto.X509Certificate(block));
}

function verifyCertificate(certificate, subject, dns, isCa) {
  if (certificate.subject !== `CN=${subject}` || certificate.subjectAltName !== (dns ? `DNS:${dns}` : undefined) || certificate.ca !== isCa) fail('certificate identity is not the reserved offline fixture identity.');
  if (Date.parse(certificate.validFrom) !== Date.UTC(2025, 0, 1) || Date.parse(certificate.validTo) !== Date.UTC(2040, 0, 1)) fail('unexpected offline certificate validity.');
  if (certificate.publicKey.asymmetricKeyType !== 'rsa' || certificate.publicKey.asymmetricKeyDetails.modulusLength !== 2048) fail('unexpected offline certificate key type.');
}

function publicKeyBytes(key) { return key.export({ type: 'spki', format: 'der' }); }
function verifyKey(bytes, certificate) {
  if (!/^-----BEGIN PRIVATE KEY-----\r?\n[A-Za-z0-9+/=\r\n]+\r?\n-----END PRIVATE KEY-----\s*$/.test(bytes.toString('ascii'))) fail('unexpected synthetic private-key PEM format.');
  const key = crypto.createPrivateKey(bytes);
  if (key.asymmetricKeyType !== 'rsa' || key.asymmetricKeyDetails.modulusLength !== 2048 || !publicKeyBytes(crypto.createPublicKey(key)).equals(publicKeyBytes(certificate.publicKey))) fail('synthetic certificate/private-key pair does not match.');
}

function validateFixtureSet(readLocal) {
  validateFixtureManifest();
  const contents = new Map();
  for (const fixture of SOURCE_FIXTURES) {
    let value; try { value = readLocal(fixture.path); } catch (error) {
      if (error.message?.startsWith('Source TLS fixtures:')) throw error;
      fail(`missing required fixture: ${fixture.path}.`);
    }
    contents.set(fixture.path, validateFixtureBytes(fixture.path, value));
  }
  contents.set(MANIFEST_PATH, validateManifestSource(readLocal(MANIFEST_PATH)));
  // P12 has no dependency-free Node decoder. Its reviewed certificate is the
  // self-signed route-fixture.example (2025-2040); its entire container is pinned
  // above. The PEM identities, signatures and key pairs are also checked here.
  const [trusted, chainCa] = certificates(contents.get(SOURCE_FIXTURES[0].path), 2);
  const [untrusted] = certificates(contents.get(SOURCE_FIXTURES[2].path), 1);
  const [debugCa] = certificates(contents.get(SOURCE_FIXTURES[4].path), 1);
  verifyCertificate(trusted, 'route.autopilot.example', 'route.autopilot.example', false);
  verifyCertificate(untrusted, 'untrusted-route.autopilot.example', 'untrusted-route.autopilot.example', false);
  verifyCertificate(debugCa, 'Autopilot owned route test CA', null, true);
  if (!chainCa.raw.equals(debugCa.raw) || debugCa.issuer !== debugCa.subject || !debugCa.verify(debugCa.publicKey) || trusted.issuer !== debugCa.subject || !trusted.verify(debugCa.publicKey) || untrusted.issuer !== untrusted.subject || !untrusted.verify(untrusted.publicKey)) fail('invalid synthetic certificate chain or self-signature.');
  if (publicKeyBytes(trusted.publicKey).equals(publicKeyBytes(untrusted.publicKey)) || publicKeyBytes(trusted.publicKey).equals(publicKeyBytes(debugCa.publicKey)) || publicKeyBytes(untrusted.publicKey).equals(publicKeyBytes(debugCa.publicKey))) fail('synthetic certificate roles must have separate keys.');
  verifyKey(contents.get(SOURCE_FIXTURES[1].path), trusted);
  verifyKey(contents.get(SOURCE_FIXTURES[3].path), untrusted);
  return contents;
}

// Validate each actual directory entry before opening it. A case-insensitive
// Windows lookup must not quietly admit a renamed path or a junction/symlink.
function readFilesystemFixtures(androidRoot) {
  const root = path.resolve(androidRoot);
  const rootStat = fs.lstatSync(root);
  if (!rootStat.isDirectory() || rootStat.isSymbolicLink() || fs.realpathSync(root).toLowerCase() !== root.toLowerCase()) fail('source root must be a real directory without reparse/escaping.');
  return validateFixtureSet(name => {
    const parts = name.split('/');
    if (parts.shift() !== 'android' || parts.some(part => !part || part === '.' || part === '..' || /[\\:]/.test(part))) fail('unsafe approved fixture path.');
    let current = root;
    for (let index = 0; index < parts.length; index++) {
      if (!fs.readdirSync(current).includes(parts[index])) fail(`missing required fixture or unexpected path casing: ${name}.`);
      current = path.join(current, parts[index]);
      if (!current.startsWith(root + path.sep)) fail('fixture escapes the source root.');
      const stat = fs.lstatSync(current);
      if (stat.isSymbolicLink() || (index < parts.length - 1 ? !stat.isDirectory() : !stat.isFile())) fail(`fixture must not use reparse/symlink/special paths: ${name}.`);
    }
    if (fs.realpathSync(current).toLowerCase() !== current.toLowerCase()) fail(`fixture resolves outside its approved path: ${name}.`);
    const final = fs.lstatSync(current);
    if (final.size > MAX_FIXTURE_BYTES) fail(`source fixture size exceeds bound: ${name}.`);
    return fs.readFileSync(current);
  });
}

module.exports = { SOURCE_FIXTURES, MANIFEST_PATH, MANIFEST_SHA256, MAX_FIXTURE_COUNT, MAX_FIXTURE_BYTES, REQUIRED_SOURCE_FILES, validateFixtureManifest, fixtureForPath, validateFixtureBytes, validateManifestSource, validateFixtureSet, readFilesystemFixtures };

if (require.main === module) {
  try {
    if (process.argv.length !== 4 || process.argv[2] !== '--inventory') fail('usage: node source-fixtures.cjs --inventory <android-root>.');
    readFilesystemFixtures(process.argv[3]);
    process.stdout.write(`${JSON.stringify(SOURCE_FIXTURES)}\n`);
  } catch (error) { process.stderr.write(`${error.message}\n`); process.exitCode = 1; }
}
