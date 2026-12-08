'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const YAML = require('yaml');
const root = path.resolve(__dirname, '../..');
const source = fs.readFileSync(path.join(__dirname, 'windows-tun-lab.ps1'), 'utf8');
const workflow = YAML.parse(fs.readFileSync(path.join(root, 'android/ci/windows-tun-lab.yml'), 'utf8'));

test('AST-extracted runtime predicates reject unsafe provenance, unsigned/changed packages and partial data-plane receipts', () => {
  const result = spawnSync('pwsh', ['-NoProfile', '-NonInteractive', '-File', path.join(__dirname, 'windows-tun-lab.validation.test.ps1')],
    { cwd: root, encoding: 'utf8', windowsHide: true, timeout: 30000, maxBuffer: 1024 * 1024 });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /WINDOWS_TUN_PURE_GATES_PASS checks=\d+ labBodyExecuted=false driverQueries=false networkMutation=false/);
  process.stdout.write(result.stdout);
});

test('manual hosted workflow runs only the canonical source with read-only artifact permission and scoped evidence upload', () => {
  assert.deepEqual(workflow.on, { workflow_dispatch: null });
  assert.deepEqual(workflow.permissions, { actions: 'read', contents: 'read' });
  assert.equal(workflow.jobs['scoped-tun']['runs-on'], 'windows-2022');
  assert.match(workflow.jobs['scoped-tun'].if, /github\.event_name == 'workflow_dispatch'.*github\.event\.repository\.private == false/);
  const steps = workflow.jobs['scoped-tun'].steps;
  const checkout = steps.find(step => step.uses?.startsWith('actions/checkout@'));
  assert.equal(checkout.with['persist-credentials'], false);
  const sparse = checkout.with['sparse-checkout'].trim().split('\n');
  assert.ok(sparse.includes('/android/tools/windows-tun-lab.ps1'));
  assert.ok(!sparse.includes('/tools/windows-tun-lab.ps1'));
  for (const file of ['artifact-manifest.json', 'mihomo-patch.json', 'source-provenance.json']) assert.ok(sparse.includes('/android/native/' + file));
  const lab = steps.find(step => step.id === 'lab');
  assert.equal(lab.env.GH_TOKEN, '${{ github.token }}');
  assert.match(lab.run, /& \.\/android\/tools\/windows-tun-lab\.ps1 -DisposableRunner/);
  assert.doesNotMatch(lab.run, /candidates|tools\/windows-tun-lab.*android\/tools/);
  const upload = steps.find(step => step.uses?.startsWith('actions/upload-artifact@'));
  assert.match(upload.if, /^always\(\)/);
  assert.equal(upload.with.path, '${{ steps.lab.outputs.results_path }}');
  for (const step of steps.filter(step => step.uses)) assert.match(step.uses, /@[a-f0-9]{40}$/);
});

test('fixture keeps current core/artifact pins and strict guards before all mutation or native execution', () => {
  assert.match(source, /version = 'v1\.19\.32-autopilot-fragment\.1'/);
  assert.match(source, /nativeRunId = 47842805128/);
  assert.match(source, /nativeArtifactId = 16070922054/);
  assert.match(source, /nativeArchiveSha256 = 'b0205cb0a29ec7ec027d5a5ea234e200b66690bcff0de79747b4163bab73ad82'/);
  assert.match(source, /exeSha256 = 'b5c5fe6acefc43e5fdd057ad7a3640e746c638ea0f659ca014b4c9996067ebbf'/);
  assert.match(source, /exeSize = 60469248/);
  assert.doesNotMatch(source, /coreUrl|vendor[\\/]mihomo|mihomo-windows-amd64-v3/);
  assert.match(source, /stack = 'mips'/);
  assert.match(source, /foreach \(\$phase in @\('stop', 'crash'\)\)/);
  assert.ok(source.indexOf('REFUSED: explicit -DisposableRunner') < source.indexOf('New-Item -ItemType Directory'));
  assert.match(source, /embeddedDllEqualsOfficialSignedReference/);
  assert.match(source, /\$psi\.Environment\.Remove\('GH_TOKEN'\)/);
  assert.match(source, /ReadAsync\(\$buffer, 0, \$buffer\.Length, \$deadline\.Token\)/);
  assert.match(source, /Assert-LabAcceptance \$receipt \$fixture\.Unexpected\.Count/);
  assert.doesNotMatch(source, /SkipCertificateCheck|ServerCertificateValidationCallback|Set-DnsClientServerAddress|Disable-NetAdapter/);
});
