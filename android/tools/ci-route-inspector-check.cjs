'use strict';
// Disposable hosted emulator only; exact pinned-core route proof against an
// owned loopback TLS origin. No real account, user profile or global CA change.
const fs = require('node:fs/promises');
const path = require('node:path');
const tls = require('node:tls');
const cp = require('node:child_process');
const { promisify } = require('node:util');
const { SOURCE_FIXTURES, validateFixtureSet, readFilesystemFixtures } = require('./source-fixtures.cjs');
const execute = promisify(cp.execFile);
const APP = 'app.autopilot.android.debug';
const METHOD = 'actualPinnedCoreObservesDirectVpnRulesChangeAndOwnedUidPath';
const CLASS = 'app.autopilot.android.RouteInspectorRuntimeTest';
const HOST = 'route.autopilot.example', UNTRUSTED_HOST = 'untrusted-route.autopilot.example';

function sourceCatalog(source) {
  const text = source.replace(/\/\*[\s\S]*?\*\/|\/\/[^\n]*/g, '');
  const methods = [...text.matchAll(/@Test(?:\s*\([^)]*\))?\s+public\s+void\s+(\w+)\s*\(/g)].map(match => match[1]);
  if (JSON.stringify(methods) !== JSON.stringify([METHOD]) || /\bAssume\b|\bassume(?:True|False|NotNull|NoException)\s*\(|@Ignore\b/.test(text)
      || !/assertTrue\([\s\S]{0,300}"true"\.equals\(InstrumentationRegistry\.getArguments\(\)\.getString\("routeInspectorOwned"\)\)\)/.test(text)) throw new Error('Route source must declare the exact standalone method and hard ownership assertion without skips.');
  return methods;
}

function emulatorSerial(stdout) {
  const devices = stdout.trim().split(/\r?\n/).slice(1).map(line => line.trim()).filter(Boolean);
  if (devices.length !== 1 || !/^emulator-\d+\s+device$/.test(devices[0])) throw new Error('Require exactly one online emulator and no physical device.');
  return devices[0].split(/\s/)[0];
}

function createAdbdLease(adb, serial) {
  if (!/^emulator-\d+$/.test(serial)) throw new Error('Adbd privilege changes require the selected emulator.');
  const state = { originalUid: null, privilegedUid: null, changed: false, rootAttempted: false, restored: false };
  const uid = async () => {
    const text = (await adb('shell', 'id', '-u')).trim();
    if (!/^(?:0|2000)$/.test(text)) throw new Error('Unexpected adbd shell UID.');
    return Number(text);
  };
  return { state, async acquire() {
    const debuggable = (await adb('shell', 'getprop', 'ro.debuggable')).trim();
    const qemu = (await adb('shell', 'getprop', 'ro.kernel.qemu')).trim();
    if (debuggable !== '1' || qemu !== '1') throw new Error('Owned privileged reverse requires a debuggable QEMU emulator image.');
    state.originalUid = await uid();
    if (state.originalUid !== 0) {
      state.rootAttempted = true;
      await adb('root');
      await adb('wait-for-device');
      state.privilegedUid = await uid();
      state.changed = state.privilegedUid === 0;
      if (!state.changed) throw new Error('Adbd root was refused; owned TLS443 reverse cannot run.');
    } else state.privilegedUid = 0;
    return state;
  }, async restore() {
    // A failed root request may have restarted the daemon before the client
    // reported an error. Re-read its UID; never unroot without an observed
    // change from this lease's recorded unprivileged original state.
    if (state.originalUid === 2000 && state.rootAttempted && !state.changed) {
      await adb('wait-for-device');
      const current = await uid();
      state.privilegedUid = current;
      if (current === 0) state.changed = true;
      else if (current !== state.originalUid) throw new Error('Cannot verify unchanged adbd UID.');
    }
    if (state.changed) {
      await adb('unroot');
      await adb('wait-for-device');
      if (await uid() !== state.originalUid) throw new Error('Original adbd UID was not restored.');
    } else if (state.originalUid === 0) {
      await adb('wait-for-device');
      if (await uid() !== state.originalUid) throw new Error('Original rooted adbd UID changed unexpectedly.');
    }
    state.restored = state.originalUid !== null;
  } };
}

async function cleanupOwnedFixture(actions) {
  const failures = [];
  for (const step of ['debugProfile', 'reverse', 'origin', 'adbd']) {
    try { await actions[step]?.(); } catch (error) { failures.push({ step, message: error.message }); }
  }
  return failures;
}

async function createOwnedOrigin(contents) {
  const fixtures = validateFixtureSet(name => contents.get(name));
  const directory = 'android/source-fixtures/route-inspector/';
  const cert = fixtures.get(directory + 'trusted-cert.pem'), key = fixtures.get(directory + 'trusted-key.pem');
  const trusted = tls.createSecureContext({ cert, key });
  const untrusted = tls.createSecureContext({ cert: fixtures.get(directory + 'untrusted-cert.pem'), key: fixtures.get(directory + 'untrusted-key.pem') });
  const sockets = new Set();
  const evidence = { ownedOfflineOrigin: true, trustedHandshakes: 0, unexpectedApplicationBytes: 0, untrustedHandshakes: 0, rejectedHandshakes: 0, deniedSni: 0 };
  const server = tls.createServer({ cert, key, minVersion: 'TLSv1.2', SNICallback(name, callback) {
    if (name === HOST) callback(null, trusted);
    else if (name === UNTRUSTED_HOST) callback(null, untrusted);
    else { evidence.deniedSni++; callback(new Error('Unexpected owned fixture SNI')); }
  } }, socket => {
    if (socket.servername === HOST) evidence.trustedHandshakes++;
    else evidence.untrustedHandshakes++;
    socket.on('data', chunk => { evidence.unexpectedApplicationBytes += chunk.length; socket.destroy(); });
    socket.on('error', () => {});
  });
  server.on('connection', socket => {
    sockets.add(socket); socket.setTimeout(30000, () => socket.destroy());
    socket.on('close', () => sockets.delete(socket)); socket.on('error', () => {});
  });
  server.on('tlsClientError', () => { evidence.rejectedHandshakes++; });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  return { server, evidence, async close() {
    const closed = [...sockets].map(socket => new Promise(resolve => socket.once('close', resolve)));
    const stopped = server.listening ? new Promise((resolve, reject) => server.close(error => error ? reject(error) : resolve())) : Promise.resolve();
    for (const socket of sockets) socket.destroy();
    await Promise.all([...closed, stopped]);
    evidence.openSockets = sockets.size; evidence.closed = true;
    if (sockets.size) throw new Error('Owned TLS sockets did not close.');
  } };
}

function validateInstrumentation(log, evidence, expectedAppUid) {
  const appUid = Number(/\bownUid=(\d+)\b/.exec(log)?.[1]);
  if (!/^OK \(1 test\)\s*$/m.test(log) || !/^INSTRUMENTATION_CODE: -1\s*$/m.test(log)
      || /FAILURES!!!|INSTRUMENTATION_FAILED|Process crashed|There (?:was|were) \d+ failures?|INSTRUMENTATION_STATUS_CODE: -(?:3|4)\b|AssumptionViolatedException/.test(log)
      || !log.includes('ANDROID_ROUTE_INSPECTOR_ACCEPTED')
      || !log.includes('direct=true vpn=true rulesChangeInvalidates=true unrelatedConnectionPreserved=true exactInboundAndSource=true trustedTls=true untrustedTlsRejected=true ownedOfflineOrigin=true')
      || !log.includes('rejectInvalidates=true') || !log.includes('otherAppTunVerified=false') || evidence.ownedOfflineOrigin !== true
      || !Number.isSafeInteger(appUid) || appUid < 10000 || (expectedAppUid !== undefined && appUid !== expectedAppUid)
      || !['trustedHandshakes', 'rejectedHandshakes', 'untrustedHandshakes', 'deniedSni', 'unexpectedApplicationBytes'].every(key => Number.isSafeInteger(evidence[key]) && evidence[key] >= 0)
      || evidence.trustedHandshakes < 4 || evidence.rejectedHandshakes < 1 || evidence.untrustedHandshakes !== 0 || evidence.deniedSni !== 0 || evidence.unexpectedApplicationBytes !== 0) throw new Error('Exact route method, no-skip, native route or strict owned TLS evidence missing.');
}

async function main(project = path.resolve(process.argv[2] || path.join(__dirname, '..'))) {
  if (process.platform !== 'linux' || process.env.GITHUB_ACTIONS !== 'true') throw new Error('Require disposable hosted Linux emulator.');
  const output = path.resolve(process.env.GITHUB_WORKSPACE || project, 'ci-native-results');
  await fs.mkdir(output, { recursive: true });
  sourceCatalog(await fs.readFile(path.join(project, 'app/src/androidTest/java/app/autopilot/android/RouteInspectorRuntimeTest.java'), 'utf8'));
  const fixtures = readFilesystemFixtures(project);
  await fs.writeFile(path.join(output, 'route-inspector-source-fixtures.json'), JSON.stringify(SOURCE_FIXTURES, null, 2));
  const serial = emulatorSerial((await execute('adb', ['devices'])).stdout);
  const adb = async (...args) => (await execute('adb', ['-s', serial, ...args], { timeout: 90000, maxBuffer: 4 * 1024 * 1024, windowsHide: true })).stdout;
  const adbd = createAdbdLease(adb, serial);
  let origin, reversed = false, selected = false, cleanupFailed = false, log = '';
  try {
    if ((await adb('reverse', '--list')).split(/\r?\n/).some(line => /\btcp:443\b/.test(line))) throw new Error('Owned fixture will not replace an existing reverse mapping.');
    await adbd.acquire();
    console.log('OWNED_ROUTE_ADBD_PRIVILEGE originalUid=' + adbd.state.originalUid + ' reverseUid=' + adbd.state.privilegedUid + ' changed=' + adbd.state.changed);
    origin = await createOwnedOrigin(fixtures);
    await adb('reverse', 'tcp:443', 'tcp:' + origin.server.address().port); reversed = true;
    for (const file of ['app/build/outputs/apk/debug/app-debug.apk', 'app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk']) {
      if (!(await adb('install', '-r', '-t', path.join(project, file))).includes('Success')) throw new Error('Route fixture APK install failed.');
    }
    if (APP !== 'app.autopilot.android.debug' || !/^emulator-\d+$/.test(serial)) throw new Error('Disposable debug profile guard failed.');
    if (!(await adb('shell', 'pm', 'clear', APP)).includes('Success')) throw new Error('Could not clear disposable debug profile.');
    selected = true;
    const appUidText = (await adb('shell', 'run-as', APP, 'id', '-u')).trim();
    if (!/^\d+$/.test(appUidText) || !Number.isSafeInteger(Number(appUidText)) || Number(appUidText) < 10000) throw new Error('Route instrumentation app must retain its ordinary sandbox UID.');
    origin.evidence.appUid = Number(appUidText);
    // Seed only this cleared debug profile before Application.onCreate; avoid
    // an unrelated automatic public updater check during the offline fixture.
    const preferences = '<?xml version="1.0" encoding="utf-8"?><map><boolean name="automaticChecks" value="false"/><boolean name="wifiDownloads" value="false"/><boolean name="automaticInstalls" value="false"/></map>';
    const encoded = Buffer.from(preferences).toString('base64');
    await adb('shell', 'run-as', APP, 'sh', '-c', "'mkdir -p shared_prefs && printf %s " + encoded + " | base64 -d > shared_prefs/updates.xml'");
    if ((await adb('shell', 'run-as', APP, 'cat', 'shared_prefs/updates.xml')).trim() !== preferences) throw new Error('Disposable offline updater preferences were not retained.');
    try {
      // Raw output is required for the completion-code receipt below; the default
      // pretty formatter prints the JUnit summary but omits INSTRUMENTATION_CODE.
      const result = await execute('adb', ['-s', serial, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', CLASS + '#' + METHOD,
        '-e', 'routeInspectorOwned', 'true', APP + '.test/androidx.test.runner.AndroidJUnitRunner'],
      { timeout: 180000, maxBuffer: 4 * 1024 * 1024, windowsHide: true });
      log = result.stdout + result.stderr;
    } catch (error) { log = String(error.stdout || '') + String(error.stderr || ''); throw new Error('Route instrumentation failed: ' + log.slice(-4000)); }
    finally { await fs.writeFile(path.join(output, 'route-inspector-runtime.log'), log); process.stdout.write(log); }
    validateInstrumentation(log, origin.evidence, Number(appUidText));
  } finally {
    const failures = await cleanupOwnedFixture({
      debugProfile: async () => {
        if (!selected) return;
        await adb('shell', 'am', 'force-stop', APP);
        if (!(await adb('shell', 'pm', 'clear', APP)).includes('Success')) throw new Error('Owned debug profile cleanup failed.');
      },
      reverse: async () => {
        if (!reversed) return;
        await adb('reverse', '--remove', 'tcp:443');
        if ((await adb('reverse', '--list')).split(/\r?\n/).some(line => /\btcp:443\b/.test(line))) throw new Error('Owned reverse mapping remains.');
      },
      origin: async () => {
        if (!origin) return;
        try { await origin.close(); }
        finally { await fs.writeFile(path.join(output, 'route-inspector-origin.json'), JSON.stringify(origin.evidence, null, 2)); }
      },
      adbd: () => adbd.restore(),
    });
    for (const failure of failures) console.error('Owned fixture cleanup failed: ' + failure.step + ': ' + failure.message);
    cleanupFailed = failures.length > 0;
    try { await fs.writeFile(path.join(output, 'route-inspector-adbd.json'), JSON.stringify({ ...adbd.state, cleanupFailures: failures }, null, 2)); }
    catch { console.error('Adbd privilege evidence could not be saved'); cleanupFailed = true; }
  }
  if (cleanupFailed) throw new Error('Owned route fixture cleanup did not pass.');
  const receipt = 'ANDROID_ROUTE_INSPECTOR_RECEIPT tests=1 expected=1 failures=0 errors=0 skipped=0 observedDirect=true observedVpn=true rulesChange=true rejectInvalidates=true ownUidLoopback=true appUidOrdinary=true ownedOfflineOrigin=true platformTls=true untrustedTlsRejected=true websiteHttpBytes=0 isolatedDebugProfile=true routeInspectorOwned=true fixtureCleanup=true adbdPrivilegeRestored=true otherAppTunVerified=false\n';
  process.stdout.write(receipt); await fs.writeFile(path.join(output, 'route-inspector-receipt.txt'), receipt);
}

module.exports = { METHOD, CLASS, HOST, UNTRUSTED_HOST, sourceCatalog, emulatorSerial, createAdbdLease, cleanupOwnedFixture, createOwnedOrigin, validateInstrumentation, main };
if (require.main === module) main().catch(error => { console.error(error.stack || error.message); process.exitCode = 1; });
