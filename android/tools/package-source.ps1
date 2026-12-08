#requires -Version 5.1
param([string]$OutputPath)

$ErrorActionPreference='Stop'
$projectRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$repoRoot=[IO.Path]::GetFullPath((Join-Path $projectRoot '..'))
$versionMatch=[regex]::Match((Get-Content -Raw -LiteralPath (Join-Path $projectRoot 'app/build.gradle')), "versionName\s+'([0-9]+\.[0-9]+\.[0-9]+)'")
if(-not $versionMatch.Success){throw 'Could not read Android version from app/build.gradle'}
if([string]::IsNullOrWhiteSpace($OutputPath)){$OutputPath=Join-Path $repoRoot "dist/android/Autopilot-Android-$($versionMatch.Groups[1].Value)-source.zip"}
$output=[IO.Path]::GetFullPath($OutputPath)
if($output.StartsWith($projectRoot+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw 'Source ZIP output must be outside the Android source directory'}
$node=(Get-Command node -CommandType Application -ErrorAction Stop).Source
# One byte-pinned synthetic fixture catalog is shared with the publisher. Fail
# before creating an archive if any required fixture is missing or changed.
$fixtureJson=& $node (Join-Path $PSScriptRoot 'source-fixtures.cjs') --inventory $projectRoot
if($LASTEXITCODE -ne 0){throw 'Could not validate the approved offline TLS source fixtures'}
$fixtures=ConvertFrom-Json -InputObject ($fixtureJson -join [Environment]::NewLine)
$fixturePaths=New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
$fixtureSizes=New-Object 'System.Collections.Generic.Dictionary[string,long]' ([StringComparer]::Ordinal)
$foldedFixturePaths=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
foreach($fixture in $fixtures){$fixturePaths.Add([string]$fixture.path,[string]$fixture.sha256);$fixtureSizes.Add([string]$fixture.path,[long]$fixture.sizeBytes);[void]$foldedFixturePaths.Add([string]$fixture.path)}
New-Item -ItemType Directory -Force (Split-Path $output) | Out-Null
Add-Type -AssemblyName System.IO.Compression
$stream=[IO.File]::Open($output,[IO.FileMode]::Create,[IO.FileAccess]::Write)
$zip=New-Object IO.Compression.ZipArchive($stream,[IO.Compression.ZipArchiveMode]::Create)
try{
    $pending=New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($projectRoot)
    $seenFixtures=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    while($pending.Count -gt 0){
        foreach($file in Get-ChildItem -LiteralPath $pending.Pop() -Force){
            $relative=$file.FullName.Substring($projectRoot.Length+1).Replace('\','/')
            $archivePath='android/'+$relative
            $isFixture=$fixturePaths.ContainsKey($archivePath)
            if($foldedFixturePaths.Contains($archivePath) -and -not $isFixture){throw "Unexpected source fixture path casing: $archivePath"}
            if(($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw "Reparse/symlink paths are not allowed in source ZIP: $archivePath"}
            if(-not $isFixture -and $archivePath -match '^android/(source-fixtures/|app/src/(debug|androidTest|test/resources)/)' -and $relative -match '\.(pem|p12|pfx|jks|keystore)$'){throw "Unapproved fixture/private material: $archivePath"}
            # Keep the same private/generated-file exclusions as publish-update.cjs.
            # Only exact catalog entries may bypass the private extension filter.
            if(-not $isFixture -and $relative -match '(^|/)(build|\.gradle|\.data|\.git|node_modules)(/|$)|(^|/)local\.properties$|\.(aar|jks|keystore|enc|dpapi|log|apk|pem|p12|pfx)$|(^|/)(\.env(\..*)?|settings\.json|credentials[^/]*|diagnostics[^/]*|probe-ready)$'){continue}
            if($file.PSIsContainer){$pending.Push($file.FullName);continue}
            $source=[IO.File]::OpenRead($file.FullName)
            try{
                if($isFixture){
                    if($source.Length -ne $fixtureSizes[$archivePath]){throw "Source TLS fixture size differs from approved manifest: $archivePath"}
                    $hasher=[Security.Cryptography.SHA256]::Create()
                    try{$hash=([BitConverter]::ToString($hasher.ComputeHash($source))).Replace('-','').ToLowerInvariant()}finally{$hasher.Dispose()}
                    if($hash -cne $fixturePaths[$archivePath]){throw "Source TLS fixture SHA-256 differs from approved manifest: $archivePath"}
                    $source.Position=0
                    [void]$seenFixtures.Add($archivePath)
                }
                $entry=$zip.CreateEntry($archivePath,[IO.Compression.CompressionLevel]::Optimal)
                $destination=$entry.Open()
                try{$source.CopyTo($destination)}finally{$destination.Dispose()}
            }finally{$source.Dispose()}
        }
    }
    if($seenFixtures.Count -ne $fixturePaths.Count){throw 'Source ZIP is missing required offline TLS fixtures'}
}finally{$zip.Dispose();$stream.Dispose()}
# ZipArchive on Windows writes a DOS creator OS, so Unix extractors ignore modes.
& $node (Join-Path $PSScriptRoot 'set-source-zip-modes.cjs') $output
if($LASTEXITCODE -ne 0){throw 'Could not set source ZIP Unix permissions'}
$digest=[Security.Cryptography.SHA256]::Create();$finished=[IO.File]::OpenRead($output)
try{$archiveHash=([BitConverter]::ToString($digest.ComputeHash($finished))).Replace('-','')}finally{$finished.Dispose();$digest.Dispose()}
[pscustomobject]@{Algorithm='SHA256';Hash=$archiveHash;Path=$output}
