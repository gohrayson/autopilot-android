'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const tls = require('node:tls');
const { once } = require('node:events');
const runner = require('./ci-route-inspector-check.cjs');
const fixtures = require('./source-fixtures.cjs');
const android = path.resolve(__dirname, '..');
const source = fs.readFileSync(path.join(android, 'app/src/androidTest/java/app/autopilot/android/RouteInspectorRuntimeTest.java'), 'utf8');
const accepted = 'ANDROID_ROUTE_INSPECTOR_ACCEPTED pinnedCore=v0.3.11 direct=true vpn=true rulesChangeInvalidates=true unrelatedConnectionPreserved=true exactInboundAndSource=true trustedTls=true untrustedTlsRejected=true ownedOfflineOrigin=true rejectInvalidates=true ownUid=10001 loopback=true otherAppTunVerified=false SDK=35';
const log = 'INSTRUMENTATION_STATUS: stream=' + accepted + '\nOK (1 test)\nINSTRUMENTATION_CODE: -1\n';
const evidence = { ownedOfflineOrigin: true, trustedHandshakes: 4, rejectedHandshakes: 1, untrustedHandshakes: 0, deniedSni: 0, unexpectedApplicationBytes: 0 };

test('standalone route source requires its exact declared method and hard owned-origin assertion, never Assume', () => {
  assert.deepEqual(runner.sourceCatalog(source), [runner.METHOD]);
  assert.throws(() => runner.sourceCatalog(source + '\n@Test public void unselectedExtra(){}'), /exact standalone/);
  assert.throws(() => runner.sourceCatalog(source.replace('assertTrue(', 'Assume.assumeTrue(')), /without skips/);
  assert.throws(() => runner.sourceCatalog(source.replace('"routeInspectorOwned"', '"anotherFlag"')), /ownership|assertion/);
});

test('device guard admits only one online emulator and rejects physical, multiple and offline devices', () => {
  assert.equal(runner.emulatorSerial('List of devices attached\nemulator-5554\tdevice\n'), 'emulator-5554');
  for (const devices of ['', 'List of devices attached\nphone-serial device\n', 'List of devices attached\nemulator-5554 offline\n',
    'List of devices attached\nemulator-5554 device\nphone-serial device\n']) assert.throws(() => runner.emulatorSerial(devices), /exactly one/);
});

test('route receipts reject skips, missing rejection invalidation, untrusted successes and any application bytes', () => {
  runner.validateInstrumentation(log, evidence);
  for (const changed of [log.replace('OK (1 test)', 'OK (0 tests)'), log.replace('rejectInvalidates=true', 'rejectInvalidates=false'),
    log.replace('INSTRUMENTATION_CODE: -1', 'INSTRUMENTATION_CODE: 0'), log + 'INSTRUMENTATION_STATUS_CODE: -4\n']) assert.throws(() => runner.validateInstrumentation(changed, evidence), /evidence missing/);
  for (const patch of [{ trustedHandshakes: 3 }, { rejectedHandshakes: 0 }, { untrustedHandshakes: 1 }, { unexpectedApplicationBytes: 1 }, { deniedSni: 1 }, { ownedOfflineOrigin: false }]) {
    assert.throws(() => runner.validateInstrumentation(log, { ...evidence, ...patch }), /evidence missing/);
  }
});

function connect(port, servername, ca) {
  return new Promise((resolve, reject) => {
    const socket = tls.connect({ host: '127.0.0.1', port, servername, ca, rejectUnauthorized: true, minVersion: 'TLSv1.2' });
    socket.setTimeout(3000, () => socket.destroy(new Error('OWNED_TLS_TIMEOUT')));
    socket.once('secureConnect', () => resolve(socket)); socket.on('error', reject);
  });
}

test('real loopback origin uses scoped trusted CA, rejects untrusted TLS and closes unexpected HTTP bytes', { timeout: 15000 }, async () => {
  const contents = fixtures.readFilesystemFixtures(android), origin = await runner.createOwnedOrigin(contents);
  try {
    assert.equal(origin.server.address().address, '127.0.0.1');
    const ca = contents.get('android/app/src/debug/res/raw/route_inspector_fixture_ca.pem');
    for (let index = 0; index < 4; index++) {
      const socket = await connect(origin.server.address().port, runner.HOST, ca);
      const closed = new Promise(resolve => socket.once('close', resolve)); socket.end(); await closed;
    }
    const rejectedOnServer = once(origin.server, 'tlsClientError', { signal: AbortSignal.timeout(3000) });
    await assert.rejects(connect(origin.server.address().port, runner.UNTRUSTED_HOST, ca), error =>
      ['DEPTH_ZERO_SELF_SIGNED_CERT', 'SELF_SIGNED_CERT_IN_CHAIN', 'UNABLE_TO_VERIFY_LEAF_SIGNATURE'].includes(error.code));
    await rejectedOnServer;
    assert.equal(origin.evidence.trustedHandshakes, 4);
    assert.ok(origin.evidence.rejectedHandshakes >= 1); assert.equal(origin.evidence.untrustedHandshakes, 0);
    runner.validateInstrumentation(log, origin.evidence);
    const unexpected = await connect(origin.server.address().port, runner.HOST, ca);
    const closed = new Promise(resolve => unexpected.once('close', resolve));
    unexpected.write('GET /synthetic-fixture-only HTTP/1.1\r\nHost: route.autopilot.example\r\n\r\n'); await closed;
    assert.ok(origin.evidence.unexpectedApplicationBytes > 0);
    assert.throws(() => runner.validateInstrumentation(log, origin.evidence), /evidence missing/);
  } finally { await origin.close(); }
  assert.equal(origin.evidence.closed, true); assert.equal(origin.evidence.openSockets, 0);
});
