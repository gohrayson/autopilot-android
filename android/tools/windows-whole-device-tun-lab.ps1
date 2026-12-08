# Source-only lab. NEVER invoke on a workstation or a self-hosted runner.
# The canonical workflow is android/ci/windows-whole-device-tun-lab.yml; see docs/WINDOWS_TUN_LAB_PLAN.md.
[CmdletBinding()]
param([switch]$DisposableRunner)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $DisposableRunner -or $env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_OS -cne 'Windows' -or
    $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $env:GITHUB_REPOSITORY -cne 'gohrayson/autopilot-android') {
    throw 'REFUSED: explicit -DisposableRunner and a manual GitHub-hosted Windows run in gohrayson/autopilot-android are required.'
}
if (-not [Environment]::Is64BitProcess -or $PSVersionTable.PSVersion -lt [Version]'7.4') { throw '64-bit PowerShell 7.4+ is required.' }
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Hosted runner is not administrator; driver gate failed.' }

# Exact released 0.5.8 custom core, from one successful hosted native build.
# The Actions ZIP digest pins the complete bundle, independently of the EXE.
$pins = [ordered]@{
    nativeBundleAppVersion = '0.5.8'
    version = 'v1.19.32-autopilot-fragment.1'
    upstreamCommit = '88dcbf7f1614a67c3b36b848ee3592dfa92ada36'
    wrapperCommit = '5acd6a9ebf7946e18c8f0feaf8302fedf4ebb17d'
    capability = 'tcp-write-fragment-v1'
    nativeRunId = 47842805128
    nativeRunAttempt = 1
    nativeHeadSha = 'da1211d759dca248f29a431e748b181eb8805a0d'
    nativeWorkflow = '.github/workflows/build-fragment-core.yml'
    nativeArtifactId = 16070922054
    nativeArtifactName = 'autopilot-fragment-core-47842805128-1'
    nativeArchiveSha256 = 'b0205cb0a29ec7ec027d5a5ea234e200b66690bcff0de79747b4163bab73ad82'
    nativeArchiveSize = 70482894
    exeFile = 'mihomo-autopilot-fragment.1-windows-amd64.exe'
    exeSha256 = 'b5c5fe6acefc43e5fdd057ad7a3640e746c638ea0f659ca014b4c9996067ebbf'
    exeSize = 60469248
    wintunUrl = 'https://www.wintun.net/builds/wintun-0.14.1.zip'
    wintunArchiveSha256 = '07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51'
}
$markerTargets = @('203.0.113.7', '2001:db8::7')
$nonce = [Guid]::NewGuid().ToString('N')
function Assert-NoReparse([string]$Path) {
    $cursor = [IO.DirectoryInfo]::new([IO.Path]::GetFullPath($Path))
    while ($null -ne $cursor) {
        if ($cursor.Exists -and ($cursor.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Reparse path refused: $($cursor.FullName)" }
        $cursor = $cursor.Parent
    }
}
if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { throw 'RUNNER_TEMP missing.' }
$tempRoot = (Resolve-Path -LiteralPath $env:RUNNER_TEMP).ProviderPath.TrimEnd('\')
Assert-NoReparse $tempRoot
$lab = [IO.Path]::GetFullPath((Join-Path $tempRoot "autopilot-windows-whole-device-tun-$nonce"))
if (-not $lab.StartsWith($tempRoot + '\', [StringComparison]::OrdinalIgnoreCase) -or (Test-Path -LiteralPath $lab)) { throw 'Unique runner workspace guard failed.' }
$null = New-Item -ItemType Directory -Path $lab
$results = Join-Path $lab 'results'
$null = New-Item -ItemType Directory -Path $results
if ($env:GITHUB_OUTPUT) { Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "results_path=$results" }

function Assert-LabPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    if (-not $full.StartsWith($lab + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Path escaped owned lab directory.' }
    Assert-NoReparse ([IO.Path]::GetDirectoryName($full))
    if ((Test-Path -LiteralPath $full) -and ((Get-Item -LiteralPath $full).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Reparse file refused.' }
    return $full
}
function Write-Json([string]$Name, $Value) {
    $target = Assert-LabPath (Join-Path $results $Name)
    [IO.File]::WriteAllText($target, ($Value | ConvertTo-Json -Depth 30), [Text.UTF8Encoding]::new($false))
}
function Get-Sha([string]$Path) { return (Get-FileHash -LiteralPath (Assert-LabPath $Path) -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-TextSha([string]$Value) { return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Value))).ToLowerInvariant() }
function Receive-PinnedArchive([string]$Url, [string]$Target, [string]$Sha) {
    $targetPath = Assert-LabPath $Target
    # HTTPS/certificate validation stays enabled. No token or account is sent.
    Invoke-WebRequest -Uri $Url -OutFile $targetPath -ConnectionTimeoutSeconds 20 -OperationTimeoutSeconds 120 -MaximumRetryCount 2
    if ((Get-Sha $targetPath) -cne $Sha) { throw "Downloaded archive hash mismatch: $([IO.Path]::GetFileName($Target))" }
}
function Assert-NativeLabMetadata($Pins, $Manifest, $Patch, $Source, $Product) {
    if ($Manifest.schemaVersion -ne 1 -or $Patch.schemaVersion -ne 1 -or $Source.schemaVersion -ne 1 -or
        $Product.productVersion -cnotmatch '^\d+\.\d+\.\d+$' -or $Manifest.version -cne $Pins.version -or
        $Patch.version -cne $Pins.version -or $Source.version -cne $Pins.version -or
        $Manifest.upstreamCommit -cne $Pins.upstreamCommit -or $Patch.upstream.commit -cne $Pins.upstreamCommit -or
        $Source.upstream.commit -cne $Pins.upstreamCommit -or $Manifest.wrapperCommit -cne $Pins.wrapperCommit -or
        $Patch.wrapper.commit -cne $Pins.wrapperCommit -or @($Manifest.capabilities).Count -ne 1 -or
        @($Patch.capabilities).Count -ne 1 -or $Manifest.capabilities[0] -cne $Pins.capability -or
        $Patch.capabilities[0] -cne $Pins.capability -or $Manifest.windows.file -cne $Pins.exeFile -or
        $Manifest.windows.sha256 -cne $Pins.exeSha256 -or $Manifest.windows.sizeBytes -ne $Pins.exeSize) {
        throw 'Canonical native manifest, patch, provenance, source app metadata or fixed Windows pin differs.'
    }
}
function Assert-NativeArtifactProvenance($Pins, $Run, $Artifact) {
    if ($Run.id -ne $Pins.nativeRunId -or $Run.run_attempt -ne $Pins.nativeRunAttempt -or
        $Run.status -cne 'completed' -or $Run.conclusion -cne 'success' -or $Run.event -cne 'workflow_dispatch' -or
        $Run.repository.full_name -cne 'gohrayson/autopilot-android' -or $Run.head_repository.full_name -cne 'gohrayson/autopilot-android' -or
        $Run.repository.private -cne $false -or $Run.head_sha -cne $Pins.nativeHeadSha -or $Run.path -cne $Pins.nativeWorkflow -or
        $Artifact.id -ne $Pins.nativeArtifactId -or $Artifact.name -cne $Pins.nativeArtifactName -or $Artifact.expired -cne $false -or
        $Artifact.size_in_bytes -ne $Pins.nativeArchiveSize -or $Artifact.digest -cne ('sha256:' + $Pins.nativeArchiveSha256) -or
        $Artifact.workflow_run.id -ne $Pins.nativeRunId -or $Artifact.workflow_run.head_sha -cne $Pins.nativeHeadSha -or
        $Artifact.workflow_run.repository_id -ne $Run.repository.id -or $Artifact.workflow_run.head_repository_id -ne $Run.repository.id) {
        throw 'Pinned hosted native run/artifact provenance differs; no executable will be used.'
    }
}
function Receive-HostedNativeCore([string]$CoreTarget) {
    $workspace = [IO.Path]::GetFullPath($env:GITHUB_WORKSPACE)
    if (-not [string]::Equals([IO.Path]::GetFullPath($PSCommandPath), (Join-Path $workspace 'android/tools/windows-whole-device-tun-lab.ps1'), [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Only the canonical android/tools/windows-whole-device-tun-lab.ps1 may run.'
    }
    $metadata = @{}
    foreach ($entry in @{ manifest = 'android/native/artifact-manifest.json'; patch = 'android/native/mihomo-patch.json';
        source = 'android/native/source-provenance.json'; product = 'android/app/src/main/assets/product-contract.json' }.GetEnumerator()) {
        $file = [IO.Path]::GetFullPath((Join-Path $workspace $entry.Value))
        Assert-NoReparse ([IO.Path]::GetDirectoryName($file))
        $info = Get-Item -LiteralPath $file
        if ($info.PSIsContainer -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $info.Length -gt 1MB) { throw 'Canonical metadata must be regular bounded files.' }
        $metadata[$entry.Key] = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    }
    Assert-NativeLabMetadata $pins $metadata.manifest $metadata.patch $metadata.source $metadata.product
    if ([string]::IsNullOrWhiteSpace($env:GH_TOKEN)) { throw 'Read-only GitHub Actions token is required for the fixed native artifact.' }
    $handler = [Net.Http.HttpClientHandler]::new(); $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler); $client.Timeout = [TimeSpan]::FromSeconds(150)
    $base = 'https://api.github.com/repos/gohrayson/autopilot-android'
    $inputStage = 'run-and-artifact-metadata'
    try {
        function Read-NativeApi([string]$Suffix) {
            $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $base + $Suffix)
            try {
                $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $env:GH_TOKEN)
                $null = $request.Headers.TryAddWithoutValidation('User-Agent', 'Autopilot-whole-device-TUN-lab')
                $null = $request.Headers.TryAddWithoutValidation('Accept', 'application/vnd.github+json')
                $response = $client.SendAsync($request).GetAwaiter().GetResult()
                try {
                    if ([int]$response.StatusCode -ne 200) { throw 'Native artifact metadata request failed.' }
                    $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                    if ([Text.Encoding]::UTF8.GetByteCount($text) -gt 1MB) { throw 'Native artifact metadata exceeded bound.' }
                    return $text | ConvertFrom-Json
                } finally { $response.Dispose() }
            } finally { $request.Dispose() }
        }
        $run = Read-NativeApi "/actions/runs/$($pins.nativeRunId)"
        $artifact = Read-NativeApi "/actions/artifacts/$($pins.nativeArtifactId)"
        $inputStage = 'immutable-provenance'
        Assert-NativeArtifactProvenance $pins $run $artifact
        $inputStage = 'trusted-artifact-redirect'
        $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, "$base/actions/artifacts/$($pins.nativeArtifactId)/zip")
        try {
            $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $env:GH_TOKEN)
            $null = $request.Headers.TryAddWithoutValidation('User-Agent', 'Autopilot-whole-device-TUN-lab')
            $response = $client.SendAsync($request).GetAwaiter().GetResult()
            try {
                if ([int]$response.StatusCode -ne 302) { throw 'Native artifact download must return its signed CDN redirect.' }
                $location = $response.Headers.Location
                if (-not $location.IsAbsoluteUri -or $location.Scheme -cne 'https' -or $location.UserInfo -or -not $location.IsDefaultPort -or
                    -not ($location.Host.EndsWith('.blob.core.windows.net') -or $location.Host.EndsWith('.actions.githubusercontent.com'))) {
                    throw 'Untrusted native artifact download redirect.'
                }
            } finally { $response.Dispose() }
        } finally { $request.Dispose() }
        # A new unauthenticated request prevents forwarding the Actions token.
        $inputStage = 'bounded-artifact-download'
        $download = $client.GetAsync($location, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        try {
            if ([int]$download.StatusCode -ne 200) { throw 'Pinned native artifact download failed.' }
            $archive = Assert-LabPath (Join-Path $lab 'hosted-native-input.zip')
            $stream = $download.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $output = [IO.File]::Open($archive, [IO.FileMode]::CreateNew)
            $deadline = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(120))
            try {
                $buffer = [byte[]]::new(65536); $size = 0
                while (($read = $stream.ReadAsync($buffer, 0, $buffer.Length, $deadline.Token).GetAwaiter().GetResult()) -gt 0) {
                    $size += $read
                    if ($size -gt $pins.nativeArchiveSize) { throw 'Native artifact exceeded exact pinned size.' }
                    $output.Write($buffer, 0, $read)
                }
            } finally { $deadline.Dispose(); $output.Dispose(); $stream.Dispose() }
            $inputStage = 'exact-artifact-zip-hash'
            if ($size -ne $pins.nativeArchiveSize -or (Get-Sha $archive) -cne $pins.nativeArchiveSha256) { throw 'Native artifact ZIP digest/size mismatch.' }
        } finally { $download.Dispose() }
        $inputStage = 'canonical-windows-executable'
        Expand-OnlyEntry $archive ('artifacts/' + $pins.exeFile) $CoreTarget $pins.exeSize
        if ((Get-Sha $CoreTarget) -cne $pins.exeSha256 -or (Get-Item -LiteralPath $CoreTarget).Length -ne $pins.exeSize) { throw 'Hosted core differs from the canonical current Windows pin.' }
        $proof = [ordered]@{ repository = 'gohrayson/autopilot-android'; runId = $run.id; runAttempt = $run.run_attempt; headSha = $run.head_sha;
            workflow = $run.path; artifactId = $artifact.id; artifactName = $artifact.name; artifactDigest = $artifact.digest;
            artifactSize = $size; canonicalManifestMatched = $true; patchAndSourceProvenanceMatched = $true;
            nativeBundleAppVersion = $pins.nativeBundleAppVersion; testedAppSourceVersion = $metadata.product.productVersion;
            coreFile = $pins.exeFile; coreSha256 = $pins.exeSha256; coreSize = $pins.exeSize }
        Write-Json 'native-input-provenance.json' $proof
        return $proof
    } catch {
        # Never retain an authenticated response, bearer header or signed CDN URL.
        throw "Pinned hosted native input failed at $inputStage; no token or download URL retained."
    } finally { $client.Dispose(); $handler.Dispose() }
}
function Expand-OnlyEntry([string]$Archive, [string]$EntryName, [string]$Target, [long]$ExpectedSize = 0) {
    $zip = [IO.Compression.ZipFile]::OpenRead((Assert-LabPath $Archive))
    try {
        $entries = @($zip.Entries | Where-Object { $_.FullName -ceq $EntryName })
        if ($entries.Count -ne 1) { throw "Expected one pinned archive entry: $EntryName" }
        if ($ExpectedSize -gt 0 -and $entries[0].Length -ne $ExpectedSize) { throw 'Pinned archive entry uncompressed size differs.' }
        $targetPath = Assert-LabPath $Target
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0], $targetPath, $false)
    } finally { $zip.Dispose() }
}
function Wait-Gate([string]$Label, [scriptblock]$Check, [int]$Seconds = 20) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        if (& $Check) { return }
        Start-Sleep -Milliseconds 200
    } while ($timer.Elapsed.TotalSeconds -lt $Seconds)
    throw "Timed out: $Label"
}

# Canonical scoped-lab integrity/driver helpers, copied without its top-level runtime.
function Get-HostInvariant {
    # Compare in memory. Never upload global routes, NIC names, IPs or DNS servers.
    $defaults = @(Get-NetRoute -PolicyStore ActiveStore | Where-Object { $_.DestinationPrefix -in @('0.0.0.0/0', '::/0') } |
        Select-Object InterfaceIndex, DestinationPrefix, NextHop, RouteMetric | Sort-Object InterfaceIndex, DestinationPrefix, NextHop)
    $dns = @(Get-DnsClientServerAddress | Where-Object { $_.InterfaceIndex -in $script:baselineInterfaceIndexes } |
        Select-Object InterfaceIndex, AddressFamily, ServerAddresses | Sort-Object InterfaceIndex, AddressFamily)
    return [ordered]@{ defaults = Get-TextSha ($defaults | ConvertTo-Json -Depth 8 -Compress); dns = Get-TextSha ($dns | ConvertTo-Json -Depth 8 -Compress) }
}
function Assert-HostInvariant {
    $now = Get-HostInvariant
    if ($now.defaults -cne $baseline.defaults -or $now.dns -cne $baseline.dns) { throw 'Default route or pre-existing NIC DNS changed; gate failed.' }
}
function Get-OwnedAdapter([string]$Name) {
    return ,@(Get-NetAdapter -IncludeHidden | Where-Object { $_.Name -ceq $Name })
}
function Initialize-LabWindowsModules {
    $groups = [ordered]@{
        NetAdapter = @('Get-NetAdapter')
        NetTCPIP = @('Get-NetRoute', 'Get-NetIPAddress', 'New-NetRoute', 'Remove-NetRoute', 'Find-NetRoute')
        DnsClient = @('Get-DnsClientServerAddress')
        PnpDevice = @('Get-PnpDevice', 'Get-PnpDeviceProperty')
        Dism = @('Get-WindowsDriver')
    }
    $providers = @()
    foreach ($entry in $groups.GetEnumerator()) {
        $missing = @($entry.Value | Where-Object { $null -eq (Get-Command -Name $_ -ErrorAction SilentlyContinue) })
        if ($missing.Count) { Import-Module -Name $entry.Key -UseWindowsPowerShell -Global -ErrorAction Stop }
        foreach ($name in $entry.Value) {
            $command = Get-Command -Name $name -ErrorAction SilentlyContinue
            if ($null -eq $command) { throw "Required hosted Windows command unavailable: $name" }
            $providers += [ordered]@{ command = $name; source = $command.Source; type = [string]$command.CommandType }
        }
    }
    return ,$providers
}
function Test-OwnedSignedDriver([string]$PnpDeviceId, [object[]]$Rows) {
    if ([string]::IsNullOrWhiteSpace($PnpDeviceId)) { return $false }
    # Windows/WMI device identifiers are full strings with case-insensitive
    # equality. The GUID and every separator still have to match; no prefix or
    # substring match is accepted. WMI may uppercase the adapter's "Wintun".
    $matches = @($Rows | Where-Object { [string]::Equals([string]$_.DeviceID, $PnpDeviceId, [StringComparison]::OrdinalIgnoreCase) })
    return $matches.Count -eq 1 -and $matches[0].IsSigned -is [bool] -and $matches[0].IsSigned -and $matches[0].DriverProviderName -ieq 'WireGuard LLC'
}
function Get-PnpRowIdentity($Row) {
    $values = @()
    foreach ($key in @('InstanceId', 'DeviceID', 'Device')) {
        $property = $Row.PSObject.Properties[$key]
        if ($null -ne $property -and $property.Value -is [string]) { $values += $property.Value }
    }
    if ($values.Count -eq 0 -or [string]::IsNullOrWhiteSpace($values[0]) -or @($values | Where-Object { -not [string]::Equals($_, $values[0], [StringComparison]::OrdinalIgnoreCase) }).Count) { return $null }
    return $values[0]
}
function Get-PnpDriverBinding($Adapter, [object[]]$Devices, [object[]]$Properties) {
    # Pure full-identity predicate, also exercised by AST-only fixture tests.
    try {
        $match = [regex]::Match($Adapter.Pnp, '(?i)^SWD\\WINTUN\\(\{[a-f0-9-]{36}\})$')
        $classes = @()
        if ($Devices.Count -eq 1) {
            foreach ($key in @('Class', 'PNPClass')) {
                $property = $Devices[0].PSObject.Properties[$key]
                if ($null -ne $property -and $property.Value -is [string]) { $classes += $property.Value }
            }
        }
        if (-not $match.Success -or [Guid]$match.Groups[1].Value -ne [Guid]$Adapter.Guid -or $Devices.Count -ne 1 -or
            -not [string]::Equals((Get-PnpRowIdentity $Devices[0]), $Adapter.Pnp, [StringComparison]::OrdinalIgnoreCase) -or
            $Devices[0].Status -cne 'OK' -or $classes.Count -eq 0 -or @($classes | Where-Object { $_ -cne 'Net' }).Count) { return $null }
        $keys = @('DEVPKEY_Device_DriverInfPath', 'DEVPKEY_Device_DriverProvider', 'DEVPKEY_Device_DriverVersion')
        if ($Properties.Count -ne $keys.Count) { return $null }
        $data = @{}
        foreach ($key in $keys) {
            $rows = @($Properties | Where-Object { $_.KeyName -ceq $key })
            if ($rows.Count -ne 1 -or -not [string]::Equals((Get-PnpRowIdentity $rows[0]), $Adapter.Pnp, [StringComparison]::OrdinalIgnoreCase) -or
                $rows[0].Data -isnot [string] -or $rows[0].Data.Length -gt 256 -or $rows[0].Data -match '[\x00-\x1f\x7f]') { return $null }
            $data[$key] = $rows[0].Data
        }
        if ($data[$keys[0]] -notmatch '^oem[0-9]{1,4}\.inf$' -or $data[$keys[1]] -ine 'WireGuard LLC' -or $data[$keys[2]] -notmatch '^\d+\.\d+\.\d+\.\d+$') { return $null }
        return [pscustomobject]@{ InstanceId = $Adapter.Pnp; AdapterGuid = $Adapter.Guid; InfName = $data[$keys[0]]; Provider = $data[$keys[1]]; Version = $data[$keys[2]] }
    } catch { return $null }
}
function Get-DriverPackageFingerprint($Package) {
    try {
        $files = @($Package.files)
        if ($files.Count -lt 3 -or $files.Count -gt 64 -or $Package.publishedInfSha256 -cnotmatch '^[a-f0-9]{64}$' -or
            @($files | Where-Object { $_.file -like '*.cat' }).Count -ne 1 -or
            @($files | Where-Object { $_.file -like '*.sys' }).Count -lt 1 -or
            @($files | Where-Object { $_.file -like '*.inf' }).Count -lt 1) { return $null }
        $original = @($files | Where-Object { $_.file -ceq $Package.originalInfFile -and $_.file -like '*.inf' })
        if ($original.Count -ne 1 -or $original[0].sha256 -cne $Package.publishedInfSha256) { return $null }
        $generatedInfCache = [IO.Path]::ChangeExtension($Package.originalInfFile, '.pnf')
        $seen = @{}; $normalized = @()
        foreach ($file in @($files | Sort-Object file)) {
            if ($file.file -cnotmatch '^[a-z0-9][a-z0-9._/-]{0,200}$' -or $file.file.Contains('..') -or $seen.ContainsKey($file.file) -or
                $file.sha256 -cnotmatch '^[a-f0-9]{64}$' -or ($file.sizeBytes -isnot [long] -and $file.sizeBytes -isnot [int]) -or
                $file.sizeBytes -le 0 -or $file.sizeBytes -gt 16MB) { return $null }
            $seen[$file.file] = $true
            if ($file.file -match '\.(cat|sys)$' -and ($file.signatureStatus -cne 'Valid' -or
                $file.signerThumbprint -notmatch '^[a-fA-F0-9]{40}$' -or $file.signerSubject -notmatch 'Microsoft Windows Hardware Compatibility Publisher')) { return $null }
            $record = [ordered]@{ file = $file.file; sizeBytes = $file.sizeBytes; sha256 = $file.sha256;
                signatureStatus = $file.signatureStatus; signerThumbprint = $file.signerThumbprint; signerSubject = $file.signerSubject }
            # SetupAPI may add the corresponding precompiled INF cache later.
            # Keep validating/retaining that record, but only this exact cache
            # name is excluded from signed driver payload identity.
            if ($file.file -cne $generatedInfCache) { $normalized += $record }
        }
        return Get-TextSha ([ordered]@{ inf = $Package.infName.ToLowerInvariant(); provider = $Package.provider.ToLowerInvariant(); version = $Package.version;
            originalInfFile = $Package.originalInfFile; publishedInfSha256 = $Package.publishedInfSha256; files = $normalized } | ConvertTo-Json -Depth 10 -Compress)
    } catch { return $null }
}
function Test-SignedPackageContinuity($Binding, $CurrentPackage, $PreviousProof) {
    try {
        if ($null -eq $PreviousProof -or $PreviousProof.phase -cne 'stop' -or
            -not (Test-OwnedSignedDriver $PreviousProof.binding.InstanceId @($PreviousProof.signedDriver)) -or
            $PreviousProof.signedDriver.InfName -ine $PreviousProof.binding.InfName -or
            $PreviousProof.signedDriver.DriverVersion -cne $PreviousProof.binding.Version -or
            $Binding.InfName -ine $PreviousProof.binding.InfName -or $Binding.Provider -ine $PreviousProof.binding.Provider -or
            $Binding.Version -cne $PreviousProof.binding.Version -or $CurrentPackage.infName -ine $Binding.InfName -or
            $CurrentPackage.provider -ine $Binding.Provider -or $CurrentPackage.version -cne $Binding.Version) { return $false }
        $current = Get-DriverPackageFingerprint $CurrentPackage
        $previous = Get-DriverPackageFingerprint $PreviousProof.package
        return $null -ne $current -and $current -ceq $previous
    } catch { return $false }
}
function Assert-OwnedDriverRows([string]$PnpDeviceId, [object[]]$Rows) {
    if ($Rows.Count -gt 0 -and ($Rows.Count -ne 1 -or -not (Test-OwnedSignedDriver $PnpDeviceId $Rows))) {
        throw 'Present owned-device WMI driver is unsigned, foreign or ambiguous; fallback forbidden.'
    }
}
function Resolve-OwnedDriverProof([string]$Phase, [string]$PnpDeviceId, [object[]]$Rows, $Binding, $Package, $PreviousProof) {
    Assert-OwnedDriverRows $PnpDeviceId $Rows
    if ($null -eq $Binding) { return $null }
    if (-not [string]::Equals($Binding.InstanceId, $PnpDeviceId, [StringComparison]::OrdinalIgnoreCase)) { throw 'Current PnP instance identity differs.' }
    if ($Rows.Count -eq 1) {
        $driver = $Rows[0]
        if ($driver.InfName -ine $Binding.InfName -or $driver.DriverVersion -cne $Binding.Version -or $driver.DriverProviderName -ine $Binding.Provider -or
            $Package.infName -ine $Binding.InfName -or $Package.provider -ine $Binding.Provider -or $Package.version -cne $Binding.Version -or
            $null -eq (Get-DriverPackageFingerprint $Package)) { throw 'Current PnP/package differs from the signed WMI driver; fallback forbidden.' }
        return [ordered]@{ signed = $true; signer = $driver.Signer; version = $Binding.Version; provider = $Binding.Provider;
            pnpInstanceId = $Binding.InstanceId; infName = $Binding.InfName; proofMethod = 'exact-WMI-plus-current-PnP-signed-package'; packageProof = $Package }
    }
    if ($Phase -ceq 'crash' -and $null -ne $PreviousProof) {
        if (-not (Test-SignedPackageContinuity $Binding $Package $PreviousProof)) { return $null }
        return [ordered]@{ signed = $true; signer = $PreviousProof.signedDriver.Signer; version = $Binding.Version; provider = $Binding.Provider;
            pnpInstanceId = $Binding.InstanceId; infName = $Binding.InfName; proofMethod = 'exact-current-PnP-plus-unchanged-signed-Stop-package';
            priorSignedPnpInstanceId = $PreviousProof.binding.InstanceId; currentWmiRows = 0; packageProof = $Package }
    }
    return $null
}
function Read-OwnedPnpBinding($Adapter) {
    $devices = @(Get-PnpDevice -InstanceId $Adapter.Pnp -PresentOnly -ErrorAction Stop)
    $properties = @(Get-PnpDeviceProperty -InstanceId $Adapter.Pnp -KeyName @('DEVPKEY_Device_DriverInfPath', 'DEVPKEY_Device_DriverProvider', 'DEVPKEY_Device_DriverVersion') -ErrorAction Stop)
    return Get-PnpDriverBinding $Adapter $devices $properties
}
function Read-DriverPackageProof($Binding, [string]$Phase) {
    $packages = @(Get-WindowsDriver -Online -Driver $Binding.InfName -ScratchDirectory $lab -LogPath (Assert-LabPath (Join-Path $lab "$Phase-dism.log")) -ErrorAction Stop |
        Select-Object Driver, OriginalFileName, ProviderName, Version -Unique)
    if ($packages.Count -ne 1 -or [IO.Path]::GetFileName([string]$packages[0].Driver) -ine $Binding.InfName -or
        $packages[0].ProviderName -ine $Binding.Provider -or [string]$packages[0].Version -cne $Binding.Version) { throw 'Current exact PnP binding did not resolve to one matching installed driver package.' }
    $storeRoot = [IO.Path]::GetFullPath((Join-Path $env:SystemRoot 'System32/DriverStore/FileRepository')).TrimEnd('\')
    $originalInf = [IO.Path]::GetFullPath([string]$packages[0].OriginalFileName)
    if (-not $originalInf.StartsWith($storeRoot + '\', [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetExtension($originalInf) -ine '.inf') { throw 'Driver package escaped the Windows DriverStore.' }
    $directory = [IO.Path]::GetDirectoryName($originalInf); Assert-NoReparse $directory
    $entries = @(Get-ChildItem -LiteralPath $directory -Recurse -Force)
    if (@($entries | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) { throw 'Reparse driver-package entry refused.' }
    $files = @($entries | Where-Object { -not $_.PSIsContainer })
    if ($files.Count -lt 3 -or $files.Count -gt 64) { throw 'Driver package file count exceeded bound.' }
    $proof = [ordered]@{ infName = $Binding.InfName; provider = $Binding.Provider; version = $Binding.Version;
        originalInfFile = [IO.Path]::GetRelativePath($directory, $originalInf).Replace('\', '/').ToLowerInvariant(); files = @(); publishedInfSha256 = $null }
    $total = 0
    foreach ($file in $files) {
        $total += $file.Length
        if ($file.Length -le 0 -or $file.Length -gt 16MB -or $total -gt 32MB -or -not $file.FullName.StartsWith($directory + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Driver package file escaped bounds.' }
        $record = [ordered]@{ file = [IO.Path]::GetRelativePath($directory, $file.FullName).Replace('\', '/').ToLowerInvariant();
            sizeBytes = [long]$file.Length; sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant();
            signatureStatus = $null; signerThumbprint = $null; signerSubject = $null }
        if ($file.Extension -in @('.cat', '.sys')) {
            $signature = Get-AuthenticodeSignature -LiteralPath $file.FullName
            if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or
                $signature.SignerCertificate.Subject -notmatch 'Microsoft Windows Hardware Compatibility Publisher') { throw 'Current owned driver/catalog Authenticode verification failed.' }
            $record.signatureStatus = [string]$signature.Status; $record.signerThumbprint = $signature.SignerCertificate.Thumbprint
            $record.signerSubject = $signature.SignerCertificate.Subject
        }
        $proof.files += $record
    }
    $publishedInf = [IO.Path]::GetFullPath((Join-Path $env:SystemRoot ('INF/' + $Binding.InfName)))
    Assert-NoReparse ([IO.Path]::GetDirectoryName($publishedInf))
    $published = Get-Item -LiteralPath $publishedInf
    if ($published.PSIsContainer -or ($published.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $published.Length -gt 1MB) { throw 'Published owned INF is not a regular bounded file.' }
    $proof.publishedInfSha256 = (Get-FileHash -LiteralPath $publishedInf -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($proof.publishedInfSha256 -cne (Get-FileHash -LiteralPath $originalInf -Algorithm SHA256).Hash.ToLowerInvariant() -or
        $null -eq (Get-DriverPackageFingerprint $proof)) { throw 'Published INF/package byte or signed-catalog binding failed.' }
    return [pscustomobject]$proof
}

$fixtureSource = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

// Hosted disposable-fixture helper. No real provider or Internet forwarding.
public static class FixtureTlsDiagnostic {
    public static Dictionary<string, object> Describe(string role, string stage, Exception error, bool? hasPrivateKey) {
        var frames = new List<Dictionary<string, object>>();
        for (int depth = 0; error != null && depth < 6; depth++, error = error.InnerException) {
            string type = error.GetType().Name;
            if (!System.Text.RegularExpressions.Regex.IsMatch(type, "^[A-Za-z0-9_.+]{1,96}$")) type = "Exception";
            var frame = new Dictionary<string, object> {{"depth", depth}, {"type", type}, {"hResult", error.HResult}, {"hResultHex", "0x" + unchecked((uint)error.HResult).ToString("X8")}};
            if (error is System.ComponentModel.Win32Exception native) {
                frame["nativeErrorCode"] = native.NativeErrorCode; frame["nativeErrorCodeHex"] = "0x" + unchecked((uint)native.NativeErrorCode).ToString("X8");
            }
            if (error is SocketException socket) frame["socketErrorCode"] = socket.SocketErrorCode.ToString();
            frames.Add(frame);
        }
        return new Dictionary<string, object> {{"role", role}, {"stage", stage}, {"success", false}, {"hasPrivateKey", hasPrivateKey}, {"frames", frames.ToArray()}, {"messagesIncluded", false}};
    }
}
public sealed class OwnedFixtureLeafKey : IDisposable {
    readonly string name;
    readonly System.Security.Cryptography.CngProvider provider = System.Security.Cryptography.CngProvider.MicrosoftSoftwareKeyStorageProvider;
    System.Security.Cryptography.CngKey key;
    System.Security.Cryptography.RSACng rsa;
    bool created, deleted, absenceVerified;
    OwnedFixtureLeafKey(string nonce) { name = "AutopilotFixtureTLS-" + nonce; }
    public System.Security.Cryptography.RSA Rsa { get { if (rsa == null || deleted) throw new ObjectDisposedException(nameof(OwnedFixtureLeafKey)); return rsa; } }
    public static OwnedFixtureLeafKey Create(string nonce) {
        if (nonce == null || !System.Text.RegularExpressions.Regex.IsMatch(nonce, "^[a-f0-9]{32}$")) throw new IOException("OWNED_TLS_KEY_NONCE");
        var owner = new OwnedFixtureLeafKey(nonce);
        if (System.Security.Cryptography.CngKey.Exists(owner.name, owner.provider, System.Security.Cryptography.CngKeyOpenOptions.None)) throw new IOException("OWNED_TLS_KEY_ALREADY_EXISTS");
        try {
            var options = new System.Security.Cryptography.CngKeyCreationParameters {
                Provider = owner.provider, KeyCreationOptions = System.Security.Cryptography.CngKeyCreationOptions.None,
                ExportPolicy = System.Security.Cryptography.CngExportPolicies.None,
                KeyUsage = System.Security.Cryptography.CngKeyUsages.Signing | System.Security.Cryptography.CngKeyUsages.Decryption,
                UIPolicy = new System.Security.Cryptography.CngUIPolicy(System.Security.Cryptography.CngUIProtectionLevels.None)
            };
            options.Parameters.Add(new System.Security.Cryptography.CngProperty("Length", BitConverter.GetBytes(2048), System.Security.Cryptography.CngPropertyOptions.None));
            // No overwrite flag and no existing-key open: this object owns only
            // the exact new user-scoped key it successfully creates here.
            owner.key = System.Security.Cryptography.CngKey.Create(System.Security.Cryptography.CngAlgorithm.Rsa, owner.name, options);
            owner.created = true;
            if (owner.key.IsEphemeral || owner.key.IsMachineKey || owner.key.KeyName != owner.name || !owner.key.Provider.Equals(owner.provider) || owner.key.ExportPolicy != System.Security.Cryptography.CngExportPolicies.None || owner.key.KeySize != 2048) throw new IOException("OWNED_TLS_KEY_READBACK");
            owner.rsa = new System.Security.Cryptography.RSACng(owner.key);
            return owner;
        } catch { if (owner.created) owner.CloseAndDelete(); throw; }
    }
    public Dictionary<string, object> Proof() {
        return new Dictionary<string, object> {{"name", name}, {"provider", provider.Provider}, {"scope", "current-user"}, {"ownedCreated", created}, {"persisted", true}, {"exportable", false}, {"privateKeyExported", false}, {"deleted", deleted}, {"absentAfterCleanup", absenceVerified}};
    }
    public Dictionary<string, object> CloseAndDelete() {
        if (!created) throw new IOException("OWNED_TLS_KEY_NOT_OWNED");
        if (!deleted) {
            if (rsa != null) { rsa.Dispose(); rsa = null; }
            if (key == null || key.KeyName != name || !key.Provider.Equals(provider) || key.IsMachineKey || key.IsEphemeral) throw new IOException("OWNED_TLS_KEY_CLEANUP_IDENTITY");
            // Call only after all TLS/certificate users have been disposed.
            // Delete acts on this exact creation handle, never a name pattern.
            key.Delete(); key.Dispose(); key = null; deleted = true;
        }
        absenceVerified = !System.Security.Cryptography.CngKey.Exists(name, provider, System.Security.Cryptography.CngKeyOpenOptions.None);
        if (!absenceVerified) throw new IOException("OWNED_TLS_KEY_CLEANUP_NOT_ABSENT");
        return Proof();
    }
    public void Dispose() { CloseAndDelete(); }
}
public sealed class WholeDeviceFixture : IDisposable {
    public readonly string Marker;
    public readonly ConcurrentQueue<string> TcpHits = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> UdpHits = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> DnsHits = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> SocksHits = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> Errors = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<Dictionary<string, object>> TlsDiagnostics = new ConcurrentQueue<Dictionary<string, object>>();
    int tlsDiagnosticCount;
    public int DeniedBackgroundConnections, DeniedBackgroundDns;
    readonly CancellationTokenSource cancel = new CancellationTokenSource(TimeSpan.FromMinutes(10));
    readonly ConcurrentBag<IDisposable> sockets = new ConcurrentBag<IDisposable>();
    readonly ConcurrentBag<Task> tasks = new ConcurrentBag<Task>();
    readonly TcpListener echo, socks, doh;
    readonly UdpClient echoUdp;
    readonly X509Certificate2 certificate;
    string ownedProbeDomain;
    public int EchoPort { get { return ((IPEndPoint)echo.LocalEndpoint).Port; } }
    public int SocksPort { get { return ((IPEndPoint)socks.LocalEndpoint).Port; } }
    public int DohPort { get { return ((IPEndPoint)doh.LocalEndpoint).Port; } }
    void TlsFailure(string role, string stage, Exception error) {
        if (cancel.IsCancellationRequested) return;
        if (Interlocked.Increment(ref tlsDiagnosticCount) <= 16) TlsDiagnostics.Enqueue(FixtureTlsDiagnostic.Describe(role, stage, error, certificate.HasPrivateKey));
    }
    public WholeDeviceFixture(string marker, X509Certificate2 serverCertificate) {
        Marker = marker; certificate = serverCertificate;
        echo = new TcpListener(IPAddress.Loopback, 0); echo.Start();
        socks = new TcpListener(IPAddress.Loopback, 0); socks.Start();
        doh = new TcpListener(IPAddress.Loopback, 0); doh.Start();
        echoUdp = new UdpClient(new IPEndPoint(IPAddress.Loopback, EchoPort)); sockets.Add(echoUdp);
        tasks.Add(Accept(echo, Echo)); tasks.Add(Accept(socks, Socks)); tasks.Add(Accept(doh, Doh)); tasks.Add(EchoDatagrams());
    }
    static string ExpectedOwnedProbeDomain(string marker) {
        var match = System.Text.RegularExpressions.Regex.Match(marker ?? "", "^AUTOPILOT_(?:SERVICE|WHOLE_TUN)_([a-f0-9]{32})$");
        return match.Success ? "probe-" + match.Groups[1].Value + ".whole-device.autopilot.test" : null;
    }
    public void ConfigureOwnedProbeDomain(string exactHost) {
        string expected = ExpectedOwnedProbeDomain(Marker);
        if (expected == null || !String.Equals(exactHost, expected, StringComparison.Ordinal)) throw new IOException("OWNED_PROBE_DOMAIN_BINDING");
        if (Interlocked.CompareExchange(ref ownedProbeDomain, exactHost, null) != null) throw new IOException("OWNED_PROBE_DOMAIN_ALREADY_CONFIGURED");
    }
    public static bool IsOwnedProbeDomainTarget(string marker, string configuredHost, string targetHost, int targetPort, int echoPort, bool ownedTrustedDohObserved) {
        if (!ownedTrustedDohObserved || echoPort < 1 || echoPort > 65535 || targetPort != echoPort || String.IsNullOrEmpty(configuredHost)) return false;
        string expected = ExpectedOwnedProbeDomain(marker);
        return expected != null && String.Equals(configuredHost, expected, StringComparison.Ordinal) && String.Equals(targetHost, expected, StringComparison.Ordinal);
    }
    static byte[] Read(Stream stream, int count) {
        if (count < 0 || count > 65536) throw new IOException("READ_BOUND");
        byte[] bytes = new byte[count]; int at = 0;
        while (at < count) { int n = stream.Read(bytes, at, count - at); if (n == 0) throw new EndOfStreamException(); at += n; }
        return bytes;
    }
    public static byte[] Line(Stream stream, int maximum = 4096) {
        using (var bytes = new MemoryStream()) {
            for (int i = 0; i < maximum; i++) { int value = stream.ReadByte(); if (value < 0) throw new EndOfStreamException(); bytes.WriteByte((byte)value); if (value == 10) return bytes.ToArray(); }
            throw new IOException("LINE_BOUND");
        }
    }
    async Task Accept(TcpListener listener, Action<TcpClient> handler) {
        try { while (!cancel.IsCancellationRequested) {
            TcpClient client = await listener.AcceptTcpClientAsync(cancel.Token); sockets.Add(client);
            tasks.Add(Task.Run(() => { using (client) {
                try { client.ReceiveTimeout = 10000; client.SendTimeout = 10000; handler(client); }
                catch (Exception error) { if (!cancel.IsCancellationRequested && !(error is EndOfStreamException) && !(error is IOException)) Errors.Enqueue("TCP_" + error.GetType().Name); }
            } }));
        } } catch (OperationCanceledException) { } catch (ObjectDisposedException) { }
    }
    void Echo(TcpClient client) {
        if (!IPAddress.IsLoopback(((IPEndPoint)client.Client.RemoteEndPoint).Address)) throw new IOException("NONLOOPBACK_ECHO");
        client.ReceiveTimeout = 30000;
        while (!cancel.IsCancellationRequested) {
            string payload = Encoding.ASCII.GetString(Line(client.GetStream())).TrimEnd('\n');
            if (!payload.StartsWith(Marker + "|", StringComparison.Ordinal)) throw new IOException("ECHO_MARKER");
            TcpHits.Enqueue(payload);
            byte[] response = Encoding.ASCII.GetBytes(Marker + "|" + payload + "\n"); client.GetStream().Write(response);
        }
    }
    async Task EchoDatagrams() {
        try { while (!cancel.IsCancellationRequested) {
            var datagram = await echoUdp.ReceiveAsync(cancel.Token);
            if (!IPAddress.IsLoopback(datagram.RemoteEndPoint.Address)) { Interlocked.Increment(ref DeniedBackgroundConnections); continue; }
            string payload = Encoding.ASCII.GetString(datagram.Buffer);
            if (!payload.StartsWith(Marker + "|", StringComparison.Ordinal)) { Errors.Enqueue("UDP_MARKER"); continue; }
            UdpHits.Enqueue(payload); byte[] reply = Encoding.ASCII.GetBytes(Marker + "|" + payload);
            await echoUdp.SendAsync(reply, datagram.RemoteEndPoint, cancel.Token);
        } } catch (OperationCanceledException) { } catch (ObjectDisposedException) { }
    }
    struct Destination { public string Address; public int Port; public int HeaderBytes; }
    static Destination DestinationFrom(Stream stream, int type) {
        string address;
        if (type == 1 || type == 4) address = new IPAddress(Read(stream, type == 1 ? 4 : 16)).ToString();
        else if (type == 3) { int size = stream.ReadByte(); if (size < 1 || size > 253) throw new IOException("SOCKS_DOMAIN"); address = Encoding.ASCII.GetString(Read(stream, size)); }
        else throw new IOException("SOCKS_ADDRESS");
        byte[] port = Read(stream, 2); return new Destination { Address = address, Port = (port[0] << 8) | port[1] };
    }
    static byte[] Reply(int port) { return new byte[] { 5, 0, 0, 1, 127, 0, 0, 1, (byte)(port >> 8), (byte)port }; }
    bool MarkerTarget(Destination target) {
        if (target.Port != EchoPort) return false;
        if (target.Address == "203.0.113.7" || target.Address == "2001:db8::7") return true;
        string domain = Volatile.Read(ref ownedProbeDomain);
        if (domain == null) return false;
        bool trustedDoh = DnsHits.Contains(domain + "|1|trusted-tls") || DnsHits.Contains(domain + "|28|trusted-tls");
        return IsOwnedProbeDomainTarget(Marker, domain, target.Address, target.Port, EchoPort, trustedDoh);
    }
    void Socks(TcpClient client) {
        if (!IPAddress.IsLoopback(((IPEndPoint)client.Client.RemoteEndPoint).Address)) throw new IOException("NONLOOPBACK_SOCKS");
        Stream stream = client.GetStream(); byte[] hello = Read(stream, 2);
        if (hello[0] != 5 || hello[1] < 1) throw new IOException("SOCKS_GREETING");
        byte[] methods = Read(stream, hello[1]); if (!methods.Contains((byte)2)) throw new IOException("SOCKS_AUTH_REQUIRED"); stream.Write(new byte[] { 5, 2 });
        int version = stream.ReadByte(), userLength = stream.ReadByte();
        if (version != 1 || userLength < 1 || userLength > 64) throw new IOException("SOCKS_AUTH");
        string username = Encoding.ASCII.GetString(Read(stream, userLength)); int passwordLength = stream.ReadByte();
        if (passwordLength < 1 || passwordLength > 128) throw new IOException("SOCKS_AUTH");
        string password = Encoding.ASCII.GetString(Read(stream, passwordLength));
        if (!username.StartsWith("fixture-", StringComparison.Ordinal) || password != Marker) throw new IOException("SOCKS_AUTH");
        stream.Write(new byte[] { 1, 0 }); byte[] header = Read(stream, 4);
        if (header[0] != 5 || header[2] != 0) throw new IOException("SOCKS_HEADER");
        Destination target = DestinationFrom(stream, header[3]);
        if (header[1] == 3) {
            var udp = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0)); sockets.Add(udp);
            tasks.Add(UdpAssociation(udp, username)); stream.Write(Reply(((IPEndPoint)udp.Client.LocalEndPoint).Port));
            client.ReceiveTimeout = 0;
            try { while (!cancel.IsCancellationRequested && stream.ReadByte() != -1) { } } catch (IOException) { }
            udp.Dispose(); return;
        }
        if (header[1] != 1) throw new IOException("SOCKS_COMMAND");
        bool marker = MarkerTarget(target), tlsDns = target.Address == "1.1.1.1" && target.Port == 443;
        if (!marker && !tlsDns) { Interlocked.Increment(ref DeniedBackgroundConnections); stream.Write(new byte[] { 5, 2, 0, 1, 0, 0, 0, 0, 0, 0 }); return; }
        using (var outgoing = new TcpClient(AddressFamily.InterNetwork)) {
            if (!outgoing.ConnectAsync(IPAddress.Loopback, marker ? EchoPort : DohPort).Wait(5000)) throw new IOException("OWNED_TARGET_CONNECT");
            outgoing.ReceiveTimeout = 10000; outgoing.SendTimeout = 10000; stream.Write(Reply(marker ? EchoPort : DohPort));
            SocksHits.Enqueue(username + "|" + target.Address + "|" + target.Port);
            if (marker) {
                client.ReceiveTimeout = 30000;
                while (!cancel.IsCancellationRequested) {
                    byte[] payload = Line(stream); string label = Encoding.ASCII.GetString(payload).TrimEnd('\n');
                    SocksHits.Enqueue(username + "|payload|" + label); outgoing.GetStream().Write(payload);
                    stream.Write(Line(outgoing.GetStream()));
                }
            } else {
                Task a = stream.CopyToAsync(outgoing.GetStream(), cancel.Token), b = outgoing.GetStream().CopyToAsync(stream, cancel.Token);
                Task.WhenAny(a, b).GetAwaiter().GetResult();
                try { client.Client.Shutdown(SocketShutdown.Send); outgoing.Client.Shutdown(SocketShutdown.Send); } catch { }
                try { Task.WaitAll(new[] { a, b }, 3000); } catch { }
            }
        }
    }
    async Task UdpAssociation(UdpClient udp, string username) {
        try { while (!cancel.IsCancellationRequested) {
            var datagram = await udp.ReceiveAsync(cancel.Token); byte[] bytes = datagram.Buffer;
            if (!IPAddress.IsLoopback(datagram.RemoteEndPoint.Address) || bytes.Length < 10 || bytes[0] != 0 || bytes[1] != 0 || bytes[2] != 0) { Interlocked.Increment(ref DeniedBackgroundConnections); continue; }
            Destination target; using (var source = new MemoryStream(bytes, 4, bytes.Length - 4, false)) { target = DestinationFrom(source, bytes[3]); target.HeaderBytes = 4 + (int)source.Position; }
            if (!MarkerTarget(target)) { Interlocked.Increment(ref DeniedBackgroundConnections); continue; }
            using (var outgoing = new UdpClient(AddressFamily.InterNetwork)) {
                outgoing.Client.ReceiveTimeout = 5000; outgoing.Connect(IPAddress.Loopback, EchoPort);
                byte[] payload = bytes.Skip(target.HeaderBytes).ToArray(); string label = Encoding.ASCII.GetString(payload);
                SocksHits.Enqueue(username + "|udp|" + label); outgoing.Send(payload); IPEndPoint endpoint = null; byte[] answer = outgoing.Receive(ref endpoint);
                byte[] reply = bytes.Take(target.HeaderBytes).Concat(answer).ToArray(); await udp.SendAsync(reply, datagram.RemoteEndPoint, cancel.Token);
            }
        } } catch (OperationCanceledException) { } catch (ObjectDisposedException) { } catch (SocketException) { }
    }
    byte[] DnsAnswer(byte[] question) {
        if (question.Length < 17 || question[4] != 0 || question[5] != 1) throw new IOException("DNS_HEADER");
        int at = 12; var labels = new List<string>();
        while (at < question.Length && question[at] != 0) { int n = question[at++]; if (n < 1 || n > 63 || at + n >= question.Length) throw new IOException("DNS_LABEL"); labels.Add(Encoding.ASCII.GetString(question, at, n)); at += n; }
        at++; if (at + 4 > question.Length) throw new IOException("DNS_TAIL");
        int type = (question[at] << 8) | question[at + 1]; string name = String.Join(".", labels); int questionEnd = at + 4;
        bool marked = name.EndsWith(".whole-device.autopilot.test", StringComparison.Ordinal);
        if (!marked) { Interlocked.Increment(ref DeniedBackgroundDns); return new byte[] { question[0], question[1], 0x81, 0x83, 0, 1, 0, 0, 0, 0, 0, 0 }.Concat(question.Skip(12).Take(questionEnd - 12)).ToArray(); }
        DnsHits.Enqueue(name + "|" + type + "|trusted-tls"); byte[] data;
        if (type == 16) { byte[] text = Encoding.ASCII.GetBytes(Marker); if (text.Length > 255) throw new IOException("TXT_BOUND"); data = new byte[] { (byte)text.Length }.Concat(text).ToArray(); }
        else if (type == 1 || type == 28) {
            // A fresh ordinary backend resolves its relay hostname through
            // owned HTTPS DNS while capture is active; only this relay role
            // resolves to the loopback fixture. It is never a static host entry.
            bool relay = name.StartsWith("relay-", StringComparison.Ordinal);
            data = IPAddress.Parse(type == 1 ? (relay ? "127.0.0.1" : "203.0.113.7") : (relay ? "::1" : "2001:db8::7")).GetAddressBytes();
        }
        else return new byte[] { question[0], question[1], 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0 }.Concat(question.Skip(12).Take(questionEnd - 12)).ToArray();
        return new byte[] { question[0], question[1], 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0 }.Concat(question.Skip(12).Take(questionEnd - 12)).Concat(new byte[] { 0xc0, 0x0c, 0, (byte)type, 0, 1, 0, 0, 0, 0, (byte)(data.Length >> 8), (byte)data.Length }).Concat(data).ToArray();
    }
    void Doh(TcpClient client) {
        string stage = "server-create-ssl";
        try { using (var tls = new SslStream(client.GetStream(), false)) {
            tls.ReadTimeout = 7000; tls.WriteTimeout = 7000;
            stage = "server-authenticate";
            tls.AuthenticateAsServer(new SslServerAuthenticationOptions { ServerCertificate = certificate, ClientCertificateRequired = false, EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13, ApplicationProtocols = new List<SslApplicationProtocol> { SslApplicationProtocol.Http11 } });
            stage = "server-http-request";
            string request = Encoding.ASCII.GetString(Line(tls)); var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (int n = 0; n < 64; n++) { string line = Encoding.ASCII.GetString(Line(tls, 8192)).TrimEnd('\r', '\n'); if (line.Length == 0) break; int colon = line.IndexOf(':'); if (colon <= 0) throw new IOException("HTTP_HEADER"); headers[line.Substring(0, colon)] = line.Substring(colon + 1).Trim(); if (n == 63) throw new IOException("HTTP_HEADER_BOUND"); }
            byte[] query;
            if (request.StartsWith("POST /dns-query HTTP/1.1", StringComparison.Ordinal)) { int length; if (!headers.TryGetValue("Content-Length", out string value) || !Int32.TryParse(value, out length) || length < 17 || length > 16384) throw new IOException("DOH_SIZE"); query = Read(tls, length); }
            else if (request.StartsWith("GET /dns-query?dns=", StringComparison.Ordinal)) { string encoded = request.Substring(19).Split(' ')[0].Replace('-', '+').Replace('_', '/'); query = Convert.FromBase64String(encoded.PadRight((encoded.Length + 3) / 4 * 4, '=')); }
            else throw new IOException("DOH_METHOD");
            stage = "server-dns-answer";
            byte[] answer = DnsAnswer(query); byte[] response = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: " + answer.Length + "\r\nConnection: close\r\n\r\n"); tls.Write(response); tls.Write(answer); tls.Flush();
        } } catch (Exception error) { TlsFailure("server", stage, error); throw; }
    }
    static async Task<byte[]> TlsRead(Stream stream, int length, CancellationToken token) {
        if (length < 0 || length > 16384) throw new IOException("PREFLIGHT_READ_BOUND");
        var bytes = new byte[length]; int at = 0;
        while (at < length) { int count = await stream.ReadAsync(bytes.AsMemory(at, length - at), token); if (count == 0) throw new EndOfStreamException(); at += count; }
        return bytes;
    }
    static async Task<string> TlsLine(Stream stream, CancellationToken token) {
        using (var line = new MemoryStream()) {
            for (int count = 0; count < 8192; count++) { byte[] value = await TlsRead(stream, 1, token); line.WriteByte(value[0]); if (value[0] == 10) return Encoding.ASCII.GetString(line.ToArray()).TrimEnd('\r', '\n'); }
            throw new IOException("PREFLIGHT_LINE_BOUND");
        }
    }
    public Dictionary<string, object> StrictDohPreflight(string name) { return StrictDohPreflightAsync(name).GetAwaiter().GetResult(); }
    async Task<Dictionary<string, object>> StrictDohPreflightAsync(string name) {
        string stage = "client-question";
        try {
            if (name == null || !name.EndsWith(".whole-device.autopilot.test", StringComparison.Ordinal) || name.Length > 253) throw new IOException("PREFLIGHT_NAME");
            using (var question = new MemoryStream()) {
                question.Write(new byte[] { 0x6a, 0x77, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0 });
                foreach (string label in name.Split('.')) { if (!System.Text.RegularExpressions.Regex.IsMatch(label, "^[a-z0-9-]{1,63}$")) throw new IOException("PREFLIGHT_LABEL"); byte[] bytes = Encoding.ASCII.GetBytes(label); question.WriteByte((byte)bytes.Length); question.Write(bytes); }
                question.Write(new byte[] { 0, 0, 16, 0, 1 }); byte[] query = question.ToArray();
                using (var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancel.Token)) using (var client = new TcpClient(AddressFamily.InterNetwork)) {
                    deadline.CancelAfter(8000); stage = "client-connect";
                    await client.ConnectAsync(IPAddress.Loopback, DohPort, deadline.Token);
                    using (var tls = new SslStream(client.GetStream(), false)) {
                        stage = "client-authenticate";
                        // Standard trusted-chain and IP-SAN validation. There is
                        // no callback, custom trust override or TLS downgrade.
                        await tls.AuthenticateAsClientAsync(new SslClientAuthenticationOptions { TargetHost = "1.1.1.1", EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13, ApplicationProtocols = new List<SslApplicationProtocol> { SslApplicationProtocol.Http11 } }, deadline.Token);
                        stage = "client-http-send";
                        byte[] header = Encoding.ASCII.GetBytes("POST /dns-query HTTP/1.1\r\nHost: 1.1.1.1\r\nContent-Type: application/dns-message\r\nContent-Length: " + query.Length + "\r\nConnection: close\r\n\r\n");
                        await tls.WriteAsync(header, deadline.Token); await tls.WriteAsync(query, deadline.Token); await tls.FlushAsync(deadline.Token);
                        stage = "client-http-response";
                        string status = await TlsLine(tls, deadline.Token); if (!status.StartsWith("HTTP/1.1 200 ", StringComparison.Ordinal)) throw new IOException("PREFLIGHT_HTTP_STATUS");
                        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                        for (int index = 0; index < 64; index++) { string line = await TlsLine(tls, deadline.Token); if (line.Length == 0) break; int colon = line.IndexOf(':'); if (colon <= 0 || index == 63) throw new IOException("PREFLIGHT_HTTP_HEADER"); headers[line.Substring(0, colon)] = line.Substring(colon + 1).Trim(); }
                        if (!headers.TryGetValue("Content-Length", out string text) || !Int32.TryParse(text, out int length) || length < 17 || length > 16384 || !headers.TryGetValue("Content-Type", out string content) || content != "application/dns-message") throw new IOException("PREFLIGHT_HTTP_SIZE_OR_TYPE");
                        stage = "client-dns-marker";
                        byte[] answer = await TlsRead(tls, length, deadline.Token), expected = Encoding.ASCII.GetBytes(Marker);
                        if (answer.Length < query.Length + 13 + expected.Length || answer[0] != query[0] || answer[1] != query[1] || (answer[3] & 15) != 0 || answer[6] != 0 || answer[7] != 1 || answer[answer.Length - expected.Length - 1] != expected.Length || !answer.Skip(answer.Length - expected.Length).SequenceEqual(expected) || !DnsHits.Contains(name + "|16|trusted-tls")) throw new IOException("PREFLIGHT_DNS_MARKER");
                        return new Dictionary<string, object> {{"status", "PASS"}, {"transport", "owned-loopback"}, {"targetHost", "1.1.1.1"}, {"strictCertificateValidation", true}, {"validationCallbackInstalled", false}, {"protocol", tls.SslProtocol.ToString()}, {"httpStatus", 200}, {"exactDnsMarker", true}, {"ownedDnsHitObserved", true}, {"systemResolverUsed", false}, {"tunActive", false}};
                    }
                }
            }
        } catch (Exception error) { TlsFailure("client", stage, error); throw new IOException("OWNED_STRICT_TLS_PREFLIGHT_FAILED"); }
    }
    public static bool ContainsEmbeddedDll(string exe, string dll) {
        byte[] hay = File.ReadAllBytes(exe), needle = File.ReadAllBytes(dll);
        for (int i = 0; i <= hay.Length - needle.Length; i++) { if (hay[i] != needle[0] || hay[i + 1] != needle[1]) continue; int j = 2; while (j < needle.Length && hay[i + j] == needle[j]) j++; if (j == needle.Length) return true; }
        return false;
    }
    public static int FreeTcpPort() { var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start(); int port = ((IPEndPoint)listener.LocalEndpoint).Port; listener.Stop(); return port; }
    public static TcpClient OpenNativeTcp(string address, int port) { var ip = IPAddress.Parse(address); var client = new TcpClient(ip.AddressFamily); client.ReceiveTimeout = 7000; client.SendTimeout = 7000; if (!client.ConnectAsync(ip, port).Wait(7000)) { client.Dispose(); throw new IOException("NATIVE_TCP_CONNECT"); } return client; }
    public static string Exchange(TcpClient client, string payload, string marker) { byte[] bytes = Encoding.ASCII.GetBytes(payload + "\n"); client.GetStream().Write(bytes); string reply = Encoding.ASCII.GetString(Line(client.GetStream())); if (reply != marker + "|" + payload + "\n") throw new IOException("NATIVE_TCP_MARKER"); return ((IPEndPoint)client.Client.LocalEndPoint).Address.ToString(); }
    public static string NativeTcp(string address, int port, string payload, string marker) { using (var client = OpenNativeTcp(address, port)) return Exchange(client, payload, marker); }
    public static string NativeUdp(string address, int port, string payload, string marker) {
        var ip = IPAddress.Parse(address); using (var client = new UdpClient(ip.AddressFamily)) { client.Client.ReceiveTimeout = 7000; client.Connect(ip, port); byte[] bytes = Encoding.ASCII.GetBytes(payload); client.Send(bytes); string source = ((IPEndPoint)client.Client.LocalEndPoint).Address.ToString(); IPEndPoint remote = null; byte[] reply = client.Receive(ref remote); if (!remote.Address.Equals(ip) || remote.Port != port || Encoding.ASCII.GetString(reply) != marker + "|" + payload) throw new IOException("NATIVE_UDP_MARKER"); return source; }
    }
    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)] static extern int DnsQuery_W(string name, ushort type, uint options, IntPtr extra, out IntPtr results, IntPtr reserved);
    [DllImport("dnsapi.dll")] static extern void DnsRecordListFree(IntPtr records, int freeType);
    public static string SystemDnsTxt(string name, string expected) {
        if (IntPtr.Size != 8) throw new IOException("X64_DNS_LAYOUT_REQUIRED");
        // No DNS-server pointer is supplied. Windows chooses its configured
        // resolver; bypass its cache/hosts/NetBIOS and treat this as an FQDN.
        IntPtr records = IntPtr.Zero; int status = DnsQuery_W(name, 16, 0x8u | 0x40u | 0x80u | 0x1000u, IntPtr.Zero, out records, IntPtr.Zero);
        try { if (status != 0) throw new IOException("SYSTEM_DNS_STATUS_" + status); int count = 0;
            for (IntPtr record = records; record != IntPtr.Zero; record = Marshal.ReadIntPtr(record)) { if (++count > 32) throw new IOException("SYSTEM_DNS_RECORD_BOUND"); if ((ushort)Marshal.ReadInt16(record, 16) != 16) continue; int strings = Marshal.ReadInt32(record, 32); if (strings != 1) continue; string value = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 40)); if (value == expected) return value; }
            throw new IOException("SYSTEM_DNS_TXT_MARKER");
        } finally { if (records != IntPtr.Zero) DnsRecordListFree(records, 1); }
    }
    public static string SystemDnsTxtBounded(string name, string expected, int milliseconds) {
        if (milliseconds < 1000 || milliseconds > 30000) throw new ArgumentOutOfRangeException(nameof(milliseconds));
        Task<string> work = Task.Run(() => SystemDnsTxt(name, expected));
        if (!work.Wait(milliseconds)) throw new TimeoutException("SYSTEM_DNS_DEADLINE");
        return work.GetAwaiter().GetResult();
    }
    public static TcpClient BeginSocksAttempt(int port, string address, int destinationPort) {
        var client = new TcpClient(AddressFamily.InterNetwork); client.ReceiveTimeout = 5000; client.SendTimeout = 5000; if (!client.ConnectAsync(IPAddress.Loopback, port).Wait(5000)) throw new IOException("SOCKS_ATTEMPT_CONNECT");
        Stream stream = client.GetStream(); stream.Write(new byte[] { 5, 1, 0 }); if (!Read(stream, 2).SequenceEqual(new byte[] { 5, 0 })) throw new IOException("SOCKS_ATTEMPT_AUTH");
        byte[] ip = IPAddress.Parse(address).GetAddressBytes(); byte type = (byte)(ip.Length == 4 ? 1 : 4); stream.Write(new byte[] { 5, 1, 0, type }.Concat(ip).Concat(new byte[] { (byte)(destinationPort >> 8), (byte)destinationPort }).ToArray()); return client;
    }
    static async Task<byte[]> ReadSocksReplyPart(Stream stream, int length, CancellationToken token) {
        var buffer = new byte[length]; int at = 0;
        while (at < length) {
            int count = await stream.ReadAsync(buffer.AsMemory(at, length - at), token);
            if (count == 0) throw new IOException("SOCKS_CONNECT_REPLY_EOF");
            at += count;
        }
        return buffer;
    }
    public static Dictionary<string, object> ReadSocksConnectCompletion(Stream stream, int milliseconds) {
        return ReadSocksConnectCompletionAsync(stream, milliseconds).GetAwaiter().GetResult();
    }
    static async Task<Dictionary<string, object>> ReadSocksConnectCompletionAsync(Stream stream, int milliseconds) {
        if (stream == null || !stream.CanRead || milliseconds < 100 || milliseconds > 10000) throw new ArgumentException("SOCKS_CONNECT_COMPLETION_ARGUMENT");
        using var deadline = new CancellationTokenSource(milliseconds);
        byte[] header = await ReadSocksReplyPart(stream, 4, deadline.Token);
        if (header[0] != 5 || header[1] > 8 || header[2] != 0) throw new IOException("SOCKS_CONNECT_REPLY_HEADER");
        int addressBytes, frameBytes = 4;
        if (header[3] == 1) addressBytes = 4;
        else if (header[3] == 4) addressBytes = 16;
        else if (header[3] == 3) {
            byte[] size = await ReadSocksReplyPart(stream, 1, deadline.Token); frameBytes++;
            addressBytes = size[0]; if (addressBytes == 0) throw new IOException("SOCKS_CONNECT_REPLY_DOMAIN");
        } else throw new IOException("SOCKS_CONNECT_REPLY_ATYP");
        await ReadSocksReplyPart(stream, addressBytes + 2, deadline.Token);
        frameBytes += addressBytes + 2;
        string outcome; int payloadCount = 0;
        try {
            // CONNECT success may be optimistic: only a subsequent payload read
            // can wait for this intentionally unreachable upstream to finish.
            var payload = new byte[1]; payloadCount = await stream.ReadAsync(payload.AsMemory(), deadline.Token);
            outcome = "eof-after-complete-connect-reply";
        } catch (OperationCanceledException) when (deadline.IsCancellationRequested) {
            outcome = "payload-deadline-after-complete-connect-reply";
        } catch (IOException) {
            outcome = "payload-io-failure-after-complete-connect-reply";
        }
        if (payloadCount != 0) throw new InvalidDataException("SOCKS_UNEXPECTED_TARGET_PAYLOAD");
        return new Dictionary<string, object> {{"connectReplyParsed", true}, {"connectReplyBytes", frameBytes}, {"connectReplyCode", (int)header[1]}, {"connectReplyAddressType", (int)header[3]}, {"payloadReadOutcome", outcome}, {"payloadBytesObserved", 0}, {"completionDeadlineMilliseconds", milliseconds}, {"directDialSuccessClaimed", false}};
    }
    public void Dispose() { cancel.Cancel(); echo.Stop(); socks.Stop(); doh.Stop(); foreach (var item in sockets) try { item.Dispose(); } catch { } bool finished; try { finished = Task.WaitAll(tasks.ToArray(), 15000); } catch (AggregateException error) { if (error.InnerExceptions.Any(item => !(item is OperationCanceledException) && !(item is ObjectDisposedException))) throw; finished = true; } cancel.Dispose(); if (!finished) throw new TimeoutException("FIXTURE_TASK_CLEANUP"); }
}

public sealed class WholeDeviceStream : IDisposable {
    readonly TcpClient client;
    readonly CancellationTokenSource cancel = new CancellationTokenSource();
    readonly Task task;
    public string Source { get; private set; }
    public int RoundTrips;
    public long MaximumRoundTripMilliseconds;
    public string Failure;
    public WholeDeviceStream(string address, int port, string marker) {
        client = WholeDeviceFixture.OpenNativeTcp(address, port); Source = ((IPEndPoint)client.Client.LocalEndPoint).Address.ToString();
        task = Task.Run(() => { try { int sequence = 0; while (!cancel.IsCancellationRequested) { var watch = Stopwatch.StartNew(); WholeDeviceFixture.Exchange(client, marker + "|stream|" + sequence++, marker); long duration = watch.ElapsedMilliseconds, before; do { before = Interlocked.Read(ref MaximumRoundTripMilliseconds); if (duration <= before) break; } while (Interlocked.CompareExchange(ref MaximumRoundTripMilliseconds, duration, before) != before); Interlocked.Increment(ref RoundTrips); cancel.Token.WaitHandle.WaitOne(100); } } catch (Exception error) { if (!cancel.IsCancellationRequested) Failure = error.GetType().Name; } });
    }
    public void Dispose() { cancel.Cancel(); client.Dispose(); if (!task.Wait(10000)) throw new TimeoutException("STREAM_TASK_CLEANUP"); cancel.Dispose(); }
}

public sealed class RestrictedOutputCapture {
    public const int MaximumStoredBytes = 262144;
    public readonly string FilePath;
    public readonly Task Completion;
    public long BytesObserved;
    public int BytesStored;
    public string Failure;
    readonly FileStream source;
    internal RestrictedOutputCapture(string path, FileStream input) {
        FilePath = path; source = input;
        var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read, 4096, FileOptions.None);
        Completion = Task.Run(() => {
            try {
                using (source) using (output) {
                    byte[] buffer = new byte[4096]; int count;
                    while ((count = source.Read(buffer, 0, buffer.Length)) > 0) {
                        Interlocked.Add(ref BytesObserved, count);
                        int store = Math.Min(count, MaximumStoredBytes - BytesStored);
                        if (store > 0) { output.Write(buffer, 0, store); output.Flush(); BytesStored += store; }
                        // Continue draining after the storage cap: a noisy child
                        // must neither fill disk nor deadlock on its stdout pipe.
                    }
                }
            } catch (Exception error) { Failure = error.GetType().Name; }
        });
    }
}
public sealed class RestrictedLaunchRecord {
    public int Pid;
    public DateTime Started;
    public string Executable;
    public string Stage;
    public int? ExitCode;
    public Process Process;
    public RestrictedOutputCapture Stdout;
    public RestrictedOutputCapture Stderr;
    public bool SuspendedIdentityRecorded;
    public bool ExplicitHandleList;
    public bool FailureTerminationVerified;
    public string FailureCode;
    public Dictionary<string, object> DesktopProof;
    public Dictionary<string, object> SuspendedTokenProof;
    public Dictionary<string, object> DefaultDaclCorrection;
    public string CommandKind;
    public readonly List<Dictionary<string, object>> DebugEvents = new List<Dictionary<string, object>>();
    public string DebugOutcome;
    public bool DebugExitObserved;
    public bool DebugForcedTermination;
    public bool DebugCleanupVerified;
}
public static class RestrictedBackend {
    [StructLayout(LayoutKind.Sequential)] struct SidAndAttributes { public IntPtr Sid; public uint Attributes; }
    [StructLayout(LayoutKind.Sequential)] struct PrivilegeLuid { public uint Low; public int High; }
    [StructLayout(LayoutKind.Sequential)] struct SinglePrivilegeState { public uint Count; public PrivilegeLuid Luid; public uint Attributes; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct Startup { public int cb; public string reserved, desktop, title; public int x, y, xSize, ySize, xChars, yChars, fill, flags; public short show, cbReserved; public IntPtr reserved2, input, output, error; }
    [StructLayout(LayoutKind.Sequential)] struct StartupEx { public Startup Startup; public IntPtr Attributes; }
    [StructLayout(LayoutKind.Sequential)] struct SecurityAttributes { public int Length; public IntPtr Descriptor; [MarshalAs(UnmanagedType.Bool)] public bool Inherit; }
    [StructLayout(LayoutKind.Sequential)] struct ProcessInformation { public IntPtr process, thread; public int pid, tid; }
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool CreateRestrictedToken(IntPtr existing, uint flags, uint disabledCount, [In] SidAndAttributes[] disabled, uint deletedCount, IntPtr deleted, uint restrictedCount, IntPtr restricted, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool SetTokenInformation(IntPtr token, int informationClass, IntPtr information, int size);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CreateProcessAsUserW(IntPtr token, string application, StringBuilder command, IntPtr processSecurity, IntPtr threadSecurity, bool inherit, uint flags, IntPtr environment, string directory, ref StartupEx startup, out ProcessInformation result);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr token, int kind, IntPtr information, int size, out int required);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValueW(string system, string name, out PrivilegeLuid luid);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref SinglePrivilegeState state, uint previousBytes, out SinglePrivilegeState previous, out uint required);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CreatePipe(out IntPtr read, out IntPtr write, ref SecurityAttributes security, uint size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetHandleInformation(IntPtr handle, uint mask, uint flags);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateFileW(string name, uint access, uint share, ref SecurityAttributes security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool InitializeProcThreadAttributeList(IntPtr attributes, int count, int flags, ref IntPtr size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool UpdateProcThreadAttribute(IntPtr attributes, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returned);
    [DllImport("kernel32.dll")] static extern void DeleteProcThreadAttributeList(IntPtr attributes);
    [DllImport("kernel32.dll", SetLastError = true)] static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessTimes(IntPtr process, out long created, out long exited, out long kernel, out long user);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetExitCodeProcess(IntPtr process, out uint code);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateProcess(IntPtr process, uint code);
    [DllImport("kernel32.dll", SetLastError = true)] static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool WaitForDebugEventEx(IntPtr debugEvent, uint milliseconds);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool ContinueDebugEvent(uint pid, uint tid, uint status);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool DebugActiveProcessStop(uint pid);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern uint GetFinalPathNameByHandleW(IntPtr handle, StringBuilder path, uint capacity, uint flags);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool ConvertStringSecurityDescriptorToSecurityDescriptorW(string text, uint revision, out IntPtr descriptor, out uint bytes);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetSecurityDescriptorDacl(IntPtr descriptor, [MarshalAs(UnmanagedType.Bool)] out bool present, out IntPtr dacl, [MarshalAs(UnmanagedType.Bool)] out bool defaulted);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr value);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowStationW(string name, uint flags, uint access, ref SecurityAttributes security);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateDesktopExW(string name, IntPtr device, IntPtr mode, uint flags, uint access, ref SecurityAttributes security, uint heapKilobytes, IntPtr reserved);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr GetProcessWindowStation();
    [DllImport("user32.dll", SetLastError = true)] static extern bool SetProcessWindowStation(IntPtr station);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr GetThreadDesktop(uint thread);
    [DllImport("user32.dll", SetLastError = true)] static extern bool SetThreadDesktop(IntPtr desktop);
    [DllImport("user32.dll", SetLastError = true)] static extern bool CloseWindowStation(IntPtr station);
    [DllImport("user32.dll", SetLastError = true)] static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool GetUserObjectInformationW(IntPtr handle, int index, IntPtr information, uint length, out uint needed);
    [DllImport("user32.dll", SetLastError = true)] static extern bool GetUserObjectSecurity(IntPtr handle, ref uint information, [Out] byte[] descriptor, uint length, out uint needed);
    static readonly ConcurrentDictionary<int, RestrictedLaunchRecord> launches = new ConcurrentDictionary<int, RestrictedLaunchRecord>();
    public static RestrictedLaunchRecord LastFailedLaunch { get; private set; }
    public static RestrictedLaunchRecord Launch(int pid) { if (!launches.TryGetValue(pid, out RestrictedLaunchRecord value)) throw new IOException("OWNED_LAUNCH_RECORD_MISSING"); return value; }
    sealed class OwnedDesktopState {
        public IntPtr Station, Desktop;
        public string StationName, DesktopName;
        public bool ParentStationRestored, ParentThreadRestored, Closed;
        public readonly Dictionary<string, object> Proof = new Dictionary<string, object>();
    }
    static readonly object desktopLock = new object();
    static OwnedDesktopState ownedDesktop;
    const uint StationAccess = 0x000f037f, DesktopAccess = 0x000f01ff;
    static bool SameLuid(PrivilegeLuid first, PrivilegeLuid second) { return first.Low == second.Low && first.High == second.High; }
    static uint PrivilegeAttributes(IntPtr token, PrivilegeLuid target, out bool assigned) {
        int required; GetTokenInformation(token, 3, IntPtr.Zero, 0, out required);
        if (required < 4 || required > 65536) throw new IOException("OWNED_DESKTOP_PRIVILEGE_QUERY_BOUND");
        IntPtr values = Marshal.AllocHGlobal(required);
        try {
            if (!GetTokenInformation(token, 3, values, required, out required)) throw new IOException("OWNED_DESKTOP_PRIVILEGE_QUERY_" + Marshal.GetLastWin32Error());
            int count = Marshal.ReadInt32(values);
            if (count < 0 || count > 4096 || 4 + count * 12 > required) throw new IOException("OWNED_DESKTOP_PRIVILEGE_QUERY_LAYOUT");
            for (int index = 0; index < count; index++) {
                IntPtr item = IntPtr.Add(values, 4 + index * 12);
                var luid = new PrivilegeLuid { Low = unchecked((uint)Marshal.ReadInt32(item)), High = Marshal.ReadInt32(item, 4) };
                if (SameLuid(luid, target)) { assigned = true; return unchecked((uint)Marshal.ReadInt32(item, 8)); }
            }
            assigned = false; return 0;
        } finally { Marshal.FreeHGlobal(values); }
    }
    static Dictionary<string, object> DefaultDaclObservation(IntPtr token) {
        int required; GetTokenInformation(token, 6, IntPtr.Zero, 0, out required);
        if (required < IntPtr.Size || required > 65536) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_BOUND");
        IntPtr bytes = Marshal.AllocHGlobal(required);
        var result = new Dictionary<string, object> {{"currentUserAllow", false}, {"systemAllow", false}, {"administratorsAllow", false}, {"nullDacl", false}, {"denyPresence", false}};
        try {
            if (!GetTokenInformation(token, 6, bytes, required, out required)) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_QUERY_" + Marshal.GetLastWin32Error());
            IntPtr acl = Marshal.ReadIntPtr(bytes);
            if (acl == IntPtr.Zero) { result["nullDacl"] = true; return result; }
            long offset = acl.ToInt64() - bytes.ToInt64();
            if (offset < IntPtr.Size || offset + 8 > required) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_LAYOUT");
            int size = (ushort)Marshal.ReadInt16(acl, 2), count = (ushort)Marshal.ReadInt16(acl, 4), at = 8;
            if (size < 8 || offset + size > required || count > 4096) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_ACL_BOUND");
            string current = UserSid(token);
            for (int index = 0; index < count; index++) {
                if (at + 4 > size) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_ACE_BOUND");
                byte type = Marshal.ReadByte(acl, at), flags = Marshal.ReadByte(acl, at + 1); int length = (ushort)Marshal.ReadInt16(acl, at + 2);
                if (length < 4 || at + length > size) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_ACE_LAYOUT");
                if (type == 1 || type == 6) result["denyPresence"] = true;
                if (type == 0) {
                    if (length < 16) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_ALLOW_LAYOUT");
                    uint mask = unchecked((uint)Marshal.ReadInt32(acl, at + 4)); var sid = new SecurityIdentifier(IntPtr.Add(acl, at + 8));
                    if (sid.BinaryLength != length - 8) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_SID_BOUND");
                    if (mask != 0 && (flags & 8) == 0) {
                        if (sid.Value == current) result["currentUserAllow"] = true;
                        if (sid.Value == "S-1-5-18") result["systemAllow"] = true;
                        if (sid.Value == "S-1-5-32-544") result["administratorsAllow"] = true;
                    }
                }
                at += length;
            }
            if (at > size) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_TRAILING");
            // Presence observations only, not an effective-access calculation.
            // No DACL content, SID list or security mutation is exposed.
            return result;
        } finally { Marshal.FreeHGlobal(bytes); }
    }
    static byte[] DefaultDaclBytes(IntPtr token) {
        int required; GetTokenInformation(token, 6, IntPtr.Zero, 0, out required);
        if (required < IntPtr.Size || required > 65536) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_READ_BOUND");
        IntPtr buffer = Marshal.AllocHGlobal(required);
        try {
            if (!GetTokenInformation(token, 6, buffer, required, out required)) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_READ_" + Marshal.GetLastWin32Error());
            IntPtr acl = Marshal.ReadIntPtr(buffer); if (acl == IntPtr.Zero) return null;
            long offset = acl.ToInt64() - buffer.ToInt64();
            if (offset < IntPtr.Size || offset + 8 > required) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_READ_LAYOUT");
            int size = (ushort)Marshal.ReadInt16(acl, 2);
            if (size < 8 || offset + size > required) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_READ_SIZE");
            var bytes = new byte[size]; Marshal.Copy(acl, bytes, 0, size); return bytes;
        } finally { Marshal.FreeHGlobal(buffer); }
    }
    static string DefaultDaclFingerprint(IntPtr token) {
        byte[] bytes = DefaultDaclBytes(token);
        return Digest(bytes == null ? new byte[] { 0 } : new byte[] { 1 }.Concat(bytes).ToArray());
    }
    static Dictionary<string, object> CorrectOwnedRestrictedDefaultDacl(IntPtr restricted, IntPtr caller) {
        if (restricted == IntPtr.Zero || caller == IntPtr.Zero || restricted == caller) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_TARGET");
        string sid = UserSid(restricted);
        if (!String.Equals(sid, UserSid(caller), StringComparison.Ordinal)) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_USER_MISMATCH");
        string callerBefore = DefaultDaclFingerprint(caller);
        var before = DefaultDaclObservation(restricted);
        var principals = new HashSet<string>(new[] { sid, "S-1-5-18" }, StringComparer.Ordinal);
        string sddl = "D:P" + String.Concat(principals.Select(item => "(A;;GA;;;" + item + ")"));
        IntPtr descriptor = IntPtr.Zero, information = IntPtr.Zero;
        try {
            // Only the just-created restricted token's default for FUTURE
            // objects changes. No caller token, process DACL, existing object,
            // group, privilege or account policy is adjusted here.
            if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, out descriptor, out uint bytes)) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_BUILD_" + Marshal.GetLastWin32Error());
            if (!GetSecurityDescriptorDacl(descriptor, out bool present, out IntPtr acl, out bool defaulted) || !present || acl == IntPtr.Zero || defaulted) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_EXTRACT_" + Marshal.GetLastWin32Error());
            information = Marshal.AllocHGlobal(IntPtr.Size); Marshal.WriteIntPtr(information, acl);
            if (!SetTokenInformation(restricted, 6, information, IntPtr.Size)) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_SET_" + Marshal.GetLastWin32Error());
            byte[] observed = DefaultDaclBytes(restricted);
            if (observed == null) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_READBACK_NULL");
            var carrier = new byte[20 + observed.Length]; Buffer.BlockCopy(observed, 0, carrier, 20, observed.Length);
            VerifyAcl(carrier, 20, principals, 0x10000000, 0);
            var after = DefaultDaclObservation(restricted);
            if (!(bool)after["currentUserAllow"] || !(bool)after["systemAllow"] || (bool)after["administratorsAllow"] || (bool)after["nullDacl"] || (bool)after["denyPresence"]) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_READBACK_POLICY");
            if (!String.Equals(callerBefore, DefaultDaclFingerprint(caller), StringComparison.Ordinal)) throw new IOException("OWNED_TOKEN_DEFAULT_DACL_CALLER_CHANGED");
            return new Dictionary<string, object> {{"scope", "new-restricted-token-default-only"}, {"before", before}, {"after", after}, {"exactCurrentUserSystemAllowOnlyReadback", true}, {"callerDefaultDaclUnchanged", true}, {"existingObjectOrProcessDaclChanged", false}, {"tokenGroupsOrPrivilegesChanged", false}, {"runtimeCauseEstablished", false}};
        } finally { if (information != IntPtr.Zero) Marshal.FreeHGlobal(information); if (descriptor != IntPtr.Zero) LocalFree(descriptor); }
    }
    sealed class ScopedSecurityPrivilege : IDisposable {
        readonly IntPtr token;
        readonly Dictionary<string, object> proof;
        PrivilegeLuid luid;
        SinglePrivilegeState previous;
        uint originalAttributes;
        bool baselineKnown, previousValid, adjustmentAttempted, disposed;
        public ScopedSecurityPrivilege(IntPtr token, Dictionary<string, object> proof) {
            this.token = token; this.proof = proof;
            proof["securityPrivilegeEnabledForOwnedCreation"] = false; proof["securityPrivilegeRestored"] = false;
            try {
                // Lookup/enable only an existing privilege on this already-admin
                // hosted parent token. No account policy, new grant, impersonation
                // or child-token adjustment is performed.
                if (!LookupPrivilegeValueW(null, "SeSecurityPrivilege", out luid)) throw new IOException("OWNED_DESKTOP_PRIVILEGE_LOOKUP_" + Marshal.GetLastWin32Error());
                originalAttributes = PrivilegeAttributes(token, luid, out bool assigned);
                if (!assigned) throw new IOException("OWNED_DESKTOP_PRIVILEGE_NOT_ASSIGNED");
                baselineKnown = true;
                var requested = new SinglePrivilegeState { Count = 1, Luid = luid, Attributes = 2 };
                adjustmentAttempted = true;
                bool adjusted = AdjustTokenPrivileges(token, false, ref requested, (uint)Marshal.SizeOf<SinglePrivilegeState>(), out previous, out uint bytes);
                int code = Marshal.GetLastWin32Error();
                previousValid = previous.Count == 0 || (previous.Count == 1 && SameLuid(previous.Luid, luid));
                if (!adjusted || code != 0) throw new IOException("OWNED_DESKTOP_PRIVILEGE_ENABLE_" + code);
                if (!previousValid || bytes > Marshal.SizeOf<SinglePrivilegeState>() || (previous.Count == 1 && previous.Attributes != originalAttributes)) throw new IOException("OWNED_DESKTOP_PRIVILEGE_PREVIOUS_STATE");
                uint current = PrivilegeAttributes(token, luid, out assigned);
                if (!assigned || (current & 2) == 0) throw new IOException("OWNED_DESKTOP_PRIVILEGE_ENABLE_UNVERIFIED");
                proof["securityPrivilegeEnabledForOwnedCreation"] = true;
            } catch { Dispose(); throw; }
        }
        public void Dispose() {
            if (disposed) return;
            disposed = true;
            if (adjustmentAttempted && baselineKnown) {
                // The exact prior state returned by AdjustTokenPrivileges is
                // passed back unchanged, including an already-enabled baseline.
                var restore = previousValid && previous.Count == 1 ? previous : new SinglePrivilegeState { Count = 1, Luid = luid, Attributes = originalAttributes };
                bool restored = AdjustTokenPrivileges(token, false, ref restore, (uint)Marshal.SizeOf<SinglePrivilegeState>(), out SinglePrivilegeState ignored, out uint bytes);
                int code = Marshal.GetLastWin32Error();
                if (!restored || code != 0) throw new IOException("OWNED_DESKTOP_PRIVILEGE_RESTORE_" + code);
            }
            if (baselineKnown) {
                uint current = PrivilegeAttributes(token, luid, out bool assigned);
                if (!assigned || current != originalAttributes) throw new IOException("OWNED_DESKTOP_PRIVILEGE_RESTORE_UNVERIFIED");
            }
            proof["securityPrivilegeRestored"] = true;
        }
    }
    static string Digest(byte[] bytes) { using (var sha = System.Security.Cryptography.SHA256.Create()) return String.Concat(sha.ComputeHash(bytes).Select(item => item.ToString("x2"))); }
    static string UserSid(IntPtr token) {
        int size; GetTokenInformation(token, 1, IntPtr.Zero, 0, out size);
        if (size < 8 || size > 65536) throw new IOException("OWNED_DESKTOP_USER_BOUND");
        IntPtr bytes = Marshal.AllocHGlobal(size);
        try { if (!GetTokenInformation(token, 1, bytes, size, out size)) throw new IOException("OWNED_DESKTOP_USER_QUERY_" + Marshal.GetLastWin32Error()); return new SecurityIdentifier(Marshal.ReadIntPtr(bytes)).Value; }
        finally { Marshal.FreeHGlobal(bytes); }
    }
    static IntPtr ObjectDescriptor(string sid, uint access) {
        var principals = new HashSet<string>(new[] { sid, "S-1-5-18", "S-1-5-32-544" }, StringComparer.Ordinal);
        string descriptor = "D:P" + String.Concat(principals.Select(item => "(A;;0x" + access.ToString("x8") + ";;;" + item + ")")) + "S:P(ML;;NW;;;ME)";
        if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(descriptor, 1, out IntPtr value, out uint bytes)) throw new IOException("OWNED_DESKTOP_SD_CREATE_" + Marshal.GetLastWin32Error());
        return value;
    }
    static string ObjectName(IntPtr handle) {
        IntPtr bytes = Marshal.AllocHGlobal(512);
        try { if (!GetUserObjectInformationW(handle, 2, bytes, 512, out uint needed) || needed < 2 || needed > 512) throw new IOException("OWNED_DESKTOP_NAME_QUERY_" + Marshal.GetLastWin32Error()); return Marshal.PtrToStringUni(bytes); }
        finally { Marshal.FreeHGlobal(bytes); }
    }
    static void VerifyAcl(byte[] descriptor, int offset, HashSet<string> principals, uint mask, byte type) {
        if (offset < 20 || offset + 8 > descriptor.Length) throw new IOException("OWNED_DESKTOP_ACL_HEADER");
        int size = BitConverter.ToUInt16(descriptor, offset + 2), count = BitConverter.ToUInt16(descriptor, offset + 4), at = offset + 8;
        if (size < 8 || offset + size > descriptor.Length || count != principals.Count) throw new IOException("OWNED_DESKTOP_ACL_BOUND");
        var observed = new HashSet<string>(StringComparer.Ordinal);
        for (int index = 0; index < count; index++) {
            if (at + 16 > offset + size) throw new IOException("OWNED_DESKTOP_ACE_BOUND");
            int aceBytes = BitConverter.ToUInt16(descriptor, at + 2);
            if (aceBytes < 16 || at + aceBytes > offset + size || descriptor[at] != type || descriptor[at + 1] != 0 || BitConverter.ToUInt32(descriptor, at + 4) != mask) throw new IOException("OWNED_DESKTOP_ACE_POLICY");
            var sid = new SecurityIdentifier(descriptor, at + 8);
            if (sid.BinaryLength != aceBytes - 8 || !principals.Contains(sid.Value) || !observed.Add(sid.Value)) throw new IOException("OWNED_DESKTOP_ACE_PRINCIPAL");
            at += aceBytes;
        }
        if (at != offset + size || !observed.SetEquals(principals)) throw new IOException("OWNED_DESKTOP_ACL_TRAILING");
    }
    static Dictionary<string, object> VerifyObject(IntPtr handle, string expectedName, string sid, uint mask, bool station) {
        if (!String.Equals(ObjectName(handle), expectedName, StringComparison.Ordinal)) throw new IOException("OWNED_DESKTOP_IDENTITY");
        // LABEL_SECURITY_INFORMATION explicitly requests the Medium mandatory
        // label; audit SACL contents or existing-object descriptors are never read.
        uint information = 0x14, needed; GetUserObjectSecurity(handle, ref information, null, 0, out needed);
        if (needed < 20 || needed > 65536) throw new IOException("OWNED_DESKTOP_SECURITY_BOUND_" + Marshal.GetLastWin32Error());
        var bytes = new byte[needed];
        if (!GetUserObjectSecurity(handle, ref information, bytes, (uint)bytes.Length, out needed) || needed > bytes.Length) throw new IOException("OWNED_DESKTOP_SECURITY_QUERY_" + Marshal.GetLastWin32Error());
        ushort control = BitConverter.ToUInt16(bytes, 2);
        if ((control & 0x8014) != 0x8014) throw new IOException("OWNED_DESKTOP_SECURITY_PRESENT");
        int dacl = BitConverter.ToInt32(bytes, 16), label = BitConverter.ToInt32(bytes, 12);
        VerifyAcl(bytes, dacl, new HashSet<string>(new[] { sid, "S-1-5-18", "S-1-5-32-544" }, StringComparer.Ordinal), mask, 0);
        VerifyAcl(bytes, label, new HashSet<string>(new[] { "S-1-16-8192" }, StringComparer.Ordinal), 1, 0x11);
        bool noninteractive = true;
        if (station) {
            IntPtr flags = Marshal.AllocHGlobal(12);
            try { if (!GetUserObjectInformationW(handle, 1, flags, 12, out needed) || needed != 12) throw new IOException("OWNED_STATION_FLAGS_QUERY_" + Marshal.GetLastWin32Error()); noninteractive = (Marshal.ReadInt32(flags, 8) & 1) == 0; }
            finally { Marshal.FreeHGlobal(flags); }
            if (!noninteractive) throw new IOException("OWNED_STATION_INTERACTIVE");
        }
        return new Dictionary<string, object> { {"name", expectedName}, {"identityVerified", true}, {"allowOnlyCurrentUserSystemAdministrators", true}, {"daclSha256", Digest(bytes.Skip(dacl).Take(BitConverter.ToUInt16(bytes, dacl + 2)).ToArray())}, {"labelSha256", Digest(bytes.Skip(label).Take(BitConverter.ToUInt16(bytes, label + 2)).ToArray())}, {"mandatoryIntegrityRid", 8192}, {"noWriteUp", true}, {"daclProtected", (control & 0x1000) != 0}, {"noninteractive", noninteractive}, {"existingObjectsReadOrModified", false} };
    }
    public static Dictionary<string, object> OwnedDesktopProof() {
        lock (desktopLock) { return ownedDesktop == null ? new Dictionary<string, object> {{"state", "not-created"}} : new Dictionary<string, object>(ownedDesktop.Proof); }
    }
    static string EnsureOwnedDesktop(IntPtr token) {
        lock (desktopLock) {
            if (ownedDesktop != null) {
                if (ownedDesktop.Closed || ownedDesktop.Station == IntPtr.Zero || ownedDesktop.Desktop == IntPtr.Zero || !ownedDesktop.ParentStationRestored || !ownedDesktop.ParentThreadRestored || !ownedDesktop.Proof.ContainsKey("desktop")) throw new IOException("OWNED_DESKTOP_NOT_READY");
                return ownedDesktop.StationName + "\\" + ownedDesktop.DesktopName;
            }
            string sid = UserSid(token), nonce = Guid.NewGuid().ToString("N");
            var state = new OwnedDesktopState { StationName = "APfixture" + nonce, DesktopName = "APdesktop" + nonce };
            ownedDesktop = state;
            state.Proof["state"] = "creating"; state.Proof["currentUserSidSha256"] = Digest(Encoding.UTF8.GetBytes(sid));
            IntPtr parentStation = GetProcessWindowStation(), parentThread = GetThreadDesktop(GetCurrentThreadId()), stationSd = IntPtr.Zero, desktopSd = IntPtr.Zero;
            if (parentStation == IntPtr.Zero || parentThread == IntPtr.Zero) throw new IOException("OWNED_DESKTOP_PARENT_QUERY_" + Marshal.GetLastWin32Error());
            using (var privilege = new ScopedSecurityPrivilege(token, state.Proof)) {
              try {
                stationSd = ObjectDescriptor(sid, StationAccess); desktopSd = ObjectDescriptor(sid, DesktopAccess);
                var security = new SecurityAttributes { Length = Marshal.SizeOf<SecurityAttributes>(), Descriptor = stationSd, Inherit = false };
                // CWF_CREATE_ONLY refuses a pre-existing name; never edit WinSta0
                // or another process's/default station or desktop security.
                state.Station = CreateWindowStationW(state.StationName, 1, StationAccess, ref security);
                if (state.Station == IntPtr.Zero) throw new IOException("OWNED_STATION_CREATE_" + Marshal.GetLastWin32Error());
                state.Proof["station"] = VerifyObject(state.Station, state.StationName, sid, StationAccess, true);
                if (GetProcessWindowStation() != state.Station && !SetProcessWindowStation(state.Station)) throw new IOException("OWNED_STATION_SELECT_" + Marshal.GetLastWin32Error());
                security.Descriptor = desktopSd;
                state.Desktop = CreateDesktopExW(state.DesktopName, IntPtr.Zero, IntPtr.Zero, 0, DesktopAccess, ref security, 512, IntPtr.Zero);
                if (state.Desktop == IntPtr.Zero) throw new IOException("OWNED_DESKTOP_CREATE_" + Marshal.GetLastWin32Error());
                state.Proof["desktop"] = VerifyObject(state.Desktop, state.DesktopName, sid, DesktopAccess, false);
              } finally {
                try {
                    if (GetProcessWindowStation() != parentStation && !SetProcessWindowStation(parentStation)) throw new IOException("OWNED_STATION_PARENT_RESTORE_" + Marshal.GetLastWin32Error());
                    state.ParentStationRestored = GetProcessWindowStation() == parentStation;
                    if (GetThreadDesktop(GetCurrentThreadId()) != parentThread && !SetThreadDesktop(parentThread)) throw new IOException("OWNED_DESKTOP_PARENT_RESTORE_" + Marshal.GetLastWin32Error());
                    state.ParentThreadRestored = GetThreadDesktop(GetCurrentThreadId()) == parentThread;
                    if (!state.ParentStationRestored || !state.ParentThreadRestored) throw new IOException("OWNED_DESKTOP_PARENT_RESTORE_UNVERIFIED");
                } finally {
                    state.Proof["parentStationRestored"] = state.ParentStationRestored; state.Proof["parentThreadRestored"] = state.ParentThreadRestored;
                    if (stationSd != IntPtr.Zero) LocalFree(stationSd); if (desktopSd != IntPtr.Zero) LocalFree(desktopSd);
                }
              }
            }
            state.Proof["state"] = "ready"; state.Proof["ownedHandlesInherited"] = false; state.Proof["existingAclOrLabelModified"] = false;
            return state.StationName + "\\" + state.DesktopName;
        }
    }
    public static Dictionary<string, object> CloseOwnedDesktop() {
        lock (desktopLock) {
            if (ownedDesktop == null) return new Dictionary<string, object> {{"state", "not-created"}, {"closed", true}};
            if (ownedDesktop.Closed) return new Dictionary<string, object>(ownedDesktop.Proof);
            foreach (RestrictedLaunchRecord record in launches.Values) if (record.Process != null ? !record.Process.HasExited : !record.FailureTerminationVerified) throw new IOException("OWNED_DESKTOP_CHILDREN_STILL_ACTIVE");
            if ((ownedDesktop.Station != IntPtr.Zero || ownedDesktop.Desktop != IntPtr.Zero) && (!ownedDesktop.ParentStationRestored || !ownedDesktop.ParentThreadRestored)) throw new IOException("OWNED_DESKTOP_PARENT_RESTORE_PENDING");
            if (ownedDesktop.Desktop != IntPtr.Zero) { if (!CloseDesktop(ownedDesktop.Desktop)) throw new IOException("OWNED_DESKTOP_CLOSE_" + Marshal.GetLastWin32Error()); ownedDesktop.Desktop = IntPtr.Zero; }
            if (ownedDesktop.Station != IntPtr.Zero) { if (!CloseWindowStation(ownedDesktop.Station)) throw new IOException("OWNED_STATION_CLOSE_" + Marshal.GetLastWin32Error()); ownedDesktop.Station = IntPtr.Zero; }
            ownedDesktop.Closed = true; ownedDesktop.Proof["state"] = "closed"; ownedDesktop.Proof["closed"] = true; ownedDesktop.Proof["allTrackedChildrenExitedBeforeClose"] = true;
            return new Dictionary<string, object>(ownedDesktop.Proof);
        }
    }
    static IntPtr Sid(string text) { var sid = new SecurityIdentifier(text); byte[] bytes = new byte[sid.BinaryLength]; sid.GetBinaryForm(bytes, 0); IntPtr result = Marshal.AllocHGlobal(bytes.Length); Marshal.Copy(bytes, 0, result, bytes.Length); return result; }
    static string OutputPath(string path, string directory, string name) {
        string expected = Path.Combine(Path.GetFullPath(directory), name);
        if (path == null) path = expected;
        if (!String.Equals(Path.GetFullPath(path), expected, StringComparison.OrdinalIgnoreCase) || File.Exists(path)) throw new IOException("OWNED_OUTPUT_PATH");
        for (var cursor = new DirectoryInfo(directory); cursor != null; cursor = cursor.Parent) if ((cursor.Attributes & FileAttributes.ReparsePoint) != 0) throw new IOException("OWNED_OUTPUT_REPARSE");
        return expected;
    }
    static RestrictedOutputCapture Capture(string path, ref IntPtr write) {
        var security = new SecurityAttributes { Length = Marshal.SizeOf<SecurityAttributes>(), Inherit = true };
        IntPtr read;
        if (!CreatePipe(out read, out write, ref security, 0)) throw new IOException("OWNED_OUTPUT_PIPE_" + Marshal.GetLastWin32Error());
        var safeRead = new Microsoft.Win32.SafeHandles.SafeFileHandle(read, true);
        try {
            if (!SetHandleInformation(read, 1, 0)) throw new IOException("OWNED_OUTPUT_READ_INHERIT_" + Marshal.GetLastWin32Error());
            return new RestrictedOutputCapture(path, new FileStream(safeRead, FileAccess.Read, 4096, false));
        } catch { safeRead.Dispose(); throw; }
    }
    static string DebugModuleName(IntPtr file) {
        if (file == IntPtr.Zero || file == new IntPtr(-1)) return null;
        var path = new StringBuilder(1024); uint length = GetFinalPathNameByHandleW(file, path, (uint)path.Capacity, 0);
        if (length == 0 || length >= path.Capacity) return null;
        string name = Path.GetFileName(path.ToString());
        return System.Text.RegularExpressions.Regex.IsMatch(name, "^[A-Za-z0-9_.-]{1,128}$") ? name : null;
    }
    static void TraceOwnedVersionStartup(RestrictedLaunchRecord record, IntPtr process, uint creatingThread) {
        if (IntPtr.Size != 8 || GetCurrentThreadId() != creatingThread) throw new IOException("OWNED_DEBUG_THREAD_OR_LAYOUT");
        if (!GetProcessTimes(process, out long created, out long exited, out long kernel, out long user) || DateTime.FromFileTimeUtc(created) != record.Started) throw new IOException("OWNED_DEBUG_BIRTH_IDENTITY");
        // x64 DEBUG_EVENT: three DWORDs, alignment padding, then a160-byte
        // union. No target memory, stacks, exception arguments or debug-string
        // payloads are read; loaded image handles yield only safe basenames.
        IntPtr data = Marshal.AllocHGlobal(176); var watch = Stopwatch.StartNew();
        bool initialBreakpointHandled = false, pending = false; uint pendingPid = 0, pendingTid = 0, pendingStatus = 0x10002;
        int totalEvents = 0;
        try {
            while (watch.ElapsedMilliseconds < 10000 && totalEvents < 256) {
                if (!record.DebugForcedTermination && (watch.ElapsedMilliseconds >= 8000 || record.DebugEvents.Count >= 128)) {
                    record.DebugOutcome = record.DebugEvents.Count >= 128 ? "event-cap" : "deadline";
                    if (!TerminateProcess(process, 0xff02) && WaitForSingleObject(process, 0) != 0) throw new IOException("OWNED_DEBUG_DEADLINE_TERMINATE_" + Marshal.GetLastWin32Error());
                    record.DebugForcedTermination = true;
                }
                if (!WaitForDebugEventEx(data, 100)) {
                    int code = Marshal.GetLastWin32Error();
                    if (code == 0 || code == 121 || code == 258) continue;
                    throw new IOException("OWNED_DEBUG_WAIT_" + code);
                }
                totalEvents++;
                uint type = unchecked((uint)Marshal.ReadInt32(data)), pid = unchecked((uint)Marshal.ReadInt32(data, 4)), tid = unchecked((uint)Marshal.ReadInt32(data, 8));
                if (pid != record.Pid || GetCurrentThreadId() != creatingThread) throw new IOException("OWNED_DEBUG_EVENT_IDENTITY");
                pending = true; pendingPid = pid; pendingTid = tid; pendingStatus = 0x10002;
                var item = new Dictionary<string, object> {{"event", type}, {"elapsedMs", watch.ElapsedMilliseconds}, {"ownPidVerified", true}};
                IntPtr imageFile = IntPtr.Zero; bool exiting = false;
                try {
                    if (type == 3 || type == 6) {
                        imageFile = Marshal.ReadIntPtr(data, 16); item["kind"] = type == 3 ? "create-process" : "load-dll";
                        item["moduleBasename"] = DebugModuleName(imageFile);
                    } else if (type == 1) {
                        uint code = unchecked((uint)Marshal.ReadInt32(data, 16)); bool firstChance = Marshal.ReadInt32(data, 168) != 0;
                        bool initial = !initialBreakpointHandled && firstChance && code == 0x80000003;
                        if (initial) initialBreakpointHandled = true; else pendingStatus = 0x80010001;
                        item["kind"] = "exception"; item["code"] = "0x" + code.ToString("X8"); item["firstChance"] = firstChance;
                        item["handledInitialBreakpointOnly"] = initial; item["applicationExceptionPassedNotHandled"] = !initial;
                    } else if (type == 5) {
                        uint code = unchecked((uint)Marshal.ReadInt32(data, 16)); item["kind"] = "exit-process"; item["code"] = "0x" + code.ToString("X8");
                        record.ExitCode = unchecked((int)code); exiting = true;
                    } else if (type == 8) {
                        item["kind"] = "debug-string-ignored"; item["payloadRead"] = false;
                    } else if (type == 9) {
                        item["kind"] = "rip"; item["errorCode"] = unchecked((uint)Marshal.ReadInt32(data, 16)); item["errorType"] = unchecked((uint)Marshal.ReadInt32(data, 20));
                    } else if (type == 2 || type == 4 || type == 7) item["kind"] = type == 2 ? "create-thread" : type == 4 ? "exit-thread" : "unload-dll";
                    else throw new IOException("OWNED_DEBUG_EVENT_KIND");
                } finally { if (imageFile != IntPtr.Zero && imageFile != new IntPtr(-1)) CloseHandle(imageFile); }
                if (record.DebugEvents.Count < 128) record.DebugEvents.Add(item);
                if (!ContinueDebugEvent(pid, tid, pendingStatus)) throw new IOException("OWNED_DEBUG_CONTINUE_" + Marshal.GetLastWin32Error());
                pending = false;
                // Do not detach at the initial breakpoint: Windows reports it
                // before DLL initialization. Continue through own exit/deadline.
                if (exiting) { record.DebugExitObserved = true; record.DebugCleanupVerified = true; record.DebugOutcome = record.DebugOutcome ?? "own-exit"; break; }
            }
            if (!record.DebugExitObserved) record.DebugOutcome = record.DebugOutcome ?? "deadline";
        } finally {
            if (!record.DebugExitObserved) {
                if (pending && pendingPid == record.Pid) ContinueDebugEvent(pendingPid, pendingTid, pendingStatus);
                bool terminated = TerminateProcess(process, 0xff02) || WaitForSingleObject(process, 0) == 0;
                record.DebugForcedTermination = true;
                bool detached = DebugActiveProcessStop(unchecked((uint)record.Pid));
                record.DebugCleanupVerified = terminated && (detached || WaitForSingleObject(process, 0) == 0) && WaitForSingleObject(process, 2000) == 0;
            }
            Marshal.FreeHGlobal(data);
        }
    }
    public static Process Start(string executable, string configuration, string directory, string stdoutPath = null, string stderrPath = null) {
        return StartExact(executable, configuration, directory, stdoutPath, stderrPath, "core");
    }
    public static Process StartCanary(string directory) {
        return StartExact(Path.Combine(Environment.SystemDirectory, "cmd.exe"), null, directory, null, null, "canary");
    }
    public static Process StartVersionProbe(string executable, string directory, bool debug) {
        return StartExact(executable, null, directory, null, null, debug ? "version-debug" : "version");
    }
    static Process StartExact(string executable, string configuration, string directory, string stdoutPath, string stderrPath, string commandKind) {
        LastFailedLaunch = null;
        if (executable.Contains("\"") || (configuration != null && configuration.Contains("\"")) || directory.Contains("\"")) throw new IOException("TRUSTED_BACKEND_PATH");
        stdoutPath = OutputPath(stdoutPath, directory, "restricted-stdout.private"); stderrPath = OutputPath(stderrPath, directory, "restricted-stderr.private");
        IntPtr original = IntPtr.Zero, restricted = IntPtr.Zero, admin = IntPtr.Zero, label = IntPtr.Zero, environment = IntPtr.Zero;
        IntPtr stdoutWrite = IntPtr.Zero, stderrWrite = IntPtr.Zero, input = IntPtr.Zero, attributes = IntPtr.Zero, handleValues = IntPtr.Zero;
        bool attributesInitialized = false; ProcessInformation result = new ProcessInformation();
        var record = new RestrictedLaunchRecord { Executable = Path.GetFullPath(executable), Stage = "restricted-token", CommandKind = commandKind };
        try {
            if (!OpenProcessToken(Process.GetCurrentProcess().Handle, 0x1ff, out original)) throw new IOException("OPEN_PARENT_TOKEN_" + Marshal.GetLastWin32Error());
            admin = Sid("S-1-5-32-544"); if (!CreateRestrictedToken(original, 1, 1, new[] { new SidAndAttributes { Sid = admin, Attributes = 0 } }, 0, IntPtr.Zero, 0, IntPtr.Zero, out restricted)) throw new IOException("RESTRICT_TOKEN_" + Marshal.GetLastWin32Error());
            record.Stage = "restricted-token-default-dacl";
            record.DefaultDaclCorrection = CorrectOwnedRestrictedDefaultDacl(restricted, original);
            record.Stage = "restricted-token-medium-integrity";
            var mediumSid = new SecurityIdentifier("S-1-16-8192"); byte[] mediumBytes = new byte[mediumSid.BinaryLength]; mediumSid.GetBinaryForm(mediumBytes, 0);
            int size = Marshal.SizeOf<SidAndAttributes>(); label = Marshal.AllocHGlobal(size + mediumBytes.Length); Marshal.Copy(mediumBytes, 0, IntPtr.Add(label, size), mediumBytes.Length);
            var mandatory = new SidAndAttributes { Sid = IntPtr.Add(label, size), Attributes = 0x20 }; Marshal.StructureToPtr(mandatory, label, false);
            if (!SetTokenInformation(restricted, 25, label, size + mediumBytes.Length)) throw new IOException("MEDIUM_INTEGRITY_" + Marshal.GetLastWin32Error());
            var env = new SortedDictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (string key in new[] { "SystemRoot", "WINDIR", "PATH", "USERPROFILE", "APPDATA", "LOCALAPPDATA" }) { string value = Environment.GetEnvironmentVariable(key); if (!String.IsNullOrEmpty(value)) env[key] = value; }
            env["TEMP"] = directory; env["TMP"] = directory; env["SKIP_SYSTEM_IPV6_CHECK"] = "1";
            string block = String.Join("\0", env.Select(pair => pair.Key + "=" + pair.Value)) + "\0\0"; environment = Marshal.StringToHGlobalUni(block);
            record.Stage = "owned-noninteractive-desktop";
            string ownedDesktopName = EnsureOwnedDesktop(original); record.DesktopProof = OwnedDesktopProof();
            record.Stage = "owned-output-handles";
            record.Stdout = Capture(stdoutPath, ref stdoutWrite); record.Stderr = Capture(stderrPath, ref stderrWrite);
            var security = new SecurityAttributes { Length = Marshal.SizeOf<SecurityAttributes>(), Inherit = true };
            input = CreateFileW("NUL", 0x80000000, 3, ref security, 3, 0x80, IntPtr.Zero);
            if (input == IntPtr.Zero || input == new IntPtr(-1)) throw new IOException("OWNED_STDIN_HANDLE_" + Marshal.GetLastWin32Error());
            IntPtr attributeBytes = IntPtr.Zero; InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attributeBytes);
            if (attributeBytes.ToInt64() < 1 || attributeBytes.ToInt64() > 65536) throw new IOException("OWNED_HANDLE_LIST_BOUND");
            attributes = Marshal.AllocHGlobal(attributeBytes);
            if (!InitializeProcThreadAttributeList(attributes, 1, 0, ref attributeBytes)) throw new IOException("OWNED_HANDLE_LIST_INIT_" + Marshal.GetLastWin32Error());
            attributesInitialized = true; handleValues = Marshal.AllocHGlobal(IntPtr.Size * 3);
            Marshal.Copy(new[] { input, stdoutWrite, stderrWrite }, 0, handleValues, 3);
            if (!UpdateProcThreadAttribute(attributes, 0, new IntPtr(0x20002), handleValues, new IntPtr(IntPtr.Size * 3), IntPtr.Zero, IntPtr.Zero)) throw new IOException("OWNED_HANDLE_LIST_UPDATE_" + Marshal.GetLastWin32Error());
            var startup = new StartupEx { Startup = new Startup { cb = Marshal.SizeOf<StartupEx>(), flags = 0x100, desktop = ownedDesktopName, input = input, output = stdoutWrite, error = stderrWrite }, Attributes = attributes };
            string command = "\"" + executable + "\"" + (commandKind == "canary" ? " /d /q /c exit 0" : commandKind.StartsWith("version", StringComparison.Ordinal) ? " -d \"" + directory + "\" -v" : " -d \"" + directory + "\" -f \"" + configuration + "\"");
            record.Stage = "create-restricted-suspended";
            // Explicit HANDLE_LIST plus bInheritHandles=true restrict inheritance
            // to owned stdout/stderr and fixed NUL input. No generic fallback.
            uint creatingThread = GetCurrentThreadId();
            if (!CreateProcessAsUserW(restricted, executable, new StringBuilder(command), IntPtr.Zero, IntPtr.Zero, true, 0x08080404u | (commandKind == "version-debug" ? 2u : 0u), environment, directory, ref startup, out result)) throw new IOException("RESTRICTED_CHILD_START_" + Marshal.GetLastWin32Error());
            record.Pid = result.pid; record.ExplicitHandleList = true;
            // Register the exact kernel-created PID/path before any process or
            // token inspection. A pre-resume failure terminates only this handle.
            if (!launches.TryAdd(result.pid, record)) throw new IOException("OWNED_LAUNCH_PID_COLLISION");
            long created, exited, kernel, user;
            if (!GetProcessTimes(result.process, out created, out exited, out kernel, out user) || created <= 0) throw new IOException("OWNED_LAUNCH_BIRTH_" + Marshal.GetLastWin32Error());
            record.Started = DateTime.FromFileTimeUtc(created); record.Stage = "suspended-identity";
            var process = Process.GetProcessById(result.pid); IntPtr handle = process.Handle; DateTime cachedStarted = process.StartTime.ToUniversalTime();
            if (Math.Abs((cachedStarted - record.Started).TotalMilliseconds) > 1) throw new IOException("OWNED_LAUNCH_BIRTH_MISMATCH");
            record.Process = process; record.SuspendedIdentityRecorded = true; record.Stage = "suspended-token-inspection";
            record.SuspendedTokenProof = Token(process);
            if (!(bool)record.SuspendedTokenProof["isRestrictedMedium"]) throw new IOException("OWNED_SUSPENDED_TOKEN_UNVERIFIED");
            record.Stage = "resume-owned-child";
            if (ResumeThread(result.thread) == UInt32.MaxValue) throw new IOException("OWNED_LAUNCH_RESUME_" + Marshal.GetLastWin32Error());
            if (commandKind == "version-debug") { record.Stage = "owned-version-debug-loop"; TraceOwnedVersionStartup(record, result.process, creatingThread); }
            record.Stage = "launched"; return process;
        } catch (Exception error) {
            LastFailedLaunch = record;
            record.DesktopProof = OwnedDesktopProof();
            record.FailureCode = System.Text.RegularExpressions.Regex.IsMatch(error.Message, "^[A-Z][A-Z0-9_]{1,100}$") ? error.Message : "RESTRICTED_LAUNCH_" + error.GetType().Name.ToUpperInvariant();
            if (result.process != IntPtr.Zero) {
                // This is the exact process handle returned by our own suspended
                // creation, never a reopened PID or an unrelated process.
                if (!TerminateProcess(result.process, 0xff01) && WaitForSingleObject(result.process, 0) != 0) record.Stage += "-termination-unverified";
                record.FailureTerminationVerified = WaitForSingleObject(result.process, 10000) == 0;
                if (GetExitCodeProcess(result.process, out uint code) && code != 259) record.ExitCode = unchecked((int)code);
            } else record.FailureTerminationVerified = true;
            throw;
        } finally {
            foreach (IntPtr value in new[] { stdoutWrite, stderrWrite, input }) if (value != IntPtr.Zero && value != new IntPtr(-1)) CloseHandle(value);
            if (attributesInitialized) DeleteProcThreadAttributeList(attributes);
            foreach (IntPtr value in new[] { attributes, handleValues, admin, label, environment }) if (value != IntPtr.Zero) Marshal.FreeHGlobal(value);
            if (result.thread != IntPtr.Zero) CloseHandle(result.thread); if (result.process != IntPtr.Zero) CloseHandle(result.process);
            if (original != IntPtr.Zero) CloseHandle(original); if (restricted != IntPtr.Zero) CloseHandle(restricted);
        }
    }
    public static Dictionary<string, object> Token(Process process) {
        IntPtr token; if (!OpenProcessToken(process.Handle, 8, out token)) throw new IOException("READ_CHILD_TOKEN");
        try {
            // Observe the actual queried token's enabled groups. Constructing a
            // WindowsIdentity/WindowsPrincipal may duplicate/impersonate a token;
            // this handle deliberately has TOKEN_QUERY only.
            int groupBytes; GetTokenInformation(token, 2, IntPtr.Zero, 0, out groupBytes);
            if (groupBytes < 8 || groupBytes > 65536) throw new IOException("TOKEN_GROUPS_BOUND");
            IntPtr groups = Marshal.AllocHGlobal(groupBytes); bool admin = false;
            try {
                if (!GetTokenInformation(token, 2, groups, groupBytes, out groupBytes)) throw new IOException("READ_TOKEN_GROUPS_" + Marshal.GetLastWin32Error());
                int count = Marshal.ReadInt32(groups), stride = Marshal.SizeOf<SidAndAttributes>();
                if (count < 0 || count > 4096 || 8 + count * stride > groupBytes) throw new IOException("TOKEN_GROUPS_LAYOUT");
                for (int i = 0; i < count; i++) {
                    var entry = Marshal.PtrToStructure<SidAndAttributes>(IntPtr.Add(groups, 8 + i * stride));
                    if (new SecurityIdentifier(entry.Sid).Value == "S-1-5-32-544" && (entry.Attributes & 4) != 0 && (entry.Attributes & 16) == 0) admin = true;
                }
            } finally { Marshal.FreeHGlobal(groups); }
            int required; GetTokenInformation(token, 25, IntPtr.Zero, 0, out required); if (required < 8 || required > 65536) throw new IOException("TOKEN_INTEGRITY_BOUND");
            IntPtr data = Marshal.AllocHGlobal(required); try {
                if (!GetTokenInformation(token, 25, data, required, out required)) throw new IOException("READ_TOKEN_INTEGRITY");
                var sid = new SecurityIdentifier(Marshal.ReadIntPtr(data)); int rid = Int32.Parse(sid.Value.Split('-').Last());
                IntPtr restrictions = Marshal.AllocHGlobal(4); bool hasRestrictions;
                try { if (!GetTokenInformation(token, 21, restrictions, 4, out required)) throw new IOException("READ_TOKEN_RESTRICTIONS"); hasRestrictions = Marshal.ReadInt32(restrictions) != 0; }
                finally { Marshal.FreeHGlobal(restrictions); }
                if (!LookupPrivilegeValueW(null, "SeSecurityPrivilege", out PrivilegeLuid securityLuid)) throw new IOException("READ_CHILD_SECURITY_PRIVILEGE_LOOKUP_" + Marshal.GetLastWin32Error());
                uint securityAttributes = PrivilegeAttributes(token, securityLuid, out bool securityAssigned);
                bool securityEnabled = securityAssigned && (securityAttributes & 2) != 0;
                return new Dictionary<string, object> { { "isAdministrator", admin }, { "integrityRid", rid }, { "tokenHasRestrictions", hasRestrictions }, { "securityPrivilegeEnabled", securityEnabled }, { "tokenDefaultDacl", DefaultDaclObservation(token) }, { "isRestrictedMedium", hasRestrictions && !admin && rid <= 8192 && !securityEnabled } };
            } finally { Marshal.FreeHGlobal(data); }
        } finally { CloseHandle(token); }
    }
}

'@

$receipt = [ordered]@{
    schemaVersion = 1; status = 'FAILED'; scope = 'disposable whole-device native capture/ordinary-backend fixture'
    runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; commit = $env:GITHUB_SHA
    startedAt = [DateTime]::UtcNow.ToString('o'); nativePins = $pins
    defaultRouteCoverage = $false; systemResolverCoverage = $false; productionServiceCoverage = $false
    realProviderCoverage = $false; rebootCoverage = $false; hostNicDnsWritten = $false
    stages = @(); children = @(); cleanup = @(); errors = @(); controllerErrors = @(); captureProfileCopies = @(); certificate = $null; ownedDesktopCleanup = $null
}
$ownedChildren = [Collections.Generic.List[object]]::new()
$ownedAdapters = [Collections.Generic.List[object]]::new()
$fixture = $null; $stream = $null; $api = $null; $baseline = $null; $failure = $null
$rootCertificate = $null; $leafCertificate = $null; $rootKey = $null; $leafKey = $null; $ownedLeafKey = $null
$ownedRootThumbprint = $null; $ownedRootSha = $null; $ownedRootCleanupEligible = $false; $signedPackageProof = $null

function New-OwnedDirectory([string]$Name) {
    if ($Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,100}$') { throw 'Owned-directory name rejected.' }
    $directory = Assert-LabPath (Join-Path $lab $Name)
    if (Test-Path -LiteralPath $directory) { throw 'Owned directory already exists.' }
    $null = New-Item -ItemType Directory -Path $directory
    return $directory
}
function Start-PinnedChild([string]$Phase, [string]$Executable, [string]$Directory, [string]$Configuration, [bool]$Restricted) {
    if($Phase -cnotmatch '^[a-z0-9][a-z0-9-]{0,79}$'){throw 'Owned child phase rejected.'}
    if ((Get-Sha $Executable) -cne $pins.exeSha256) { throw 'Native child bytes changed.' }
    $privateProfile=[IO.File]::ReadAllText((Assert-LabPath $Configuration)) | ConvertFrom-Json
    $process = $null; $stdout = $null; $stderr = $null; $launch=$null; $launchError=$null
    if ($Restricted) {
        $stdoutPath=Assert-LabPath (Join-Path $Directory 'restricted-stdout.private')
        $stderrPath=Assert-LabPath (Join-Path $Directory 'restricted-stderr.private')
        try{
            $process = [RestrictedBackend]::Start((Assert-LabPath $Executable), (Assert-LabPath $Configuration), (Assert-LabPath $Directory),$stdoutPath,$stderrPath)
            $launch=[RestrictedBackend]::Launch($process.Id)
        }catch{
            $launchError=$_;$launch=[RestrictedBackend]::LastFailedLaunch
            if($null -eq $launch){throw}
            $process=$launch.Process
        }
    } else {
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = Assert-LabPath $Executable; $psi.WorkingDirectory = Assert-LabPath $Directory
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        foreach ($arg in @('-d', $Directory, '-f', $Configuration)) { $null = $psi.ArgumentList.Add($arg) }
        foreach ($name in @('GH_TOKEN','GITHUB_TOKEN','HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','http_proxy','https_proxy','all_proxy')) { $null = $psi.Environment.Remove($name) }
        $psi.Environment['SKIP_SYSTEM_IPV6_CHECK'] = '1'
        $process = [Diagnostics.Process]::new(); $process.StartInfo = $psi
        if (-not $process.Start()) { throw 'Pinned native child did not start.' }
        $stdout = $process.StandardOutput.ReadToEndAsync(); $stderr = $process.StandardError.ReadToEndAsync()
    }
    $started=if($null -ne $launch){if($launch.Started -ne [DateTime]::MinValue){$launch.Started}else{$null}}else{$process.StartTime.ToUniversalTime()}
    $childPid=if($null -ne $launch){$launch.Pid}else{$process.Id}
    $diagnostic=[ordered]@{phase=$Phase;pid=$childPid;startedAt=if($null -ne $started){$started.ToString('o')}else{$null};imageSha256=$pins.exeSha256;restricted=$Restricted;stage='launched';exitCode=$null;exitCodeHex=$null;termination='not-observed';stdout=$null;stderr=$null}
    $child = [pscustomobject]@{ Process=$process; Pid=$childPid; Phase=$Phase; Executable=[IO.Path]::GetFullPath($Executable); Started=$started; Stdout=$stdout; Stderr=$stderr; Logged=$false; Restricted=$Restricted; PrivateControllerSecret=[string]$privateProfile.secret; RestrictedLaunch=$launch; StartupStage='launched'; Diagnostic=$diagnostic; LabTerminated=$false }
    # Own PID/birth/path and diagnostics before inspecting the postlaunch token.
    # RestrictedBackend also recorded them while its exact child was suspended.
    $ownedChildren.Add($child)
    if(-not $receipt.Contains('children')){$receipt['children']=@()}
    $receipt.children+=$diagnostic
    if($null -ne $launch){$diagnostic['suspendedIdentityRecorded']=$launch.SuspendedIdentityRecorded;$diagnostic['explicitOwnedHandleList']=$launch.ExplicitHandleList;$diagnostic['ownedNoninteractiveDesktop']=$launch.DesktopProof}
    if($null -ne $launchError){
        $child.StartupStage=$launch.Stage;$diagnostic['launchFailureCode']=$launch.FailureCode;$diagnostic['launchFailureTerminationVerified']=$launch.FailureTerminationVerified
        Save-ChildDiagnostics $child
        throw "Owned child $Phase failed at $($launch.Stage): $($launch.FailureCode)."
    }
    $child.StartupStage='token-inspection'
    try{
        $token = [RestrictedBackend]::Token($process)
        if ($Restricted -and ($token.isAdministrator -isnot [bool] -or $token.isAdministrator -or $token.integrityRid -gt 8192 -or -not $token.tokenHasRestrictions -or -not $token.isRestrictedMedium)) { throw 'Ordinary backend has an elevated or unverified token.' }
    }catch{$child.StartupStage='token-inspection-failed';if($process.HasExited){Save-ChildDiagnostics $child};throw}
    $child.StartupStage='token-verified';$diagnostic['tokenProof']=$token
    $child | Add-Member -NotePropertyName TokenProof -NotePropertyValue $token
    return $child
}
function Save-ChildDiagnostics($Child) {
    $diagnostic=$Child.Diagnostic;$diagnostic.stage=$Child.StartupStage
    $process=$Child.Process;$exited=$null -eq $process -or $process.HasExited
    if($null -ne $process -and $process.HasExited){$diagnostic.exitCode=[int]$process.ExitCode}
    elseif($null -ne $Child.RestrictedLaunch -and $null -ne $Child.RestrictedLaunch.ExitCode){$diagnostic.exitCode=[int]$Child.RestrictedLaunch.ExitCode}
    if($null -ne $diagnostic.exitCode){$diagnostic.exitCodeHex='0x'+[BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$diagnostic.exitCode),0).ToString('X8')}
    if($Child.LabTerminated){$diagnostic.termination='owned-lab-termination'}elseif($null -ne $Child.RestrictedLaunch -and $Child.RestrictedLaunch.DebugForcedTermination){$diagnostic.termination='owned-debug-deadline-termination'}elseif($exited){$diagnostic.termination='exited'}
    if($null -ne $Child.RestrictedLaunch){
        $diagnostic['commandKind']=$Child.RestrictedLaunch.CommandKind
        $diagnostic['suspendedTokenProof']=$Child.RestrictedLaunch.SuspendedTokenProof
        $diagnostic['restrictedTokenDefaultDaclCorrection']=$Child.RestrictedLaunch.DefaultDaclCorrection
        if($Child.RestrictedLaunch.CommandKind -ceq 'version-debug'){
            $diagnostic['startupDebug']=[ordered]@{outcome=$Child.RestrictedLaunch.DebugOutcome;ownExitObserved=$Child.RestrictedLaunch.DebugExitObserved;cleanupVerified=$Child.RestrictedLaunch.DebugCleanupVerified;forcedTermination=$Child.RestrictedLaunch.DebugForcedTermination;events=$Child.RestrictedLaunch.DebugEvents.ToArray();targetMemoryRead=$false;debugStringPayloadRead=$false;providerConfigurationLoaded=$false;debuggerChangesLabeled=$true}
        }
    }
    $texts=@()
    foreach($name in @('stdout','stderr')){
        $text='';$observed=0L;$stored=0;$truncated=$false;$drained=$true;$captureFailure=$null
        if($null -ne $Child.RestrictedLaunch){
            $capture=if($name -ceq 'stdout'){$Child.RestrictedLaunch.Stdout}else{$Child.RestrictedLaunch.Stderr}
            if($null -ne $capture){
                $drained=$capture.Completion.Wait(5000);$observed=$capture.BytesObserved;$stored=$capture.BytesStored;$captureFailure=$capture.Failure
                $file=Assert-LabPath $capture.FilePath
                if((Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file).Length -le [RestrictedOutputCapture]::MaximumStoredBytes){$text=[Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($file))}else{throw 'Owned private output file exceeded its byte cap or disappeared.'}
                $truncated=$observed -gt $stored
            }
        }else{
            $task=if($name -ceq 'stdout'){$Child.Stdout}else{$Child.Stderr}
            if($null -ne $task){$drained=$task.Wait(5000);if($drained){$raw=[Text.Encoding]::UTF8.GetBytes($task.Result);$observed=$raw.Length;$stored=[Math]::Min($raw.Length,262144);$truncated=$raw.Length -gt $stored;$text=[Text.Encoding]::UTF8.GetString($raw,0,$stored)}}
        }
        foreach($secret in @($Child.PrivateControllerSecret,$(if($null -ne $fixture){$fixture.Marker}else{$null}))){
            if(-not [string]::IsNullOrEmpty($secret)){
                $text=$text.Replace($secret,'<private-fixture-token>')
                if($truncated){for($length=$secret.Length-1;$length -ge 1;$length--){if($text.EndsWith($secret.Substring(0,$length),[StringComparison]::Ordinal)){$text=$text.Substring(0,$text.Length-$length)+'<truncated-private-token>';break}}}
            }
        }
        $text=$text.Replace($lab,'<owned-lab>')
        $fileName="$($Child.Phase)-$name.log"
        [IO.File]::WriteAllText((Assert-LabPath (Join-Path $results $fileName)),$text,[Text.UTF8Encoding]::new($false))
        $diagnostic[$name]=[ordered]@{file=$fileName;bytesObserved=$observed;bytesStored=$stored;truncated=$truncated;drained=$drained;captureFailure=$captureFailure;privateRawFileUploaded=$false}
        $texts+=$text
    }
    [IO.File]::WriteAllText((Assert-LabPath (Join-Path $results "$($Child.Phase)-core.log")),($texts -join "`n"),[Text.UTF8Encoding]::new($false))
    Write-Json "$($Child.Phase)-child.json" $diagnostic
    $Child.Logged=$exited -and $diagnostic.stdout.drained -and $diagnostic.stderr.drained
    if(-not $diagnostic.stdout.drained -or -not $diagnostic.stderr.drained -or $diagnostic.stdout.captureFailure -or $diagnostic.stderr.captureFailure){throw 'Owned native output capture did not drain cleanly.'}
}
function Stop-PinnedChild($Child) {
    $process = $Child.Process
    if ($null -ne $process -and -not $process.HasExited) {
        $identity = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.Id)"
        if ($null -eq $identity -or $identity.ParentProcessId -ne $PID -or
            -not [string]::Equals($identity.ExecutablePath, $Child.Executable, [StringComparison]::OrdinalIgnoreCase) -or
            [Math]::Abs(($identity.CreationDate.ToUniversalTime() - $Child.Started).TotalSeconds) -gt 2 -or
            $Child.Diagnostic.imageSha256 -cnotmatch '^[a-f0-9]{64}$' -or
            (Get-FileHash -LiteralPath $Child.Executable -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Child.Diagnostic.imageSha256) { throw 'Owned-child identity changed; termination refused.' }
        $Child.LabTerminated=$true;$process.Kill($false)
        if (-not $process.WaitForExit(10000)) { throw 'Owned native child did not terminate.' }
    }
    if (-not $Child.Logged) { Save-ChildDiagnostics $Child }
    if($null -eq $process -and $null -ne $Child.RestrictedLaunch -and -not $Child.RestrictedLaunch.FailureTerminationVerified){throw 'Exact suspended child cleanup is unverified.'}
}
function Probe-RestrictedLoader {
    $rows=@()
    foreach($kind in @('canary','version','version-debug')){
        $phase="loader-$kind";$directory=New-OwnedDirectory $phase
        $executable=if($kind -ceq 'canary'){Join-Path ([Environment]::SystemDirectory) 'cmd.exe'}else{$script:backendExe}
        $hash=(Get-FileHash -LiteralPath $executable -Algorithm SHA256).Hash.ToLowerInvariant()
        $provenance=if($kind -ceq 'canary'){
            $signature=Get-AuthenticodeSignature -LiteralPath $executable
            if($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or $signature.SignerCertificate.Subject -notmatch 'Microsoft Windows'){throw 'Known system canary signature is unverified.'}
            [ordered]@{kind='fixed-system-cmd-exit-zero';sha256=$hash;signatureStatus=[string]$signature.Status;signerThumbprint=$signature.SignerCertificate.Thumbprint;arbitraryCommandAccepted=$false}
        }else{
            if($hash -cne $pins.exeSha256){throw 'Pinned native version probe bytes changed.'}
            [ordered]@{kind='pinned-native-version-only';sha256=$hash;providerConfigurationLoaded=$false;networkOrTunRequested=$false}
        }
        $process=$null;$launch=$null;$launchError=$null
        try{
            $process=if($kind -ceq 'canary'){[RestrictedBackend]::StartCanary($directory)}else{[RestrictedBackend]::StartVersionProbe($executable,$directory,($kind -ceq 'version-debug'))}
            $launch=[RestrictedBackend]::Launch($process.Id)
        }catch{$launchError=$_;$launch=[RestrictedBackend]::LastFailedLaunch;if($null -eq $launch){throw};$process=$launch.Process}
        $started=if($launch.Started -ne [DateTime]::MinValue){$launch.Started}else{$null}
        $diagnostic=[ordered]@{phase=$phase;pid=$launch.Pid;startedAt=if($null -ne $started){$started.ToString('o')}else{$null};imageSha256=$hash;restricted=$true;stage='loader-probe';exitCode=$null;exitCodeHex=$null;termination='not-observed';stdout=$null;stderr=$null;provenance=$provenance;ownedNoninteractiveDesktop=$launch.DesktopProof;suspendedIdentityRecorded=$launch.SuspendedIdentityRecorded;explicitOwnedHandleList=$launch.ExplicitHandleList}
        $child=[pscustomobject]@{Process=$process;Pid=$launch.Pid;Phase=$phase;Executable=[IO.Path]::GetFullPath($executable);Started=$started;Stdout=$null;Stderr=$null;Logged=$false;Restricted=$true;PrivateControllerSecret='';RestrictedLaunch=$launch;StartupStage='loader-probe';Diagnostic=$diagnostic;LabTerminated=$false}
        $ownedChildren.Add($child);$receipt.children+=$diagnostic
        $row=[ordered]@{kind=$kind;phase=$phase;status='FAILED';exitCodeHex=$null;tokenObservedWhileSuspended=($null -ne $launch.SuspendedTokenProof -and $launch.SuspendedIdentityRecorded);nativeCoreComparedWithoutDebuggerFirst=($kind -ceq 'version-debug');providerConfigurationLoaded=$false;networkOrTunRequested=$false;failureCode=$null}
        if($null -ne $launchError){$child.StartupStage=$launch.Stage;$row.failureCode=$launch.FailureCode;$diagnostic['launchFailureCode']=$launch.FailureCode;$diagnostic['launchFailureTerminationVerified']=$launch.FailureTerminationVerified}
        elseif($null -eq $launch.SuspendedTokenProof -or -not $launch.SuspendedTokenProof.isRestrictedMedium){$child.StartupStage='loader-probe-token-unverified';$row.failureCode='OWNED_LOADER_PROBE_TOKEN_UNVERIFIED'}
        elseif(-not $process.WaitForExit(5000)){$child.StartupStage='loader-probe-deadline';$row.failureCode='OWNED_LOADER_PROBE_DEADLINE'}
        else{$child.StartupStage='loader-probe-exited';if($process.ExitCode -eq 0 -and ($kind -cne 'version-debug' -or ($launch.DebugExitObserved -and $launch.DebugCleanupVerified -and -not $launch.DebugForcedTermination))){$row.status='PASS'}}
        Stop-PinnedChild $child;$row.exitCodeHex=$child.Diagnostic.exitCodeHex
        $rows+=$row
    }
    $comparison=[ordered]@{status=if(@($rows|Where-Object status -ne 'PASS').Count){'FAILED'}else{'PASS'};probes=$rows;sameRestrictedHelper=$true;desktopChangesIntroduced=$false;debuggerDifferencesAreDiagnosticOnly=$true;staticImportsIdentifyFailure=$false;rootCause='unverified-pending-own-process-evidence'}
    $receipt.restrictedLoaderPreflight=$comparison;Write-Json 'restricted-loader-preflight.json' $comparison
    if($comparison.status -cne 'PASS'){throw 'Restricted loader preflight failed; inspect owned canary/version/debug child diagnostics before attributing loader cause.'}
}
function Invoke-NativeApi([int]$Port, [string]$Secret, [string]$Method, [string]$Resource, [string]$Body = '') {
    if ($Port -lt 1024 -or $Port -gt 65535 -or $Resource -cnotmatch '^/(?:version|configs(?:\?force=true)?|connections|proxies(?:/AP-BACKEND)?)$') { throw 'Fixture controller operation rejected.' }
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($Method), "http://127.0.0.1:$Port$Resource")
    try {
        $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $Secret)
        if ($Body) { $request.Content = [Net.Http.StringContent]::new($Body, [Text.Encoding]::UTF8, 'application/json') }
        $response = $api.SendAsync($request).GetAwaiter().GetResult()
        try {
            if (-not $response.IsSuccessStatusCode -and $receipt.controllerErrors.Count -lt 4) {
                # Keep the native reason for a rejected operation, without any
                # request payload, private controller token or owned absolute path.
                $buffer=[byte[]]::new(4097);$length=0
                $errorStream=$response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                try {
                    while($length -lt $buffer.Length){$read=$errorStream.Read($buffer,$length,$buffer.Length-$length);if($read -eq 0){break};$length+=$read}
                } finally {$errorStream.Dispose()}
                $truncated=$length -gt 4096
                $errorBody=[Text.Encoding]::UTF8.GetString($buffer,0,[Math]::Min($length,4096))
                $privateValues=@($Secret)+@($ownedChildren | ForEach-Object PrivateControllerSecret)+@($(if($null -ne $fixture){$fixture.Marker}else{$null}))
                foreach($privateValue in $privateValues){
                    if(-not [string]::IsNullOrEmpty($privateValue)){
                        $errorBody=$errorBody.Replace($privateValue,'<private-fixture-token>')
                        if($truncated){for($prefixLength=$privateValue.Length-1;$prefixLength -ge 1;$prefixLength--){if($errorBody.EndsWith($privateValue.Substring(0,$prefixLength),[StringComparison]::Ordinal)){$errorBody=$errorBody.Substring(0,$errorBody.Length-$prefixLength)+'<truncated-private-token>';break}}}
                    }
                }
                # JSON errors escape Windows separators; redact both forms.
                $errorBody=$errorBody.Replace($lab.Replace('\','\\'),'<owned-lab>').Replace($lab,'<owned-lab>')
                $redactedBytes=[Text.Encoding]::UTF8.GetBytes($errorBody)
                if($redactedBytes.Length -gt 4096){
                    $errorBody=[Text.Encoding]::UTF8.GetString($redactedBytes,0,4096);$truncated=$true
                    while([Text.Encoding]::UTF8.GetByteCount($errorBody) -gt 4096){$errorBody=$errorBody.Substring(0,$errorBody.Length-1)}
                }
                $receipt.controllerErrors+=[ordered]@{method=$Method;resource=$Resource;status=[int]$response.StatusCode;body=$errorBody;bodyByteLimit=4096;truncated=$truncated;privateValuesRedacted=$true;requestPayloadStored=$false}
            }
            $null = $response.EnsureSuccessStatusCode()
            $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            if ($text.Length -gt 2MB) { throw 'Controller response bound exceeded.' }
            return $text
        }
        finally { $response.Dispose() }
    } finally { $request.Dispose() }
}
function Wait-NativeReady($Child, [int]$Port, [string]$Secret) {
    $Child.StartupStage='controller-readiness'
    Wait-Gate "$($Child.Phase) controller readiness" {
        if ($Child.Process.HasExited) { $Child.StartupStage='controller-exited';Save-ChildDiagnostics $Child;throw "Pinned child $($Child.Phase) exited before controller readiness (exit $($Child.Diagnostic.exitCodeHex))." }
        try { $value = Invoke-NativeApi $Port $Secret GET '/version' | ConvertFrom-Json; return $value.version -ceq $pins.version }
        catch [Net.Http.HttpRequestException] { return $false } catch [Threading.Tasks.TaskCanceledException] { return $false }
    }
    $Child.StartupStage='controller-ready'
}
function Read-CaptureGate([int]$Port, [string]$Secret) {
    $group = Invoke-NativeApi $Port $Secret GET '/proxies/AP-BACKEND' | ConvertFrom-Json
    if ($group.name -cne 'AP-BACKEND' -or $group.type -cne 'Selector' -or
        @($group.all).Count -ne 2 -or $group.all[0] -cne 'REJECT' -or $group.all[1] -cne 'AP-BACKEND-SOCKET' -or
        $group.now -cnotin @('REJECT','AP-BACKEND-SOCKET')) { throw 'Capture gate topology differs from the closed profile.' }
    return [string]$group.now
}
function Set-CaptureGate([int]$Port, [string]$Secret, [string]$Selected) {
    if ($Selected -cnotin @('REJECT','AP-BACKEND-SOCKET')) { throw 'Capture gate selection rejected.' }
    $null = Invoke-NativeApi $Port $Secret PUT '/proxies/AP-BACKEND' (@{name=$Selected} | ConvertTo-Json -Compress)
    if ((Read-CaptureGate $Port $Secret) -cne $Selected) { throw 'Native capture gate did not adopt the requested selection.' }
    return [ordered]@{group='AP-BACKEND';selected=$Selected;nativeSelectionVerified=$true;at=[DateTime]::UtcNow.ToString('o')}
}
function Prove-BackendIdentity($Backend) {
    $child=$Backend.Child; $process=$child.Process
    if ($process.HasExited) { throw 'Ordinary backend exited before gate activation.' }
    $identity=Get-CimInstance Win32_Process -Filter "ProcessId=$($process.Id)"
    if ($null -eq $identity -or $identity.ParentProcessId -ne $PID -or
        -not [string]::Equals($identity.ExecutablePath,$child.Executable,[StringComparison]::OrdinalIgnoreCase) -or
        [Math]::Abs(($identity.CreationDate.ToUniversalTime()-$child.Started).TotalSeconds) -gt 2 -or
        (Get-Sha $child.Executable) -cne $pins.exeSha256) { throw 'Ordinary backend identity changed; gate remains closed.' }
    $token=[RestrictedBackend]::Token($process)
    if ($token.isAdministrator -isnot [bool] -or $token.isAdministrator -or $token.integrityRid -gt 8192 -or -not $token.isRestrictedMedium) { throw 'Ordinary backend token is no longer restricted medium.' }
    foreach($port in @($Backend.Port,$Backend.Controller)) {
        $listeners=@(Get-NetTCPConnection -State Listen -LocalPort $port)
        if($listeners.Count -ne 1 -or $listeners[0].OwningProcess -ne $process.Id -or $listeners[0].LocalAddress -cne '127.0.0.1') { throw 'Ordinary backend does not exclusively own its exact loopback listeners.' }
    }
    $config=Invoke-NativeApi $Backend.Controller $Backend.Secret GET '/configs' | ConvertFrom-Json
    if($config.'mixed-port' -ne $Backend.Port -or $config.'allow-lan' -or $config.'bind-address' -cne '127.0.0.1') { throw 'Authenticated ordinary backend listener configuration changed.' }
    if ($process.HasExited) { throw 'Ordinary backend exited during identity proof.' }
    return [ordered]@{pid=$process.Id;parentPid=$PID;startedAt=$child.Started.ToString('o');imagePathVerified=$true;imageSha256=$pins.exeSha256;restrictedMediumToken=$token;trafficPort=$Backend.Port;controllerPort=$Backend.Controller;exactLoopbackListenerOwnership=$true;authenticatedConfigurationVerified=$true}
}
function Open-VerifiedCaptureGate([int]$Port,[string]$Secret,$Backend) {
    if((Read-CaptureGate $Port $Secret) -cne 'REJECT') { throw 'Capture gate opened before ordinary backend identity proof.' }
    $identity=Prove-BackendIdentity $Backend
    $selection=Set-CaptureGate $Port $Secret 'AP-BACKEND-SOCKET'
    return [ordered]@{identityBeforeActivation=$identity;selection=$selection}
}
function New-Backend([string]$Tag, [int]$Port, [string]$RelayHost = '127.0.0.1') {
    if ($Tag -cnotmatch '^[a-z0-9-]{1,40}$' -or $Port -lt 1024 -or $Port -gt 65535 -or $RelayHost -notin @('127.0.0.1','203.0.113.8','named-fixture')) { throw 'Fixture backend request rejected.' }
    if (@([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object Port -eq $Port).Count) { throw 'Requested test backend port is occupied; no eviction.' }
    $directory = New-OwnedDirectory "backend-$Tag"
    $control = [WholeDeviceFixture]::FreeTcpPort(); if ($control -eq $Port) { $control = [WholeDeviceFixture]::FreeTcpPort() }
    if ($control -eq $Port) { throw 'Backend controller/traffic port collision.' }
    $secret = [Guid]::NewGuid().ToString('N')
    $relayName=if($RelayHost -ceq 'named-fixture'){"relay-$Tag-$nonce.whole-device.autopilot.test"}else{$RelayHost}
    $profile = [ordered]@{
        'mixed-port'=$Port; port=0; 'socks-port'=0; 'redir-port'=0; 'tproxy-port'=0
        'allow-lan'=$false; 'bind-address'='127.0.0.1'; mode='rule'; ipv6=$true
        'log-level'='warning'; 'geo-auto-update'=$false; 'find-process-mode'='off'
        'external-controller'="127.0.0.1:$control"; secret=$secret
        dns=@{enable=$false}; profile=@{'store-selected'=$false; 'store-fake-ip'=$false}
        proxies=@(@{name='FIXTURE'; type='socks5'; server=$relayName; port=$fixture.SocksPort; udp=$true; username="fixture-$Tag"; password=$fixture.Marker})
        rules=@('MATCH,FIXTURE')
    }
    if($RelayHost -ceq 'named-fixture'){
        $doh="https://127.0.0.1:$($fixture.DohPort)/dns-query"
        $profile['dns']=@{enable=$true;ipv6=$false;'use-system-hosts'=$false;'use-hosts'=$false;'default-nameserver'=@($doh);nameserver=@($doh);'proxy-server-nameserver'=@($doh)}
    }
    $configuration = Assert-LabPath (Join-Path $directory 'config.json')
    [IO.File]::WriteAllText($configuration, ($profile | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    $child = Start-PinnedChild "backend-$Tag" $script:backendExe $directory $configuration $true
    Wait-NativeReady $child $control $secret
    return [pscustomobject]@{Tag=$Tag;Port=$Port;Controller=$control;Secret=$secret;Directory=$directory;Child=$child;RelayName=$relayName}
}
function Build-CaptureProfile([string]$Label, [string]$DeviceName, [int]$ControllerPort, [string]$ControllerSecret, [int]$BackendPort) {
    $context = [ordered]@{ deviceName=$DeviceName; controllerPort=$ControllerPort; controllerSecret=$ControllerSecret; backendPort=$BackendPort; backendImagePath=$script:backendExe; geoAvailable=$false }
    $contextPath = Assert-LabPath (Join-Path $lab "$Label-context.json")
    $output = Assert-LabPath (Join-Path $lab "$Label-config.json")
    [IO.File]::WriteAllText($contextPath, ($context | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
    & $script:profileEmitter $script:policyFile $script:contractFile $script:productFile $contextPath $output
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $output)) { throw 'Actual production closed compiler rejected the capture profile.' }
    $generated = [IO.File]::ReadAllText($output) | ConvertFrom-Json
    if (-not $generated.tun.enable -or -not $generated.tun.'auto-route' -or -not $generated.tun.'strict-route' -or -not $generated.tun.'auto-detect-interface' -or
        $generated.tun.stack -cne 'mips' -or $generated.proxies.Count -ne 1 -or $generated.proxies[0].name -cne 'AP-BACKEND-SOCKET' -or $generated.proxies[0].server -cne '127.0.0.1' -or $generated.proxies[0].port -ne $BackendPort -or
        $generated.'proxy-groups'.Count -ne 1 -or $generated.'proxy-groups'[0].name -cne 'AP-BACKEND' -or $generated.'proxy-groups'[0].type -cne 'select' -or
        $generated.'proxy-groups'[0].proxies.Count -ne 2 -or $generated.'proxy-groups'[0].proxies[0] -cne 'REJECT' -or $generated.'proxy-groups'[0].proxies[1] -cne 'AP-BACKEND-SOCKET' -or $generated.profile.'store-selected' -ne $false -or
        $generated.dns.nameserver.Count -ne 1 -or $generated.dns.nameserver[0] -cne 'https://1.1.1.1/dns-query#AP-BACKEND') { throw 'Generated whole-device profile contract differs.' }
    return $output
}
function Copy-CaptureReloadProfile([string]$Profile, [string]$CaptureHome, [string]$Label) {
    if($Label -cnotmatch '^[a-z0-9][a-z0-9-]{0,39}$'){throw 'Capture reload label rejected.'}
    $source=Assert-LabPath $Profile;$captureHomePath=Assert-LabPath $CaptureHome
    $expectedSource=[IO.Path]::GetFullPath((Join-Path $lab "$Label-config.json"))
    if(-not [string]::Equals($source,$expectedSource,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([IO.Path]::GetDirectoryName($captureHomePath),$lab,[StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($captureHomePath) -cnotin @('capture-stop','capture-capture-crash','capture-backend-crash')){throw 'Capture reload source/home ownership rejected.'}
    $sourceItem=Get-Item -LiteralPath $source;$homeItem=Get-Item -LiteralPath $captureHomePath
    if($sourceItem.PSIsContainer -or $sourceItem.Length -gt 1MB -or -not $homeItem.PSIsContainer){throw 'Capture reload requires a bounded compiler output and an owned capture home.'}
    $target=Assert-LabPath (Join-Path $captureHomePath "$Label-config.json")
    if(-not $target.StartsWith($captureHomePath+'\',[StringComparison]::OrdinalIgnoreCase) -or (Test-Path -LiteralPath $target)){throw 'Capture reload destination is not fresh inside its owned home.'}
    $sourceSha=Get-Sha $source
    # The native explicit-path reload deliberately accepts only paths beneath
    # its own -d home. Keep that boundary; copy identical compiler bytes there.
    [IO.File]::Copy($source,$target,$false)
    if((Get-Sha $target) -cne $sourceSha -or (Get-Sha $source) -cne $sourceSha){throw 'Capture reload compiler bytes changed during the owned copy.'}
    $receipt.captureProfileCopies+=[ordered]@{label=$Label;sha256=$sourceSha;insideCaptureHome=$true;compilerBytesUnchanged=$true;safePathOverrideUsed=$false;payloadReloadUsed=$false}
    return $target
}
function Observe-Driver($Adapter, [string]$Phase) {
    $proof = $null; $timer = [Diagnostics.Stopwatch]::StartNew(); $observation = [ordered]@{phase=$Phase;status='FAILED';attempts=@()}
    $receipt.driverObservations += $observation
    $pnpFilter = $Adapter.Pnp.Replace('\','\\').Replace("'","\'")
    do {
        $rows = @(Get-CimInstance Win32_PnPSignedDriver -Filter "DeviceID = '$pnpFilter'" -OperationTimeoutSec 15)
        Assert-OwnedDriverRows $Adapter.Pnp $rows
        $binding = Read-OwnedPnpBinding $Adapter
        if ($null -ne $binding -and ($rows.Count -eq 1 -or $null -ne $script:signedPackageProof)) {
            $package = Read-DriverPackageProof $binding $Phase
            $proofPhase = if ($null -eq $script:signedPackageProof) { 'stop' } else { 'crash' }
            $proof = Resolve-OwnedDriverProof $proofPhase $Adapter.Pnp $rows $binding $package $script:signedPackageProof
            if ($null -ne $proof -and $null -eq $script:signedPackageProof) { $script:signedPackageProof = [pscustomobject]@{phase='stop';binding=$binding;signedDriver=$rows[0];package=$package} }
        }
        $observation.attempts += [ordered]@{elapsedMs=$timer.ElapsedMilliseconds;exactWmiRows=$rows.Count;bindingFound=($null -ne $binding)}
        if ($null -ne $proof) { $observation.status='PASS'; $observation.proof=$proof; return $proof }
        Start-Sleep -Milliseconds 300
    } while ($timer.Elapsed.TotalSeconds -lt 20)
    throw 'Observed exact TUN PnP instance lacks signed WireGuard package proof.'
}
function Observe-DefaultCapture([string]$Name, [string]$Phase) {
    Wait-Gate "$Phase adapter Up" { $adapters=Get-OwnedAdapter $Name; $adapters.Count -eq 1 -and $adapters[0].Status -eq 'Up' }
    $item = (Get-OwnedAdapter $Name)[0]
    $adapter = [pscustomobject]@{Name=$Name;Index=[int]$item.ifIndex;Guid=[string]$item.InterfaceGuid;Pnp=[string]$item.PnPDeviceID}
    $ownedAdapters.Add($adapter)
    Wait-Gate "$Phase preferred TUN addresses" { $addresses=@(Get-NetIPAddress -InterfaceIndex $adapter.Index | Where-Object AddressState -eq 'Preferred' | ForEach-Object IPAddress); '198.19.0.1' -in $addresses -and 'fdfe:dcba:9876::1' -in $addresses }
    Wait-Gate "$Phase both-family complete default capture" {
        $prefixes=@(Get-NetRoute -InterfaceIndex $adapter.Index -PolicyStore ActiveStore | ForEach-Object DestinationPrefix)
        ('0.0.0.0/0' -in $prefixes -or ('0.0.0.0/1' -in $prefixes -and '128.0.0.0/1' -in $prefixes)) -and
        ('::/0' -in $prefixes -or ('::/1' -in $prefixes -and '8000::/1' -in $prefixes))
    }
    $ownedDefaults=@(Get-NetRoute -InterfaceIndex $adapter.Index -PolicyStore ActiveStore | Where-Object DestinationPrefix -in @('0.0.0.0/0','0.0.0.0/1','128.0.0.0/1','::/0','::/1','8000::/1') | ForEach-Object {
        [ordered]@{family=[string]$_.AddressFamily;prefix=$_.DestinationPrefix;interfaceIndex=$adapter.Index;guid=$adapter.Guid;addedByNativeAutoRoute=$true}
    })
    $routes = @()
    foreach ($destination in $markerTargets) {
        $selected = @(Find-NetRoute -RemoteIPAddress $destination | Where-Object { $_.PSObject.Properties.Name -contains 'DestinationPrefix' })
        $allowed = if ($destination -ceq $markerTargets[0]) { @('0.0.0.0/0','0.0.0.0/1','128.0.0.0/1') } else { @('::/0','::/1','8000::/1') }
        if ($selected.Count -ne 1 -or $selected[0].InterfaceIndex -ne $adapter.Index -or $selected[0].DestinationPrefix -notin $allowed) { throw 'Marker selected a reserved/narrow/foreign route instead of the TUN broad default route.' }
        $routes += [ordered]@{target=$destination;prefix=$selected[0].DestinationPrefix;interfaceIndex=$adapter.Index;guid=$adapter.Guid;addedByNativeAutoRoute=$true}
    }
    if (@(Get-NetRoute -InterfaceIndex $adapter.Index | Where-Object DestinationPrefix -in @('203.0.113.0/24','203.0.113.7/32','2001:db8::/64','2001:db8::7/128')).Count) { throw 'Explicit marker prefix would invalidate default-route coverage.' }
    return [pscustomobject]@{Adapter=$adapter;Routes=$routes;CompleteDefaultRoutes=$ownedDefaults;Addresses=@(Get-NetIPAddress -InterfaceIndex $adapter.Index | Where-Object AddressState -eq 'Preferred' | ForEach-Object IPAddress);Driver=(Observe-Driver $adapter $Phase)}
}
function Assert-CaptureAbsent($Adapter, [string]$Phase) {
    Wait-Gate "$Phase native-owned adapter/routes absent" {
        @(Get-NetAdapter -IncludeHidden | Where-Object { [string]$_.InterfaceGuid -eq $Adapter.Guid }).Count -eq 0 -and
        @(Get-NetRoute -PolicyStore ActiveStore | Where-Object InterfaceIndex -eq $Adapter.Index).Count -eq 0
    }
    Assert-HostInvariant
    $receipt.cleanup += [ordered]@{phase=$Phase;adapterAbsent=$true;ownedRoutesAbsent=$true;preexistingDefaultRoutesRestored=$true;preexistingHostDnsRestored=$true;hostNicDnsWritten=$false}
}
function Probe-DataPlane($Stage, $Backend, [string]$Label) {
    $proof = @()
    foreach ($family in @('v4','v6')) {
        $destination=if($family -ceq 'v4'){$markerTargets[0]}else{$markerTargets[1]}
        $tcpMarker="$($fixture.Marker)|$Label|$family|tcp"; $udpMarker="$($fixture.Marker)|$Label|$family|udp"
        $tcpSource=[WholeDeviceFixture]::NativeTcp($destination,$fixture.EchoPort,$tcpMarker,$fixture.Marker)
        $udpSource=[WholeDeviceFixture]::NativeUdp($destination,$fixture.EchoPort,$udpMarker,$fixture.Marker)
        if($tcpSource -notin $Stage.Addresses -or $udpSource -notin $Stage.Addresses) { throw 'Plain native socket did not use an actual owned TUN address.' }
        if("fixture-$($Backend.Tag)|payload|$tcpMarker" -notin $fixture.SocksHits.ToArray() -or "fixture-$($Backend.Tag)|udp|$udpMarker" -notin $fixture.SocksHits.ToArray()) { throw 'Plain TCP/UDP did not traverse the expected ordinary backend generation.' }
        $proof += [ordered]@{family=$family;tcp=$true;udp=$true;plainNativeSocket=$true;tcpSource=$tcpSource;udpSource=$udpSource;ordinaryBackendTag=$Backend.Tag;ordinaryBackendPort=$Backend.Port}
    }
    return ,$proof
}
function Probe-SystemDns([string]$Phase) {
    $name="sys-$Phase-$nonce.whole-device.autopilot.test"
    $answer=[WholeDeviceFixture]::SystemDnsTxtBounded($name,$fixture.Marker,25000)
    if($answer -cne $fixture.Marker -or "$name|16|trusted-tls" -notin $fixture.DnsHits.ToArray()){throw 'System resolver did not reach the owned strict-TLS DoH fixture.'}
    return [ordered]@{api='DnsQuery_W';recordType='TXT';serverOverrideSupplied=$false;cacheBypassed=$true;exactMarker=$true;trustedTlsDohFixtureObserved=$true;dnsServer='fixed-1.1.1.1-through-ordinary-backend';name=$name}
}
function Probe-BackendLoopExemption([int]$CapturePort,[string]$CaptureSecret,[string]$Label) {
    if((Read-CaptureGate $CapturePort $CaptureSecret) -cne 'AP-BACKEND-SOCKET'){throw 'Loop rule probe requires the verified active capture gate.'}
    # This dedicated backend intentionally has no physical-interface binding:
    # it exercises the process rule, not production underlay selection.
    $backend=New-Backend "loop-$Label" ([WholeDeviceFixture]::FreeTcpPort()) '203.0.113.8'
    $attempt=$null;$evidence=$null
    try{
        $identity=Prove-BackendIdentity $backend
        $started=[DateTimeOffset]::UtcNow
        $evidence=[ordered]@{status='PENDING-native-completion-log';processPathVerified=$false;backendPid=$backend.Child.Process.Id;backendIdentity=$identity;sourceIP=$null;sourcePort=$null;destination='203.0.113.8';destinationPort=$fixture.SocksPort;pendingOwnerPid=$null;pendingTcpState=$null;pendingTupleObservedAt=$null;attemptStarted=$started.ToString('o');socketReadCompletedAt=$null;backendProducerStopVerified=$false;attemptEnded=$null;nativeRule=$null;chains=@();exactCompletionWarningObserved=$false;fixtureBackendUnderlayBinding=$false;productionBindingChanged=$false;directDialCompleted=$false;realProviderConnectivity=$false;scope='real rule matched DIRECT; physical end-to-end provider unverified'}
        $attempt=[WholeDeviceFixture]::BeginSocksAttempt($backend.Port,'203.0.113.7',$fixture.EchoPort)
        Wait-Gate "$Label owned pending backend TCP tuple" {
            if($backend.Child.Process.HasExited){throw 'Loop rule backend exited before pending socket ownership proof.'}
            $local=@(Get-NetTCPConnection -OwningProcess $backend.Child.Process.Id -RemoteAddress '203.0.113.8' -RemotePort $fixture.SocksPort -ErrorAction SilentlyContinue | Where-Object { $_.OwningProcess -eq $backend.Child.Process.Id -and $_.RemoteAddress -ceq '203.0.113.8' -and $_.RemotePort -eq $fixture.SocksPort -and $_.State -in @('SynSent','Established') -and $_.LocalPort -ge 1024 -and $_.LocalPort -le 65535 -and $_.LocalAddress -cne '0.0.0.0' })
            if($local.Count -eq 1){$evidence.sourceIP=[string]$local[0].LocalAddress;$evidence.sourcePort=[int]$local[0].LocalPort;$evidence.pendingOwnerPid=[int]$local[0].OwningProcess;$evidence.pendingTcpState=[string]$local[0].State;$evidence.pendingTupleObservedAt=[DateTimeOffset]::UtcNow.ToString('o');return $true}
            return $false
        } 8
        # Failed dials are never registered in /connections: the pinned native
        # constructs TCPTracker only after a successful outbound dial. Allow
        # its bounded failure to finish, then verify its positive rule warning
        # from the owned capture stdout after that capture has stopped.
        $evidence['socksConnectCompletion']=[WholeDeviceFixture]::ReadSocksConnectCompletion($attempt.GetStream(),8000)
        $evidence.socketReadCompletedAt=[DateTimeOffset]::UtcNow.ToString('o')
    }finally{
        try{if($null -ne $attempt){$attempt.Dispose()}}
        finally{
            Stop-PinnedChild $backend.Child
            if($null -ne $evidence){
                if(-not $backend.Child.Process.HasExited -or -not $backend.Child.Logged){throw 'Loop attempt producer teardown is unverified.'}
                $evidence.backendProducerStopVerified=$true
                # EOF and the capture's error logger are asynchronous. The
                # attempt ends after verified producer teardown, not at EOF.
                $evidence.attemptEnded=[DateTimeOffset]::UtcNow.ToString('o')
            }
        }
    }
    return $evidence
}
function Complete-BackendLoopExemption($Evidence,$CaptureChild) {
    if($null -eq $Evidence -or $Evidence.status -cne 'PENDING-native-completion-log' -or
        $Evidence.backendPid -le 0 -or $Evidence.pendingOwnerPid -ne $Evidence.backendPid -or $Evidence.backendIdentity.pid -ne $Evidence.backendPid -or -not $Evidence.backendProducerStopVerified -or
        $null -eq $Evidence.sourceIP -or $Evidence.sourcePort -lt 1024 -or $Evidence.sourcePort -gt 65535 -or
        $Evidence.destination -cne '203.0.113.8' -or $Evidence.destinationPort -ne $fixture.SocksPort -or
        $CaptureChild.Phase -cne 'capture-stop' -or -not $CaptureChild.Process.HasExited -or -not $CaptureChild.Logged -or
        -not $CaptureChild.Diagnostic.stdout.drained -or $CaptureChild.Diagnostic.stdout.truncated){throw 'Loop rule completion requires an owned pending tuple and cleanly captured stopped stdout.'}
    $stdoutPath=Assert-LabPath (Join-Path $results "$($CaptureChild.Phase)-stdout.log")
    $stdoutItem=Get-Item -LiteralPath $stdoutPath
    if($stdoutItem.PSIsContainer -or $stdoutItem.Length -gt 262144){throw 'Loop rule stdout is not a bounded regular owned file.'}
    $start=[DateTimeOffset]::Parse($Evidence.attemptStarted,[Globalization.CultureInfo]::InvariantCulture)
    $end=[DateTimeOffset]::Parse($Evidence.attemptEnded,[Globalization.CultureInfo]::InvariantCulture)
    $readCompleted=[DateTimeOffset]::Parse($Evidence.socketReadCompletedAt,[Globalization.CultureInfo]::InvariantCulture)
    $observed=[DateTimeOffset]::Parse($Evidence.pendingTupleObservedAt,[Globalization.CultureInfo]::InvariantCulture)
    if($observed -lt $start -or $observed -gt $readCompleted -or $readCompleted -gt $end -or $end -lt $start){throw 'Loop rule tuple/read/producer teardown escaped its current attempt.'}
    $prefix='[TCP] dial DIRECT (match ProcessPath/{0}) {1}:{2}(backend.exe) --> {3}:{4} error:'
    $expected=$prefix -f $script:backendExe,$Evidence.sourceIP,$Evidence.sourcePort,$Evidence.destination,$Evidence.destinationPort
    $expectedRedacted=$prefix -f $script:backendExe.Replace($lab,'<owned-lab>'),$Evidence.sourceIP,$Evidence.sourcePort,$Evidence.destination,$Evidence.destinationPort
    $warningTimes=@()
    foreach($line in [IO.File]::ReadAllLines($stdoutPath)){
        $lineMatch=[regex]::Match($line,'^time="(?<time>[^"]{1,64})" level=warning msg=(?<message>".*")$')
        if(-not $lineMatch.Success){continue}
        try{$message=$lineMatch.Groups['message'].Value|ConvertFrom-Json -Depth 3;$at=[DateTimeOffset]::Parse($lineMatch.Groups['time'].Value,[Globalization.CultureInfo]::InvariantCulture)}catch{continue}
        if($message -is [string] -and $at -ge $start -and $at -le $end -and
            ($message.StartsWith($expected,[StringComparison]::OrdinalIgnoreCase) -or $message.StartsWith($expectedRedacted,[StringComparison]::OrdinalIgnoreCase))){$warningTimes+=$at.ToString('o')}
    }
    if($warningTimes.Count -ne 1){throw 'Exact current backend TCP tuple and ProcessPath DIRECT completion warning were not both proven.'}
    $Evidence.status='PASS';$Evidence.processPathVerified=$true;$Evidence.nativeRule='ProcessPath';$Evidence.chains=@('DIRECT');$Evidence.exactCompletionWarningObserved=$true;$Evidence['completionWarningAt']=$warningTimes[0]
    return $Evidence
}

try {
    $receipt.windowsCommandProviders=Initialize-LabWindowsModules
    if($null -eq (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue)){throw 'Scoped TCP ownership command unavailable.'}
    $script:baselineInterfaceIndexes=@(Get-NetAdapter -IncludeHidden | ForEach-Object ifIndex)
    $baseline=Get-HostInvariant
    $referenceExe=Join-Path $lab 'native-reference.exe'; $referenceDll=Join-Path $lab 'wintun-reference.dll'; $archive=Join-Path $lab 'wintun.zip'
    $receipt.nativeInputProvenance=Receive-HostedNativeCore $referenceExe
    # The fixed read-only artifact call is finished. Native/fixture/compiler
    # children never receive the workflow's GitHub credential.
    $env:GH_TOKEN=$null; $env:GITHUB_TOKEN=$null
    Receive-PinnedArchive $pins.wintunUrl $archive $pins.wintunArchiveSha256
    Expand-OnlyEntry $archive 'wintun/bin/amd64/wintun.dll' $referenceDll
    $signature=Get-AuthenticodeSignature -LiteralPath $referenceDll
    if($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or $signature.SignerCertificate.Subject -notmatch 'WireGuard'){throw 'Official embedded driver reference signature rejected.'}
    Add-Type -TypeDefinition $fixtureSource
    if(-not [WholeDeviceFixture]::ContainsEmbeddedDll($referenceExe,$referenceDll)){throw 'Pinned core does not contain the exact official signed Wintun DLL.'}
    $receipt.driverProvenance=[ordered]@{nativeSha256=$pins.exeSha256;embeddedDllEqualsOfficialSignedReference=$true;referenceDllSha256=Get-Sha $referenceDll;signatureStatus=[string]$signature.Status;signerThumbprint=$signature.SignerCertificate.Thumbprint}
    $script:backendExe=Assert-LabPath (Join-Path $lab 'backend.exe'); $script:captureExe=Assert-LabPath (Join-Path $lab 'capture.exe')
    Copy-Item -LiteralPath $referenceExe -Destination $script:backendExe;Copy-Item -LiteralPath $referenceExe -Destination $script:captureExe
    # Give the same user SID explicit access to its own fixture directory. The
    # backend token disables administrator-group privilege and uses medium IL.
    $acl=Get-Acl -LiteralPath $lab;$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'));Set-Acl -LiteralPath $lab -AclObject $acl
    # Harmless fixed canary, then normal native -v before the debugger comparison.
    # These run before any CA, provider config, controller or TUN is requested.
    Probe-RestrictedLoader
    $workspace=[IO.Path]::GetFullPath($env:GITHUB_WORKSPACE)
    $script:contractFile=Join-Path $workspace 'src/shared/windows-tun-contract.json';$script:productFile=Join-Path $workspace 'android/app/src/main/assets/product-contract.json'
    $compilerFile=Join-Path $workspace 'src/main/tun/tun-profile.cs';$primitivesFile=Join-Path $workspace 'src/main/tun/broker-primitives.cs'
    foreach($file in @($script:contractFile,$script:productFile,$compilerFile,$primitivesFile)){Assert-NoReparse ([IO.Path]::GetDirectoryName($file));$item=Get-Item -LiteralPath $file;if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -gt 1MB){throw 'Compiler source/input is not a bounded regular file.'}}
    $mainFile=Assert-LabPath (Join-Path $lab 'FixtureProfileMain.cs');$script:profileEmitter=Assert-LabPath (Join-Path $lab 'ProfileEmitter.exe')
    [IO.File]::WriteAllText($mainFile,@'
using System;using System.IO;using System.Text;using Autopilot.Tun;
public static class FixtureProfileMain {
 public static int Main(string[] args){try{
  if(args.Length!=5)return 2;var input=SafeJson.Decode(File.ReadAllText(args[3]));
  PolicyGuard.Exact(input,new[]{"deviceName","controllerPort","controllerSecret","backendPort","backendImagePath","geoAvailable"});
  var context=new TrustedProfileContext{ContractBytes=File.ReadAllBytes(args[1]),ProductContractBytes=File.ReadAllBytes(args[2]),DeviceName=(string)input["deviceName"],ControllerPort=Convert.ToInt32(input["controllerPort"]),ControllerSecret=(string)input["controllerSecret"],BackendPort=Convert.ToInt32(input["backendPort"]),BackendImagePath=(string)input["backendImagePath"],GeoAvailable=(bool)input["geoAvailable"]};
  File.WriteAllText(args[4],Profile.BuildJson(SafeJson.Decode(File.ReadAllText(args[0]),524288),context),new UTF8Encoding(false));return 0;
 }catch{Console.Error.WriteLine("CLOSED_PROFILE_COMPILER_REJECTED");return 1;}}
}
'@,[Text.UTF8Encoding]::new($false))
    $csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    & $csc /nologo /target:exe /main:FixtureProfileMain "/out:$script:profileEmitter" /r:System.Web.Extensions.dll $primitivesFile $compilerFile $mainFile *> (Assert-LabPath (Join-Path $results 'compiler.log'))
    if($LASTEXITCODE -ne 0){throw 'Production closed-profile compiler fixture did not compile.'}
    $receipt.compiler=[ordered]@{actualProductionSourcesUsed=$true;profileSha256=(Get-FileHash -LiteralPath $compilerFile -Algorithm SHA256).Hash.ToLowerInvariant();primitivesSha256=(Get-FileHash -LiteralPath $primitivesFile -Algorithm SHA256).Hash.ToLowerInvariant();contractSha256=(Get-FileHash -LiteralPath $script:contractFile -Algorithm SHA256).Hash.ToLowerInvariant();productContractSha256=(Get-FileHash -LiteralPath $script:productFile -Algorithm SHA256).Hash.ToLowerInvariant()}
    $script:policyFile=Assert-LabPath (Join-Path $lab 'policy.json')
    [IO.File]::WriteAllText($script:policyFile,'{"globalMode":true,"splitMode":"off","bypassApps":[],"onlyApps":[],"directDomains":[],"proxyDomains":[]}',[Text.UTF8Encoding]::new($false))
    # Owned temporary CA is the only trust-store mutation. This is necessary
    # for native strict TLS to the fixed 1.1.1.1 DoH address; no TLS bypass exists.
    $rootKey=[Security.Cryptography.RSA]::Create(2048)
    $ownedLeafKey=[OwnedFixtureLeafKey]::Create($nonce);$leafKey=$ownedLeafKey.Rsa
    $receipt.ownedLeafKey=$ownedLeafKey.Proof()
    $rootRequest=[Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=Autopilot-owned-lab-$nonce",$rootKey,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $rootRequest.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($true,$false,0,$true))
    $rootRequest.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign -bor [Security.Cryptography.X509Certificates.X509KeyUsageFlags]::CrlSign),$true))
    $rootCertificate=$rootRequest.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-5),[DateTimeOffset]::UtcNow.AddHours(1))
    $leafRequest=[Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=1.1.1.1',$leafKey,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $leafRequest.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false,$false,0,$true))
    $san=[Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new();$san.AddIpAddress([Net.IPAddress]::Parse('1.1.1.1'));$san.AddIpAddress([Net.IPAddress]::Parse('127.0.0.1'));$leafRequest.CertificateExtensions.Add($san.Build())
    $eku=[Security.Cryptography.OidCollection]::new();$null=$eku.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'));$leafRequest.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($eku,$true))
    $leafPublic=$leafRequest.Create($rootCertificate,[DateTimeOffset]::UtcNow.AddMinutes(-4),[DateTimeOffset]::UtcNow.AddMinutes(45),[Guid]::NewGuid().ToByteArray())
    $leafCertificate=[Security.Cryptography.X509Certificates.RSACertificateExtensions]::CopyWithPrivateKey($leafPublic,$leafKey);$leafPublic.Dispose()
    $ownedRootThumbprint=$rootCertificate.Thumbprint;$ownedRootSha=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($rootCertificate.RawData)).ToLowerInvariant()
    $receipt.certificate=[ordered]@{ownedRootThumbprint=$ownedRootThumbprint;ownedRootSha256=$ownedRootSha;leafThumbprint=$leafCertificate.Thumbprint;leafSha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($leafCertificate.RawData)).ToLowerInvariant();ipSans=@('1.1.1.1','127.0.0.1');fixtureTrustStore='disposable-VM LocalMachine Root';strictTls=$true;privateKeyExported=$false;removed=$false}
    $store=[Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
    try{$store.Open('ReadWrite');if(@($store.Certificates | Where-Object Thumbprint -ceq $ownedRootThumbprint).Count){throw 'Generated fixture CA already exists; refusing shared trust mutation.'};$ownedRootCleanupEligible=$true;$store.Add([Security.Cryptography.X509Certificates.X509Certificate2]::new($rootCertificate.RawData))}finally{$store.Dispose()}
    $fixture=[WholeDeviceFixture]::new("AUTOPILOT_WHOLE_TUN_$nonce",$leafCertificate)
    $receipt.ownedTlsPreflight=[ordered]@{status='RUNNING';targetHost='1.1.1.1';strictCertificateValidation=$true;tunActive=$false}
    try{$receipt.ownedTlsPreflight=$fixture.StrictDohPreflight("tls-$nonce.whole-device.autopilot.test")}
    catch{$receipt.ownedTlsPreflight=[ordered]@{status='FAILED';targetHost='1.1.1.1';strictCertificateValidation=$true;tunActive=$false;diagnostics='fixture.json'};throw}
    $handler=[Net.Http.HttpClientHandler]::new();$handler.UseProxy=$false;$api=[Net.Http.HttpClient]::new($handler);$api.Timeout=[TimeSpan]::FromSeconds(3)
    $receipt.driverObservations=@()
    foreach($phase in @('stop','capture-crash','backend-crash')){
        $initialPort=if($phase -ceq 'stop'){7890}else{[WholeDeviceFixture]::FreeTcpPort()}
        $backend=New-Backend "$phase-initial" $initialPort
        $device="apfull-$($phase.Replace('-','').Substring(0,[Math]::Min(7,$phase.Replace('-','').Length)))-$($nonce.Substring(0,8))"
        $controller=[WholeDeviceFixture]::FreeTcpPort();$secret=[Guid]::NewGuid().ToString('N')
        $configuration=Build-CaptureProfile "$phase-initial" $device $controller $secret $backend.Port
        $directory=New-OwnedDirectory "capture-$phase";$capture=Start-PinnedChild "capture-$phase" $script:captureExe $directory $configuration $false
        Wait-NativeReady $capture $controller $secret
        if((Read-CaptureGate $controller $secret) -cne 'REJECT'){throw 'Fresh capture did not start fail-closed.'}
        $observed=Observe-DefaultCapture $device $phase
        $stage=[ordered]@{phase=$phase;status='FAILED';adapter=$observed.Adapter;routes=$observed.Routes;completeBothFamilyDefaultRoutes=$observed.CompleteDefaultRoutes;driver=$observed.Driver;captureToken=$capture.TokenProof;ordinaryBackendToken=$backend.Child.TokenProof;initialNativeSelection='REJECT';gateActivation=$null;plainSocketProbes=@();portChanges=@();systemDns=$null;loopPrevention=$null}
        $receipt.stages+=$stage
        $stage.gateActivation=Open-VerifiedCaptureGate $controller $secret $backend
        $stage.plainSocketProbes=Probe-DataPlane $observed $backend "$phase-initial"
        $stage.systemDns=Probe-SystemDns $phase
        $loopback=@(Find-NetRoute -RemoteIPAddress '127.0.0.1' | Where-Object {$_.PSObject.Properties.Name -contains 'DestinationPrefix'})
        if($loopback.Count -ne 1 -or $loopback[0].InterfaceIndex -eq $observed.Adapter.Index){throw 'Capture sidecar SOCKS/control loopback selected TUN.'}
        $stage.loopbackBypassObserved=$true
        if($phase -ceq 'stop'){
            $stream=[WholeDeviceStream]::new('203.0.113.7',$fixture.EchoPort,$fixture.Marker)
            if($stream.Source -notin $observed.Addresses){throw 'Persistent plain socket did not originate on the owned TUN.'}
            Wait-Gate 'persistent stream initial native replies' {$stream.RoundTrips -ge 3 -and -not $stream.Failure}
            $streamBefore=$stream.RoundTrips
            foreach($newPort in @(7893,[WholeDeviceFixture]::FreeTcpPort())){
                $next=New-Backend "port-$newPort" $newPort
                $before=$stream.RoundTrips;$compiledReload=Build-CaptureProfile "port-$newPort" $device $controller $secret $newPort
                $reload=Copy-CaptureReloadProfile $compiledReload $directory "port-$newPort"
                $closed=Set-CaptureGate $controller $secret 'REJECT'
                $null=Invoke-NativeApi $controller $secret PUT '/configs?force=true' (@{path=$reload}|ConvertTo-Json -Compress)
                $activated=Open-VerifiedCaptureGate $controller $secret $next
                Wait-Gate "stream continues across backend port $newPort" {$stream.RoundTrips -ge $before+3 -and -not $stream.Failure}
                $sameAdapter=Get-OwnedAdapter $device
                if($sameAdapter.Count -ne 1 -or [string]$sameAdapter[0].InterfaceGuid -cne $observed.Adapter.Guid -or $sameAdapter[0].ifIndex -ne $observed.Adapter.Index){throw 'Backend-port reload replaced the observed TUN adapter.'}
                $nextData=Probe-DataPlane $observed $next "port-$newPort"
                $stage.portChanges+=[ordered]@{from=$backend.Port;to=$newPort;sameTunGuid=$observed.Adapter.Guid;streamRepliesBefore=$before;streamRepliesAfter=$stream.RoundTrips;existingStreamStayedOpen=$true;newConnectionsUsedNewBackend=$true;newConnectionProbes=$nextData;ordinaryBackendToken=$next.Child.TokenProof;closedBeforeReload=$closed;activationAfterIdentity=$activated}
                $backend=$next
            }
            $stage.stream=[ordered]@{plainNativeTcp=$true;source=$stream.Source;before=$streamBefore;after=$stream.RoundTrips;maximumRoundTripMs=$stream.MaximumRoundTripMilliseconds;failure=$stream.Failure;singleSocketNeverReconnected=$true;noApplicationProxyConfigured=$true}
            $stream.Dispose();$stream=$null
            $stage.loopPrevention=Probe-BackendLoopExemption $controller $secret $phase
            # This cold backend has no cached relay IP and no relay hosts entry.
            # All DNS tiers use literal-IP HTTPS with an owned valid IP-SAN leaf.
            # This models the approved encrypted bootstrap without hosts/UDP53;
            # its resolver is loopback, so external-provider behavior is unproven.
            $cold=New-Backend 'cold-hostname' ([WholeDeviceFixture]::FreeTcpPort()) 'named-fixture'
            $compiledColdProfile=Build-CaptureProfile 'cold-hostname' $device $controller $secret $cold.Port
            $coldProfile=Copy-CaptureReloadProfile $compiledColdProfile $directory 'cold-hostname'
            $coldClosed=Set-CaptureGate $controller $secret 'REJECT'
            $null=Invoke-NativeApi $controller $secret PUT '/configs?force=true' (@{path=$coldProfile}|ConvertTo-Json -Compress)
            $coldActivation=Open-VerifiedCaptureGate $controller $secret $cold
            $coldData=Probe-DataPlane $observed $cold 'cold-hostname'
            if("$($cold.RelayName)|1|trusted-tls" -notin $fixture.DnsHits.ToArray()){throw 'Cold ordinary backend did not resolve its new relay hostname through the owned trusted-TLS DoH endpoint.'}
            $stage.hostnameBootstrap=[ordered]@{freshOrdinaryBackend=$true;createdAfterDefaultCapture=$true;relayHostname=$cold.RelayName;relayIpNotStaticallyConfigured=$true;ownedTlsDohLookupObserved=$true;dataPlane=$coldData;bootstrap='literal-IP HTTPS';allDnsTiersEncrypted=$true;plaintextDnsConfigured=$false;hostsMappingConfigured=$false;fixtureResolverIsLoopback=$true;closedBeforeReload=$coldClosed;activationAfterIdentity=$coldActivation;externalProviderCoverage=$false;productionDnsLeakProtectionVerified=$false}
            $backend=$cold
            $stage.closedBeforeStop=Set-CaptureGate $controller $secret 'REJECT'
            $null=Invoke-NativeApi $controller $secret PATCH '/configs' '{"tun":{"enable":false}}'
            Assert-CaptureAbsent $observed.Adapter $phase
            if($capture.Process.HasExited){throw 'Stop did not remove routes/adapter while capture process remained alive.'}
            Stop-PinnedChild $capture
            $stage.loopPrevention=Complete-BackendLoopExemption $stage.loopPrevention $capture
        }elseif($phase -ceq 'capture-crash'){
            Stop-PinnedChild $capture
            Assert-CaptureAbsent $observed.Adapter $phase
        }else{
            Stop-PinnedChild $backend.Child
            # The fixture supervisor must close the actual native selector as its
            # first operation after owned backend loss; a UI paused label cannot
            # prove fail-closed forwarding behavior.
            $closedOnLoss=Set-CaptureGate $controller $secret 'REJECT'
            $routesStillCapture=@(Find-NetRoute -RemoteIPAddress '203.0.113.7' | Where-Object {$_.PSObject.Properties.Name -contains 'DestinationPrefix'})
            if($routesStillCapture.Count -ne 1 -or $routesStillCapture[0].InterfaceIndex -ne $observed.Adapter.Index){throw 'Backend crash silently bypassed still-active capture route.'}
            $failedAsExpected=$false
            $failedMarker="$($fixture.Marker)|backend-crash-should-fail"
            try{$null=[WholeDeviceFixture]::NativeTcp('203.0.113.7',$fixture.EchoPort,$failedMarker,$fixture.Marker)}catch{$failedAsExpected=$true}
            if(-not $failedAsExpected){throw 'Backend-crash marker unexpectedly succeeded.'}
            if($failedMarker -in $fixture.TcpHits.ToArray() -or (Read-CaptureGate $controller $secret) -cne 'REJECT'){throw 'Backend-crash native rejection evidence differs.'}
            $stage.backendCrash=[ordered]@{backendOnlyTerminated=$true;nativeGateImmediatelyClosed=$closedOnLoss;captureRouteStayedActive=$true;newPlainConnectionFailed=$true;ownedEchoMarkerAbsent=$true;fixtureSupervisorDisabledCapture=$true;productionBrokerCoverage=$false}
            $null=Invoke-NativeApi $controller $secret PATCH '/configs' '{"tun":{"enable":false}}'
            Assert-CaptureAbsent $observed.Adapter $phase
            Stop-PinnedChild $capture
        }
        foreach($child in @($ownedChildren | Where-Object {$_.Phase.StartsWith('backend-') -and -not $_.Process.HasExited})){Stop-PinnedChild $child}
        $stage.status='PASS'
    }
    if($receipt.stages.Count -ne 3 -or @($receipt.stages | Where-Object status -ne 'PASS').Count -ne 0 -or $receipt.cleanup.Count -ne 3 -or $receipt.stages[0].portChanges.Count -ne 2 -or $fixture.Errors.Count -ne 0){throw 'Complete full-route/system-DNS/port-switch/Stop/Crash acceptance missing.'}
    $receipt.defaultRouteCoverage=$true;$receipt.systemResolverCoverage=$true;$receipt.status='PASS'
}catch{$failure=$_;$receipt.errors+=$_.Exception.Message}
finally{
    if($null -ne $stream){try{$stream.Dispose()}catch{$receipt.errors+='stream cleanup failed';$receipt.status='FAILED'}}
    foreach($child in $ownedChildren){try{Stop-PinnedChild $child}catch{$receipt.errors+='owned child cleanup failed';$receipt.status='FAILED'}}
    if($null -ne ('RestrictedBackend' -as [type])){
        try{$receipt.ownedDesktopCleanup=[RestrictedBackend]::CloseOwnedDesktop()}
        catch{
            $code='OWNED_DESKTOP_CLEANUP_UNVERIFIED';$exception=$_.Exception
            while($null -ne $exception){if($exception.Message -cmatch '^OWNED_[A-Z0-9_]{1,100}$'){$code=$exception.Message;break};$exception=$exception.InnerException}
            $receipt.ownedDesktopCleanup=[ordered]@{state='failed';code=$code};$receipt.errors+='owned noninteractive desktop cleanup failed';$receipt.status='FAILED'
        }
    }
    foreach($adapter in $ownedAdapters){try{if(@(Get-NetAdapter -IncludeHidden | Where-Object {[string]$_.InterfaceGuid -eq $adapter.Guid}).Count -or @(Get-NetRoute -PolicyStore ActiveStore | Where-Object InterfaceIndex -eq $adapter.Index).Count){$receipt.errors+='residual owned TUN adapter/routes';$receipt.status='FAILED'}}catch{$receipt.errors+='owned adapter cleanup observation failed';$receipt.status='FAILED'}}
    if($null -ne $fixture){try{$fixture.Dispose()}catch{$receipt.errors+='fixture socket/task cleanup failed';$receipt.status='FAILED'};Write-Json 'fixture.json' @{tcpHits=$fixture.TcpHits.ToArray();udpHits=$fixture.UdpHits.ToArray();dnsHits=$fixture.DnsHits.ToArray();socksHits=$fixture.SocksHits.ToArray();deniedBackgroundConnections=$fixture.DeniedBackgroundConnections;deniedBackgroundDns=$fixture.DeniedBackgroundDns;errors=$fixture.Errors.ToArray();tlsDiagnostics=$fixture.TlsDiagnostics.ToArray()}}
    if($null -ne $api){$api.Dispose()}
    if($ownedRootCleanupEligible){
        $store=[Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
        try{
            $store.Open('ReadWrite');$matches=@($store.Certificates | Where-Object Thumbprint -ceq $ownedRootThumbprint)
            if($matches.Count -gt 1){throw 'Exact owned CA identity is ambiguous; refusing trust-store removal.'}
            if($matches.Count -eq 1){if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($matches[0].RawData)).ToLowerInvariant() -cne $ownedRootSha){throw 'Exact owned CA identity changed; refusing trust-store removal.'};$store.Remove($matches[0])}
            if(@($store.Certificates | Where-Object Thumbprint -ceq $ownedRootThumbprint).Count){throw 'Owned CA remained after removal.'}
            $receipt.certificate.removed=$true
        }catch{$receipt.errors+='owned temporary CA cleanup failed';$receipt.status='FAILED'}finally{$store.Dispose()}
    }
    foreach($value in @($leafCertificate,$rootCertificate,$leafKey,$rootKey)){if($null -ne $value){$value.Dispose()}}
    if($null -ne $ownedLeafKey){
        try{$receipt.ownedLeafKey=$ownedLeafKey.CloseAndDelete()}
        catch{$receipt.ownedLeafKey=$ownedLeafKey.Proof();$receipt.ownedLeafKey['cleanupError']=[FixtureTlsDiagnostic]::Describe('key','cleanup',$_.Exception,$null);$receipt.errors+='owned leaf CNG key cleanup failed';$receipt.status='FAILED'}
    }
    if($null -ne $baseline){try{Assert-HostInvariant}catch{$receipt.errors+='preexisting default-route/DNS invariant was not restored';$receipt.status='FAILED'}}
    $receipt.finishedAt=[DateTime]::UtcNow.ToString('o');Write-Json 'receipt.json' $receipt
    Write-Output ($receipt|ConvertTo-Json -Depth 30)
}
if($null -ne $failure){throw $failure}
if($receipt.status -cne 'PASS'){throw 'Whole-device native fixture failed a data-plane, privilege or cleanup gate.'}
