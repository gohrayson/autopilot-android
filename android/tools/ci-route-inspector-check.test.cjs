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
    log.replace('ownUid=10001', 'ownUid=0'),
    log.replace('INSTRUMENTATION_CODE: -1', 'INSTRUMENTATION_CODE: 0'), log + 'INSTRUMENTATION_STATUS_CODE: -4\n']) assert.throws(() => runner.validateInstrumentation(changed, evidence), /evidence missing/);
  for (const patch of [{ trustedHandshakes: 3 }, { rejectedHandshakes: 0 }, { untrustedHandshakes: 1 }, { unexpectedApplicationBytes: 1 }, { deniedSni: 1 }, { ownedOfflineOrigin: false }]) {
    assert.throws(() => runner.validateInstrumentation(log, { ...evidence, ...patch }), /evidence missing/);
  }
  assert.throws(() => runner.validateInstrumentation(log, evidence, 10002), /evidence missing/);
});

function fakeAdb(options = {}) {
  const calls = []; let currentUid = options.uid ?? 2000;
  return { calls, get uid() { return currentUid; }, async adb(...args) {
    const command = args.join(' '); calls.push(command);
    if (command === 'shell getprop ro.debuggable') return options.debuggable ?? '1\n';
    if (command === 'shell getprop ro.kernel.qemu') return options.qemu ?? '1\n';
    if (command === 'shell id -u') return String(currentUid) + '\n';
    if (command === 'wait-for-device') return '';
    if (command === 'root') {
      if (!options.refuseRoot) currentUid = 0;
      if (options.errorAfterRoot) throw new Error('Synthetic adb client disconnected after daemon restart');
      return options.refuseRoot ? 'adbd cannot run as root in production builds' : 'restarting adbd as root';
    }
    if (command === 'unroot') { if (!options.refuseUnroot) currentUid = 2000; return 'restarting adbd as non root'; }
    throw new Error('Unexpected synthetic adb command: ' + command);
  } };
}

test('debuggable QEMU adbd privilege is leased before TLS443 and restored to the original shell UID', async () => {
  const mock = fakeAdb(), lease = runner.createAdbdLease(mock.adb, 'emulator-5554');
  await lease.acquire(); assert.equal(lease.state.originalUid, 2000); assert.equal(mock.uid, 0); assert.equal(lease.state.changed, true);
  assert.deepEqual(mock.calls, ['shell getprop ro.debuggable', 'shell getprop ro.kernel.qemu', 'shell id -u', 'root', 'wait-for-device', 'shell id -u']);
  await lease.restore(); assert.equal(mock.uid, 2000); assert.equal(lease.state.restored, true);
  assert.deepEqual(mock.calls.slice(-3), ['unroot', 'wait-for-device', 'shell id -u']);
});

test('already-rooted adbd is verified and never unrooted by a lease that did not change it', async () => {
  const mock = fakeAdb({ uid: 0 }), lease = runner.createAdbdLease(mock.adb, 'emulator-5554');
  await lease.acquire(); await lease.restore();
  assert.equal(lease.state.changed, false); assert.equal(lease.state.restored, true);
  assert.equal(mock.calls.some(command => command === 'root' || command === 'unroot'), false); assert.equal(mock.uid, 0);
});

test('physical, production, non-QEMU and refused-root states fail without privilege fallback or skip', async () => {
  assert.throws(() => runner.createAdbdLease(async () => assert.fail('Physical adb must not be queried'), 'phone-serial'), /selected emulator/);
  for (const options of [{ debuggable: '0' }, { qemu: '0' }, { uid: 3000 }, { refuseRoot: true }]) {
    const mock = fakeAdb(options), lease = runner.createAdbdLease(mock.adb, 'emulator-5554');
    await assert.rejects(lease.acquire(), /debuggable|UID|refused/);
    await lease.restore(); assert.equal(mock.calls.includes('unroot'), false);
    if (!options.refuseRoot) assert.equal(mock.calls.includes('root'), false);
  }
});

test('restart errors and fixture cleanup failures still restore only the changed daemon after owned resources', async () => {
  const disconnected = fakeAdb({ errorAfterRoot: true }), partial = runner.createAdbdLease(disconnected.adb, 'emulator-5554');
  await assert.rejects(partial.acquire(), /disconnected/); await partial.restore();
  assert.equal(disconnected.uid, 2000); assert.equal(partial.state.changed, true); assert.equal(partial.state.restored, true);
  const mock = fakeAdb(), lease = runner.createAdbdLease(mock.adb, 'emulator-5554'), order = [];
  await lease.acquire();
  const failures = await runner.cleanupOwnedFixture({
    debugProfile: async () => { order.push('debug'); throw new Error('synthetic stop failure'); },
    reverse: async () => { order.push('reverse'); throw new Error('synthetic reverse failure'); },
    origin: async () => { order.push('origin'); throw new Error('synthetic origin failure'); },
    adbd: async () => { order.push('adbd'); await lease.restore(); },
  });
  assert.deepEqual(order, ['debug', 'reverse', 'origin', 'adbd']);
  assert.deepEqual(failures.map(failure => failure.step), ['debugProfile', 'reverse', 'origin']);
  assert.equal(mock.uid, 2000); assert.equal(lease.state.restored, true);
});

test('refused privilege restoration is a cleanup failure, never a successful receipt', async () => {
  const mock = fakeAdb({ refuseUnroot: true }), lease = runner.createAdbdLease(mock.adb, 'emulator-5554');
  await lease.acquire();
  const failures = await runner.cleanupOwnedFixture({ adbd: () => lease.restore() });
  assert.equal(failures.length, 1); assert.equal(failures[0].step, 'adbd');
  assert.match(failures[0].message, /not restored/); assert.equal(lease.state.restored, false);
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
