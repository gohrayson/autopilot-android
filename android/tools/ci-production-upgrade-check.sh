#!/usr/bin/env bash
# Opt-in fresh hosted emulator only; genuine signed releases and canonical updater UI.
set -Eeuo pipefail

project="$(cd "${1:-.}" && pwd)"
results="${GITHUB_WORKSPACE:-$project}/ci-production-upgrade-results"
mkdir -p "$results"
collect_evidence() {
  status=$?
  trap - EXIT
  timeout 15 adb devices -l > "$results/adb-devices.txt" 2>&1 || true
  timeout 15 adb -s "$serial" shell getprop ro.build.version.sdk > "$results/device-api.txt" 2>&1 || true
  timeout 15 adb -s "$serial" logcat -d -v threadtime > "$results/logcat.txt" 2>&1 || true
  timeout 15 adb -s "$serial" shell uiautomator dump /sdcard/autopilot-upgrade-final.xml > "$results/ui-dump-status.txt" 2>&1 || true
  timeout 15 adb -s "$serial" pull /sdcard/autopilot-upgrade-final.xml "$results/ui-final.xml" > "$results/ui-pull-status.txt" 2>&1 || true
  timeout 15 adb -s "$serial" exec-out screencap -p > "$results/ui-final.png" 2>/dev/null || true
  printf 'upgrade_exit=%s\n' "$status" > "$results/exit-status.txt"
  exit "$status"
}

[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == Linux && "$(uname -s)" == Linux && "${DISPOSABLE_UPGRADE:-}" == true ]] || { echo 'Require opted-in disposable hosted Linux emulator' >&2; exit 1; }
export UPGRADE_OLD_TAG="${UPGRADE_OLD_TAG:-android-v0.5.7}"
export UPGRADE_OLD_CODE="${UPGRADE_OLD_CODE:-26}"
export UPGRADE_TARGET_CODE="${UPGRADE_TARGET_CODE:-28}"
export UPGRADE_OLD_MANIFEST_SHA256="${UPGRADE_OLD_MANIFEST_SHA256:-77e4f64a318c1952284934e5b2647a6a500fbc2ea4f70181d3e35314af2b31d3}"
python3 - "$results" <<'PY'
import json, os, re, sys
from pathlib import Path
tag, old, target, digest = (os.environ[key] for key in ('UPGRADE_OLD_TAG', 'UPGRADE_OLD_CODE', 'UPGRADE_TARGET_CODE', 'UPGRADE_OLD_MANIFEST_SHA256'))
assert re.fullmatch(r'android-v(?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4})', tag), 'Invalid reviewed old release tag'
assert all(re.fullmatch(r'[1-9][0-9]{0,9}', value) for value in (old, target)), 'Invalid version code input'
assert 1 <= int(old) < int(target) <= 2147483647 and int(target) - int(old) >= 2, 'Require a nonsequential direct upgrade'
assert re.fullmatch(r'[0-9a-f]{64}', digest), 'Require reviewed old release manifest SHA-256'
Path(sys.argv[1], 'requested-upgrade.json').write_text(json.dumps({'oldTag': tag, 'oldCode': int(old), 'targetCode': int(target), 'oldManifestSha256': digest, 'canonicalFeed': 'https://github.com/gohrayson/autopilot-android/releases/latest/download/latest.json'}, indent=2) + '\n')
PY
adb wait-for-device
mapfile -t devices < <(adb devices | awk 'NR>1 && NF {print $1 " " $2}')
[[ "${#devices[@]}" -eq 1 && "${devices[0]}" =~ ^emulator-[0-9]+\ device$ ]] || { echo 'Require exactly one emulator and no physical device' >&2; exit 1; }
serial="${devices[0]%% *}"
[[ "$(adb -s "$serial" shell getprop ro.build.version.sdk | tr -d '\r')" == 35 ]] || { echo 'Require API35 emulator' >&2; exit 1; }
hardware="$(adb -s "$serial" shell getprop ro.hardware | tr -d '\r')"
[[ "$hardware" == ranchu || "$hardware" == goldfish ]] || { echo 'Require fresh disposable emulator hardware' >&2; exit 1; }
[[ -z "$(adb -s "$serial" shell pm path app.autopilot.android | tr -d '\r')" && -z "$(adb -s "$serial" shell pm path app.autopilot.probe | tr -d '\r')" ]] || { echo 'Production/probe package already present; require fresh emulator' >&2; exit 1; }
trap collect_evidence EXIT
adb -s "$serial" logcat -c

old_base="https://github.com/gohrayson/autopilot-android/releases/download/$UPGRADE_OLD_TAG"
curl --fail --silent --show-error --location --retry 2 --max-redirs 5 --connect-timeout 20 --max-time 120 --max-filesize 65536 \
  --proto '=https' --proto-redir '=https' --tlsv1.2 "$old_base/latest.json" --output "$results/old-manifest.json"
printf '%s  %s\n' "$UPGRADE_OLD_MANIFEST_SHA256" "$results/old-manifest.json" | sha256sum --check --strict | tee "$results/old-manifest-hash.txt"
curl --fail --silent --show-error --location --retry 2 --max-redirs 5 --connect-timeout 20 --max-time 120 --max-filesize 65536 \
  --proto '=https' --proto-redir '=https' --tlsv1.2 'https://github.com/gohrayson/autopilot-android/releases/latest/download/latest.json' --output "$results/canonical-manifest.json"
python3 - "$results" <<'PY'
import hashlib, json, os, re, sys
from pathlib import Path
directory = Path(sys.argv[1])
for kind, expected_code in (('old', int(os.environ['UPGRADE_OLD_CODE'])), ('canonical', int(os.environ['UPGRADE_TARGET_CODE']))):
    raw = (directory / f'{kind}-manifest.json').read_bytes()
    assert 0 < len(raw) <= 65536, 'Manifest body size outside bound'
    manifest = json.loads(raw.decode('utf-8'))
    assert manifest['schemaVersion'] == 1 and manifest['packageName'] == 'app.autopilot.android', 'Manifest identity mismatch'
    assert type(manifest['versionCode']) is int and manifest['versionCode'] == expected_code, 'Manifest target changed or wrong old version'
    name = manifest['versionName']
    assert re.fullmatch(r'(?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4})', name), 'Unexpected production version name'
    assert type(manifest['minSdk']) is int and 26 <= manifest['minSdk'] <= 35, 'Release not supported on API35'
    assert type(manifest['sizeBytes']) is int and 0 < manifest['sizeBytes'] <= 512 * 1024 * 1024, 'APK outside size bound'
    assert re.fullmatch(r'[0-9a-f]{64}', manifest['sha256']), 'Invalid APK digest'
    url = f'https://github.com/gohrayson/autopilot-android/releases/download/android-v{name}/Autopilot-Android-{name}.apk'
    assert manifest['apkUrl'] == url, 'APK must be the named official public release asset'
    if kind == 'old':
        assert 'android-v' + name == os.environ['UPGRADE_OLD_TAG'], 'Old manifest tag disagreement'
        (directory / 'old-apk-url.txt').write_text(url + '\n')
    safe = {key: manifest[key] for key in ('versionCode', 'versionName', 'packageName', 'minSdk', 'sizeBytes', 'sha256')}
    safe['manifestSha256'] = hashlib.sha256(raw).hexdigest()
    (directory / f'{kind}-identity.json').write_text(json.dumps(safe, indent=2) + '\n')
print('ANDROID_PRODUCTION_UPGRADE_MANIFESTS_PASS pinnedOld=true canonicalTarget=true nonsequential=true')
PY
old_apk="$results/old-production.apk"
curl --fail --silent --show-error --location --retry 2 --max-redirs 5 --connect-timeout 20 --max-time 600 --max-filesize 536870912 \
  --proto '=https' --proto-redir '=https' --tlsv1.2 "$(cat "$results/old-apk-url.txt")" --output "$old_apk"
python3 - "$results" <<'PY'
import hashlib, json, sys
from pathlib import Path
directory = Path(sys.argv[1]); identity = json.loads((directory / 'old-identity.json').read_text())
payload = directory / 'old-production.apk'
assert payload.stat().st_size == identity['sizeBytes'], 'Old APK size mismatch'
assert hashlib.file_digest(payload.open('rb'), 'sha256').hexdigest() == identity['sha256'], 'Old APK hash mismatch'
print(f"ANDROID_PRODUCTION_OLD_PAYLOAD_PASS code={identity['versionCode']} bytes={identity['sizeBytes']} sha256={identity['sha256']}")
PY
sdk_root="${ANDROID_SDK_ROOT:-${ANDROID_HOME:?Android SDK is required}}"
apksigner="$sdk_root/build-tools/35.0.0/apksigner"
aapt="$sdk_root/build-tools/35.0.0/aapt"
"$apksigner" verify --verbose --print-certs "$old_apk" > "$results/old-apksigner.txt" 2>&1
"$aapt" dump badging "$old_apk" > "$results/old-badging.txt"
python3 - "$results" <<'PY'
import json, re, sys
from pathlib import Path
directory = Path(sys.argv[1]); identity = json.loads((directory / 'old-identity.json').read_text())
certs = re.findall(r'^Signer #[0-9]+ certificate SHA-256 digest: ([0-9a-f]+)$', (directory / 'old-apksigner.txt').read_text(), re.M)
assert certs == ['6c6831265f4d5593b499b2bfc1bbcaf93f3eb4d143f49fef192d811d4b6060ab'], 'Exact production signer required'
package = re.search(r"^package: name='([^']+)' versionCode='([0-9]+)' versionName='([^']+)'", (directory / 'old-badging.txt').read_text(), re.M)
assert package and package.groups() == ('app.autopilot.android', str(identity['versionCode']), identity['versionName']), 'Old APK archive identity mismatch'
print('ANDROID_PRODUCTION_OLD_IDENTITY_PASS archive=true exactProductionSigner=true')
PY
probe="$project/probe/build/outputs/apk/debug/probe-debug.apk"
test -f "$probe"
sha256sum "$probe" > "$results/probe-apk-sha256.txt"
adb -s "$serial" install "$old_apk" | tee "$results/old-install.txt"
adb -s "$serial" shell pm grant app.autopilot.android android.permission.POST_NOTIFICATIONS
adb -s "$serial" install -t "$probe" | tee "$results/probe-install.txt"
adb -s "$serial" shell settings put system screen_off_timeout 600000
adb -s "$serial" shell input keyevent KEYCODE_WAKEUP
adb -s "$serial" shell wm dismiss-keyguard
set +e
timeout --signal=TERM 360 adb -s "$serial" shell am instrument -w -e disposable true -e oldCode "$UPGRADE_OLD_CODE" -e targetCode "$UPGRADE_TARGET_CODE" \
  app.autopilot.probe/.UpdateUpgradeProbe 2>&1 | tee "$results/upgrade-instrumentation.txt"
instrument_status=${PIPESTATUS[0]}
set -e
[[ "$instrument_status" -eq 0 ]] || exit "$instrument_status"
python3 - "$results" <<'PY' | tee "$results/upgrade-runtime-receipt.txt"
import json, os, re, sys
from pathlib import Path
directory = Path(sys.argv[1]); text = (directory / 'upgrade-instrumentation.txt').read_text()
assert re.search(r'^INSTRUMENTATION_CODE: -1\s*$', text, re.M), 'Instrumentation did not finish successfully'
assert not re.search(r'INSTRUMENTATION_FAILED|Process crashed|INSTRUMENTATION_ABORTED', text), 'Instrumentation failure present'
values = dict(re.findall(r'^INSTRUMENTATION_RESULT: ([A-Za-z][A-Za-z0-9]*)=(.*)\s*$', text, re.M))
expected = {'result':'PASS', 'oldCode':os.environ['UPGRADE_OLD_CODE'], 'targetCode':os.environ['UPGRADE_TARGET_CODE'],
            'certificateSha256':'6c6831265f4d5593b499b2bfc1bbcaf93f3eb4d143f49fef192d811d4b6060ab',
            'canonicalFeed':'true', 'actualUpdaterUi':'true', 'verifiedReadyObserved':'true', 'androidConfirmationObserved':'true',
            'directVersionJump':'true', 'preferencesPreserved':'true', 'injectedTransport':'false', 'identityBypass':'false'}
for key, value in expected.items():
    assert values.get(key, '').strip() == value, f'Missing or wrong production-upgrade proof field: {key}'
identity = json.loads((directory / 'canonical-identity.json').read_text())
assert values.get('targetVersionName', '').strip() == identity['versionName'], 'Observed version does not match canonical manifest'
(directory / 'upgrade-runtime-result.json').write_text(json.dumps(expected | {'targetVersionName': identity['versionName']}, indent=2) + '\n')
print(f"ANDROID_PRODUCTION_UPGRADE_RUNTIME_RECEIPT oldCode={expected['oldCode']} targetCode={expected['targetCode']} direct=true canonicalFeed=true actualUpdaterUi=true verifiedReady=true androidConfirmation=true preferencesPreserved=true exactProductionSigner=true injectedTransport=false identityBypass=false")
PY
