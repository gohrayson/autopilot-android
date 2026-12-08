$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../../..')).Path
$tools = Join-Path $repo '.data/android-tools'
$jdk = Join-Path $tools 'jdk/jdk-17.0.20.1+1/bin'
$gradleLib = Join-Path $tools 'gradle/gradle-8.13/lib'
$junit = Join-Path $gradleLib 'junit-4.13.2.jar'
$hamcrest = Join-Path $gradleLib 'hamcrest-core-1.3.jar'
$json = Join-Path $tools 'gradle-home/caches/modules-2/files-2.1/org.json/json/20240303/ebb88e8fb5122b7506d5cf1d69f1ccdb790d22a/json-20240303.jar'
$androidJar = Join-Path $tools 'sdk/platforms/android-35/android.jar'
$compiled = Join-Path $repo '.data/parity-android-20261208/classes'
$kotlin = Join-Path $tools 'gradle-home/caches/modules-2/files-2.1/org.jetbrains.kotlin/kotlin-stdlib/2.2.20/5380b19fa1924399b62ce3a1faffebb2b4f82272/kotlin-stdlib-2.2.20.jar'
$assets = Join-Path $repo 'android/app/src/main/assets'
$out = Join-Path $repo '.data/android-health-freshness-unit-classes'
$source = Join-Path $repo 'android/app/src/main/java/app/autopilot/android'
$tests = Join-Path $PSScriptRoot 'java/app/autopilot/android'
New-Item -ItemType Directory -Path $out -Force | Out-Null
# Read existing native API classes only. No Gradle, native build, packaging or Android process runs.
$manifest = Get-Content -LiteralPath (Join-Path $repo 'android/native/artifact-manifest.json') -Raw | ConvertFrom-Json
$archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo ('android/app/libs/' + $manifest.android.file)))
try { [IO.Compression.ZipFileExtensions]::ExtractToFile($archive.GetEntry('classes.jar'), (Join-Path $out 'native-api-classes.jar'), $true) }
finally { $archive.Dispose() }
$classpath = "$out;$json;$junit;$hamcrest;$compiled;$kotlin;$androidJar;$(Join-Path $out 'native-api-classes.jar')"
$sources = @('SelectionPolicy.java','HealthDiagnostics.java','VpnEngine.java','MainActivity.java') | ForEach-Object { Join-Path $source $_ }
$testSources = @('SelectionPolicyTest.java','HealthDiagnosticsTest.java','HealthFreshnessTest.java','ConnectionWatchdogTest.java','EngineConfigurationTest.java') | ForEach-Object { Join-Path $tests $_ }
# The prior parity JVM compilation supplies unchanged classes and compile-only R constants.
# Android APIs take precedence while compiling; JVM JSON takes precedence while running.
& (Join-Path $jdk 'javac.exe') '-J-Xmx256m' '-J-XX:ActiveProcessorCount=2' -encoding UTF-8 -cp "$androidJar;$classpath" -d $out @sources @testSources
if ($LASTEXITCODE -ne 0) { throw 'Health freshness source/test compilation failed' }
& (Join-Path $jdk 'java.exe') '-Xmx256m' '-XX:ActiveProcessorCount=2' -cp "$classpath;$assets" org.junit.runner.JUnitCore app.autopilot.android.SelectionPolicyTest app.autopilot.android.HealthDiagnosticsTest app.autopilot.android.HealthFreshnessTest app.autopilot.android.ConnectionWatchdogTest app.autopilot.android.EngineConfigurationTest
if ($LASTEXITCODE -ne 0) { throw 'Health freshness tests failed' }
