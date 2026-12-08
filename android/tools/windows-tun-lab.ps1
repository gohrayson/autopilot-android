# Source-only lab. NEVER invoke on a workstation or a self-hosted runner.
# The canonical workflow is android/ci/windows-tun-lab.yml; see docs/WINDOWS_TUN_LAB_PLAN.md.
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
$prefixes = @('203.0.113.0/24', '2001:db8::/64')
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
$lab = [IO.Path]::GetFullPath((Join-Path $tempRoot "autopilot-windows-tun-$nonce"))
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
    if (-not [string]::Equals([IO.Path]::GetFullPath($PSCommandPath), (Join-Path $workspace 'android/tools/windows-tun-lab.ps1'), [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Only the canonical android/tools/windows-tun-lab.ps1 may run.'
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
                $null = $request.Headers.TryAddWithoutValidation('User-Agent', 'Autopilot-scoped-TUN-lab')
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
            $null = $request.Headers.TryAddWithoutValidation('User-Agent', 'Autopilot-scoped-TUN-lab')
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

$receipt = [ordered]@{
    schema = 1; status = 'FAILED'; scope = 'reserved-prefix Windows TUN fixture only'; pins = $pins
    nativeStack = 'mips'
    runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; commit = $env:GITHUB_SHA
    runnerImage = $env:ImageOS; runnerImageVersion = $env:ImageVersion; startedAt = [DateTime]::UtcNow.ToString('o')
    defaultRouteCoverage = $false; hostDnsConfigurationCoverage = $false; productionBrokerCoverage = $false
    stages = @(); cleanup = @(); errors = @(); driverObservations = @()
}
$ownedChildren = [Collections.Generic.List[object]]::new()
$ownedRoutes = [Collections.Generic.List[object]]::new()
$ownedAdapters = [Collections.Generic.List[object]]::new()
$fixture = $null
$api = $null
$baseline = $null
$failure = $null
$signedPackageProof = $null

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
function Start-OwnedCore([string]$Phase, [string]$ConfigPath) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $script:coreExe
    $psi.WorkingDirectory = $lab
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    foreach ($arg in @('-d', $lab, '-f', (Assert-LabPath $ConfigPath))) { $null = $psi.ArgumentList.Add($arg) }
    # Child-only switch exercises IPv6 inside the fixture even if the hosted NIC has no global IPv6.
    $psi.Environment['SKIP_SYSTEM_IPV6_CHECK'] = '1'
    $null = $psi.Environment.Remove('GH_TOKEN'); $null = $psi.Environment.Remove('GITHUB_TOKEN')
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $psi
    if (-not $process.Start()) { throw 'Native process did not start.' }
    $child = [pscustomobject]@{ Process = $process; Phase = $Phase; Started = $process.StartTime.ToUniversalTime();
        Stdout = $process.StandardOutput.ReadToEndAsync(); Stderr = $process.StandardError.ReadToEndAsync(); Logged = $false }
    $ownedChildren.Add($child)
    return $child
}
function Stop-OwnedChild($Child) {
    $p = $Child.Process
    if (-not $p.HasExited) {
        $identity = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)"
        if ($null -eq $identity -or $identity.ParentProcessId -ne $PID -or
            -not [string]::Equals($identity.ExecutablePath, $script:coreExe, [StringComparison]::OrdinalIgnoreCase) -or
            [Math]::Abs(($identity.CreationDate.ToUniversalTime() - $Child.Started).TotalSeconds) -gt 2) { throw 'Owned-child identity mismatch; refusing termination.' }
        $p.Kill($false)
        if (-not $p.WaitForExit(10000)) { throw 'Owned native child failed to terminate.' }
    }
    if (-not $Child.Logged) {
        if (-not $Child.Stdout.Wait(5000) -or -not $Child.Stderr.Wait(5000)) { throw 'Native log capture timeout.' }
        [IO.File]::WriteAllText((Assert-LabPath (Join-Path $results "$($Child.Phase)-core.log")), $Child.Stdout.Result + "`n" + $Child.Stderr.Result)
        $Child.Logged = $true
    }
}
function Invoke-CoreApi([string]$Method, [string]$Resource, [string]$Body = '') {
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($Method), "http://127.0.0.1:$script:controllerPort$Resource")
    try {
        $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $script:controllerSecret)
        if ($Body) { $request.Content = [Net.Http.StringContent]::new($Body, [Text.Encoding]::UTF8, 'application/json') }
        $response = $api.SendAsync($request).GetAwaiter().GetResult()
        try { $null = $response.EnsureSuccessStatusCode(); return $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() }
        finally { $response.Dispose() }
    } finally { $request.Dispose() }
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
        $seen = @{}; $normalized = @()
        foreach ($file in @($files | Sort-Object file)) {
            if ($file.file -cnotmatch '^[a-z0-9][a-z0-9._/-]{0,200}$' -or $file.file.Contains('..') -or $seen.ContainsKey($file.file) -or
                $file.sha256 -cnotmatch '^[a-f0-9]{64}$' -or ($file.sizeBytes -isnot [long] -and $file.sizeBytes -isnot [int]) -or
                $file.sizeBytes -le 0 -or $file.sizeBytes -gt 16MB) { return $null }
            $seen[$file.file] = $true
            if ($file.file -match '\.(cat|sys)$' -and ($file.signatureStatus -cne 'Valid' -or
                $file.signerThumbprint -notmatch '^[a-fA-F0-9]{40}$' -or $file.signerSubject -notmatch 'Microsoft Windows Hardware Compatibility Publisher')) { return $null }
            $normalized += [ordered]@{ file = $file.file; sizeBytes = $file.sizeBytes; sha256 = $file.sha256;
                signatureStatus = $file.signatureStatus; signerThumbprint = $file.signerThumbprint; signerSubject = $file.signerSubject }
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
        if (-not (Test-SignedPackageContinuity $Binding $Package $PreviousProof)) { throw 'Current exact PnP instance did not bind the unchanged signed Stop driver package.' }
        return [ordered]@{ signed = $true; signer = $PreviousProof.signedDriver.Signer; version = $Binding.Version; provider = $Binding.Provider;
            pnpInstanceId = $Binding.InstanceId; infName = $Binding.InfName; proofMethod = 'exact-current-PnP-plus-unchanged-signed-Stop-package';
            priorSignedPnpInstanceId = $PreviousProof.binding.InstanceId; currentWmiRows = 0; packageProof = $Package }
    }
    return $null
}
function Assert-LabAcceptance($Receipt, [int]$UnexpectedFixtureEvents) {
    if ($Receipt.nativeStack -cne 'mips' -or $Receipt.stages.Count -ne 2 -or $Receipt.cleanup.Count -ne 2 -or $UnexpectedFixtureEvents -ne 0) {
        throw 'Complete Stop and Crash Mips data-plane/cleanup evidence is required.'
    }
    foreach ($phase in @('stop', 'crash')) {
        $stages = @($Receipt.stages | Where-Object { $_.phase -ceq $phase })
        $cleanup = @($Receipt.cleanup | Where-Object { $_.phase -ceq $phase })
        if ($stages.Count -ne 1 -or $cleanup.Count -ne 1) { throw 'Missing or duplicate Stop/Crash stage.' }
        $stage = $stages[0]
        if ($stage.status -cne 'PASS' -or $stage.driver.signed -isnot [bool] -or -not $stage.driver.signed -or
            $stage.loopbackBypassObserved -isnot [bool] -or -not $stage.loopbackBypassObserved -or $stage.probes.Count -ne 2 -or
            $stage.observedRoutes.Count -ne 2) { throw 'Stage lacks signed driver, native families, loopback or route proof.' }
        foreach ($family in @('v4', 'v6')) {
            $probes = @($stage.probes | Where-Object { $_.family -ceq $family })
            if ($probes.Count -ne 1) { throw 'Missing or duplicate native address family.' }
            $probe = $probes[0]
            $source = if ($family -ceq 'v4') { '203.0.113.1' } else { '2001:db8::1' }
            $dnsType = if ($family -ceq 'v4') { 1 } else { 28 }
            foreach ($flag in @('tcp', 'udp', 'dns', 'nativeSocket')) {
                if ($probe.$flag -isnot [bool] -or -not $probe.$flag) { throw 'Native TCP/UDP/DNS family evidence is incomplete.' }
            }
            if ($probe.tcpSource -cne $source -or $probe.udpSource -cne $source -or $probe.dnsSource -cne $source -or $probe.dnsType -ne $dnsType) { throw 'Native socket source or DNS record family differs.' }
        }
        foreach ($prefix in @('203.0.113.0/24', '2001:db8::/64')) {
            $routes = @($stage.observedRoutes | Where-Object { $_.Prefix -ceq $prefix })
            $nextHop = if ($prefix -ceq '203.0.113.0/24') { '0.0.0.0' } else { '::' }
            if ($routes.Count -ne 1 -or $routes[0].Guid -cne $stage.adapter.Guid -or $routes[0].Index -ne $stage.adapter.Index -or
                $routes[0].Name -cne $stage.adapter.Name -or $routes[0].NextHop -cne $nextHop -or $routes[0].Cleaned -isnot [bool] -or -not $routes[0].Cleaned) { throw 'Exact owned scoped route cleanup evidence differs.' }
        }
        foreach ($flag in @('adapterAbsent', 'ownedRoutesAbsent', 'defaultRouteUnchanged', 'hostDnsUnchanged')) {
            if ($cleanup[0].$flag -isnot [bool] -or -not $cleanup[0].$flag) { throw 'Stop/Crash cleanup or host invariant is incomplete.' }
        }
    }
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
function Remove-OwnedRoutes {
    foreach ($route in $ownedRoutes) {
        if ($route.Cleaned) { continue }
        if ($route.Prefix -notin $prefixes) { throw 'Route cleanup prefix guard failed.' }
        $remaining = @(Get-NetRoute -PolicyStore ActiveStore |
            Where-Object { $_.InterfaceIndex -eq $route.Index -and $_.DestinationPrefix -ceq $route.Prefix -and $_.NextHop -ceq $route.NextHop })
        if ($remaining.Count) {
            $adapter = @(Get-NetAdapter -IncludeHidden | Where-Object { [string]$_.InterfaceGuid -eq $route.Guid })
            if ($adapter.Count -ne 1 -or $adapter[0].ifIndex -ne $route.Index -or $adapter[0].Name -cne $route.Name) { throw 'Owned-route interface identity mismatch; refusing removal.' }
            foreach ($item in $remaining) { $item | Remove-NetRoute -Confirm:$false }
        }
        $route.Cleaned = $true
    }
}
function Assert-CleanStage($Adapter, [string]$Phase) {
    Wait-Gate "$Phase owned interface removal" { @(Get-NetAdapter -IncludeHidden | Where-Object { [string]$_.InterfaceGuid -eq $Adapter.Guid }).Count -eq 0 }
    foreach ($prefix in $prefixes) {
        if (@(Get-NetRoute -PolicyStore ActiveStore -ErrorAction Stop | Where-Object { $_.InterfaceIndex -eq $Adapter.Index -and $_.DestinationPrefix -ceq $prefix }).Count) {
            throw "$Phase left owned route $prefix"
        }
    }
    Assert-HostInvariant
    $receipt.cleanup += [ordered]@{ phase = $Phase; adapterAbsent = $true; ownedRoutesAbsent = $true; defaultRouteUnchanged = $true; hostDnsUnchanged = $true }
}

try {
    $receipt.windowsCommandProviders = Initialize-LabWindowsModules
    $script:baselineInterfaceIndexes = @(Get-NetAdapter -IncludeHidden | ForEach-Object { $_.ifIndex })
    $baseline = Get-HostInvariant
    foreach ($prefix in $prefixes) {
        if (@(Get-NetRoute -PolicyStore ActiveStore | Where-Object { $_.DestinationPrefix -ceq $prefix }).Count) { throw "Fixture prefix already routed: $prefix" }
    }
    $wintunZip = Join-Path $lab 'wintun.zip'
    $script:coreExe = Join-Path $lab 'mihomo.exe'
    $referenceDll = Join-Path $lab 'wintun-reference.dll'
    $receipt.nativeInputProvenance = Receive-HostedNativeCore $script:coreExe
    Receive-PinnedArchive $pins.wintunUrl $wintunZip $pins.wintunArchiveSha256
    Expand-OnlyEntry $wintunZip 'wintun/bin/amd64/wintun.dll' $referenceDll
    $signature = Get-AuthenticodeSignature -LiteralPath $referenceDll
    if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or $signature.SignerCertificate.Subject -notmatch 'WireGuard') {
        throw 'Official Wintun reference DLL Authenticode validation failed; nothing will be loaded.'
    }

    # All fixture code is compiled ONLY after the disposable-runner guards and byte checks.
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Collections.Concurrent;

public sealed class TunLabFixture : IDisposable {
    public readonly string Marker;
    public readonly ConcurrentQueue<string> TcpHits = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> UdpHits = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> DnsHits = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> Unexpected = new ConcurrentQueue<string>();
    readonly CancellationTokenSource cancel = new CancellationTokenSource(TimeSpan.FromMinutes(8));
    readonly ConcurrentBag<IDisposable> sockets = new ConcurrentBag<IDisposable>();
    readonly ConcurrentBag<Task> tasks = new ConcurrentBag<Task>();
    readonly TcpListener echoTcp, socksTcp;
    readonly UdpClient echoUdp, socksUdp, dnsUdp;
    public int EchoPort { get { return ((IPEndPoint)echoTcp.LocalEndpoint).Port; } }
    public int SocksPort { get { return ((IPEndPoint)socksTcp.LocalEndpoint).Port; } }
    public int DnsPort { get { return ((IPEndPoint)dnsUdp.Client.LocalEndPoint).Port; } }
    public TunLabFixture(string marker) {
        Marker = marker;
        echoTcp = new TcpListener(IPAddress.Loopback, 0); echoTcp.Start();
        socksTcp = new TcpListener(IPAddress.Loopback, 0); socksTcp.Start();
        echoUdp = new UdpClient(new IPEndPoint(IPAddress.Loopback, EchoPort));
        socksUdp = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        dnsUdp = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        sockets.Add(echoUdp); sockets.Add(socksUdp); sockets.Add(dnsUdp);
        tasks.Add(Accept(echoTcp, Echo)); tasks.Add(Accept(socksTcp, Socks));
        tasks.Add(EchoDatagrams()); tasks.Add(SocksDatagrams()); tasks.Add(DnsDatagrams());
    }
    static byte[] Read(Stream s, int count) {
        var b = new byte[count]; int n = 0;
        while(n < count) { int got = s.Read(b,n,count-n); if(got == 0) throw new EndOfStreamException(); n += got; }
        return b;
    }
    static byte[] Line(Stream s) {
        using(var b = new MemoryStream()) {
            for(int i=0;i<1024;i++) { int v=s.ReadByte(); if(v<0) throw new EndOfStreamException(); b.WriteByte((byte)v); if(v==10) return b.ToArray(); }
            throw new IOException("Fixture line too long");
        }
    }
    async Task Accept(TcpListener listener, Action<TcpClient> handle) {
        try { while(!cancel.IsCancellationRequested) {
            var c = await listener.AcceptTcpClientAsync(cancel.Token); sockets.Add(c);
            tasks.Add(Task.Run(() => { using(c) { try { c.ReceiveTimeout=5000; c.SendTimeout=5000; handle(c); }
                catch(Exception e) { if(!cancel.IsCancellationRequested && !(e is EndOfStreamException)) Unexpected.Enqueue("tcp:"+e.GetType().Name); } } }));
        } } catch(OperationCanceledException) {} catch(ObjectDisposedException) {}
    }
    void Echo(TcpClient c) {
        if(!IPAddress.IsLoopback(((IPEndPoint)c.Client.RemoteEndPoint).Address)) throw new IOException("Nonloopback echo");
        var payload=Line(c.GetStream()); var text=Encoding.ASCII.GetString(payload);
        TcpHits.Enqueue(text.TrimEnd('\n')); var response=Encoding.ASCII.GetBytes(Marker+"|"+text);
        c.GetStream().Write(response,0,response.Length);
    }
    static byte[] Reply(int port) { return new byte[]{5,0,0,1,127,0,0,1,(byte)(port>>8),(byte)port}; }
    bool Allowed(IPAddress ip, int port) { return port==EchoPort && (ip.Equals(IPAddress.Parse("203.0.113.7")) || ip.Equals(IPAddress.Parse("2001:db8::7"))); }
    void Socks(TcpClient c) {
        var s=c.GetStream(); var hello=Read(s,2); if(hello[0]!=5 || hello[1]==0) throw new IOException("SOCKS greeting");
        if(!Read(s,hello[1]).Contains((byte)0)) throw new IOException("SOCKS auth"); s.Write(new byte[]{5,0},0,2);
        var h=Read(s,4); if(h[0]!=5 || h[2]!=0 || (h[3]!=1 && h[3]!=4)) throw new IOException("SOCKS header");
        var address=Read(s,h[3]==1?4:16); var p=Read(s,2); int port=(p[0]<<8)|p[1];
        if(h[1]==3) {
            var r=Reply(((IPEndPoint)socksUdp.Client.LocalEndPoint).Port); s.Write(r,0,r.Length);
            // Keep the UDP-associate control connection alive; shutdown closes this owned socket.
            c.ReceiveTimeout=0;
            try { while(!cancel.IsCancellationRequested && s.ReadByte()!=-1) {} }
            catch(IOException) { /* A core Stop/crash can reset its association; no destination was forwarded. */ }
        } else if(h[1]==1 && Allowed(new IPAddress(address),port)) {
            using(var target=new TcpClient(AddressFamily.InterNetwork)) {
                target.ReceiveTimeout=5000; target.SendTimeout=5000;
                if(!target.ConnectAsync(IPAddress.Loopback,EchoPort).Wait(5000)) throw new TimeoutException("Loopback echo connect");
                var r=Reply(EchoPort); s.Write(r,0,r.Length); var payload=Line(s);
                target.GetStream().Write(payload,0,payload.Length); var answer=Line(target.GetStream()); s.Write(answer,0,answer.Length);
            }
        } else { Unexpected.Enqueue("SOCKS denied owned-fixture mismatch"); s.Write(new byte[]{5,2,0,1,0,0,0,0,0,0},0,10); }
    }
    async Task EchoDatagrams() {
        try { while(!cancel.IsCancellationRequested) {
            var d=await echoUdp.ReceiveAsync(cancel.Token); if(!IPAddress.IsLoopback(d.RemoteEndPoint.Address)) { Unexpected.Enqueue("nonloopback UDP"); continue; }
            var text=Encoding.ASCII.GetString(d.Buffer); UdpHits.Enqueue(text);
            var reply=Encoding.ASCII.GetBytes(Marker+"|"+text); await echoUdp.SendAsync(reply,reply.Length,d.RemoteEndPoint);
        } } catch(OperationCanceledException) {} catch(ObjectDisposedException) {}
    }
    async Task SocksDatagrams() {
        try { while(!cancel.IsCancellationRequested) {
            var d=await socksUdp.ReceiveAsync(cancel.Token); var b=d.Buffer;
            if(!IPAddress.IsLoopback(d.RemoteEndPoint.Address) || b.Length<10 || b[0]!=0 || b[1]!=0 || b[2]!=0 || (b[3]!=1 && b[3]!=4)) { Unexpected.Enqueue("bad SOCKS UDP"); continue; }
            int n=b[3]==1?4:16, end=6+n;
            if(b.Length<end || !Allowed(new IPAddress(b.Skip(4).Take(n).ToArray()),(b[end-2]<<8)|b[end-1])) { Unexpected.Enqueue("SOCKS UDP denied"); continue; }
            using(var target=new UdpClient(AddressFamily.InterNetwork)) {
                target.Client.ReceiveTimeout=5000; target.Connect(IPAddress.Loopback,EchoPort);
                var payload=b.Skip(end).ToArray(); target.Send(payload,payload.Length);
                IPEndPoint remote=null; var echo=target.Receive(ref remote);
                var answer=b.Take(end).Concat(echo).ToArray(); await socksUdp.SendAsync(answer,answer.Length,d.RemoteEndPoint);
            }
        } } catch(OperationCanceledException) {} catch(ObjectDisposedException) {}
          catch(Exception e) { Unexpected.Enqueue("udp:"+e.GetType().Name); }
    }
    async Task DnsDatagrams() {
        try { while(!cancel.IsCancellationRequested) {
            var d=await dnsUdp.ReceiveAsync(cancel.Token); var q=d.Buffer; int pos=12; var labels=new System.Collections.Generic.List<string>();
            if(!IPAddress.IsLoopback(d.RemoteEndPoint.Address) || q.Length<17 || q[4]!=0 || q[5]!=1) throw new IOException("DNS header");
            while(pos<q.Length && q[pos]!=0) { int size=q[pos++]; if(size>63 || pos+size>=q.Length) throw new IOException("DNS label"); labels.Add(Encoding.ASCII.GetString(q,pos,size)); pos+=size; }
            pos++; if(pos+4>q.Length) throw new IOException("DNS tail"); int type=(q[pos]<<8)|q[pos+1];
            string name=String.Join(".",labels); if(!name.EndsWith(".autopilot.test",StringComparison.Ordinal) || (type!=1 && type!=28)) throw new IOException("DNS name/type");
            DnsHits.Enqueue(name+"|"+type);
            var ip=IPAddress.Parse(type==1?"203.0.113.7":"2001:db8::7").GetAddressBytes();
            var head=new byte[]{q[0],q[1],0x81,0x80,0,1,0,1,0,0,0,0};
            var answer=new byte[]{0xc0,0x0c,0,(byte)type,0,1,0,0,0,0,0,(byte)ip.Length};
            var reply=head.Concat(q.Skip(12).Take(pos+4-12)).Concat(answer).Concat(ip).ToArray();
            await dnsUdp.SendAsync(reply,reply.Length,d.RemoteEndPoint);
        } } catch(OperationCanceledException) {} catch(ObjectDisposedException) {}
          catch(Exception e) { Unexpected.Enqueue("dns:"+e.GetType().Name); }
    }
    public static bool ContainsEmbeddedDll(string exe, string dll) {
        var hay=File.ReadAllBytes(exe); var needle=File.ReadAllBytes(dll);
        for(int i=0;i<=hay.Length-needle.Length;i++) {
            if(hay[i]!=needle[0] || hay[i+1]!=needle[1]) continue;
            int j=2; while(j<needle.Length && hay[i+j]==needle[j]) j++;
            if(j==needle.Length) return true;
        }
        return false;
    }
    public static int FreeTcpPort() { var l=new TcpListener(IPAddress.Loopback,0); l.Start(); int p=((IPEndPoint)l.LocalEndpoint).Port; l.Stop(); return p; }
    public static string NativeTcp(string address, int port, string payload, string marker) {
        var ip=IPAddress.Parse(address); using(var c=new TcpClient(ip.AddressFamily)) {
            c.ReceiveTimeout=5000; c.SendTimeout=5000;
            if(!c.ConnectAsync(ip,port).Wait(5000)) throw new TimeoutException("Native TCP");
            var source=((IPEndPoint)c.Client.LocalEndPoint).Address.ToString(); var b=Encoding.ASCII.GetBytes(payload+"\n");
            c.GetStream().Write(b,0,b.Length); var answer=Encoding.ASCII.GetString(Line(c.GetStream()));
            if(answer!=marker+"|"+payload+"\n") throw new IOException("TCP marker mismatch"); return source;
        }
    }
    public static string NativeUdp(string address, int port, string payload, string marker) {
        var ip=IPAddress.Parse(address); using(var c=new UdpClient(ip.AddressFamily)) {
            c.Client.ReceiveTimeout=5000; c.Connect(ip,port); var b=Encoding.ASCII.GetBytes(payload); c.Send(b,b.Length);
            var source=((IPEndPoint)c.Client.LocalEndPoint).Address.ToString(); IPEndPoint remote=null; var answer=c.Receive(ref remote);
            if(!remote.Address.Equals(ip) || remote.Port!=port || Encoding.ASCII.GetString(answer)!=marker+"|"+payload) throw new IOException("UDP marker mismatch"); return source;
        }
    }
    public static string NativeDns(string address, string name, int type) {
        var ip=IPAddress.Parse(address); var q=new System.Collections.Generic.List<byte>(new byte[]{0x6a,0x71,1,0,0,1,0,0,0,0,0,0});
        foreach(var label in name.Split('.')) { var l=Encoding.ASCII.GetBytes(label); q.Add((byte)l.Length); q.AddRange(l); }
        q.AddRange(new byte[]{0,0,(byte)type,0,1}); var packet=q.ToArray();
        using(var c=new UdpClient(ip.AddressFamily)) {
            c.Client.ReceiveTimeout=5000; c.Connect(ip,53); c.Send(packet,packet.Length);
            string source=((IPEndPoint)c.Client.LocalEndPoint).Address.ToString(); IPEndPoint remote=null; var b=c.Receive(ref remote);
            var expected=IPAddress.Parse(type==1?"203.0.113.7":"2001:db8::7").GetAddressBytes();
            if(!remote.Address.Equals(ip) || remote.Port!=53 || b.Length<packet.Length+12+expected.Length || b[0]!=0x6a || b[1]!=0x71 || (b[3]&15)!=0 || b[6]!=0 || b[7]!=1 || !b.Skip(b.Length-expected.Length).SequenceEqual(expected)) throw new IOException("DNS answer mismatch");
            return source;
        }
    }
    public void Dispose() {
        cancel.Cancel(); echoTcp.Stop(); socksTcp.Stop(); foreach(var s in sockets) s.Dispose();
        if(!Task.WaitAll(tasks.ToArray(),10000)) throw new TimeoutException("Fixture socket/task cleanup"); cancel.Dispose();
    }
}
'@
    # sing-tun v0.4.27 embeds its DLL and loads it from memory. A side-by-side DLL
    # would NOT replace it. Demand an exact embedded copy of the verified reference.
    if (-not [TunLabFixture]::ContainsEmbeddedDll($script:coreExe, $referenceDll)) { throw 'Embedded Wintun differs from the signed 0.14.1 reference; driver provenance gate failed.' }
    $receipt.driverProvenance = [ordered]@{ embeddedDllEqualsOfficialSignedReference = $true; referenceDllSha256 = Get-Sha $referenceDll;
        authenticode = [string]$signature.Status; signer = $signature.SignerCertificate.Subject; signerThumbprint = $signature.SignerCertificate.Thumbprint }
    $fixture = [TunLabFixture]::new("AUTOPILOT_WINDOWS_TUN_$nonce")
    $handler = [Net.Http.HttpClientHandler]::new(); $handler.UseProxy = $false
    $api = [Net.Http.HttpClient]::new($handler); $api.Timeout = [TimeSpan]::FromSeconds(2)

    foreach ($phase in @('stop', 'crash')) {
        $name = "aptun-$phase-$($nonce.Substring(0,8))"
        if ((Get-OwnedAdapter $name).Count) { throw 'Fixture adapter name already exists.' }
        $script:controllerPort = [TunLabFixture]::FreeTcpPort()
        $script:controllerSecret = [Guid]::NewGuid().ToString('N')
        $config = [ordered]@{
            'mixed-port' = 0; port = 0; 'socks-port' = 0; 'allow-lan' = $false; mode = 'rule'; ipv6 = $true
            'log-level' = 'debug'; 'find-process-mode' = 'off'; 'geo-auto-update' = $false
            'external-controller' = "127.0.0.1:$controllerPort"; secret = $controllerSecret
            profile = @{ 'store-selected' = $false; 'store-fake-ip' = $false }
            tun = @{ enable = $true; device = $name; stack = 'mips'; 'auto-route' = $false; 'auto-redirect' = $false;
                'strict-route' = $false; 'auto-detect-interface' = $false; mtu = 1400; 'inet6-address' = @('2001:db8::1/126');
                'dns-hijack' = @('udp://203.0.113.53:53', 'udp://[2001:db8::53]:53') }
            # Keep the adapter's automatic connected /30 distinct from our explicit /24
            # test route. Otherwise New-NetRoute collides with Windows' connected route.
            dns = @{ enable = $true; ipv6 = $true; 'enhanced-mode' = 'redir-host'; 'fake-ip-range' = '203.0.113.1/30';
                'use-hosts' = $false; 'use-system-hosts' = $false; 'respect-rules' = $false;
                'default-nameserver' = @('127.0.0.1'); nameserver = @("udp://127.0.0.1:$($fixture.DnsPort)") }
            proxies = @(@{ name = 'OWNED_FIXTURE'; type = 'socks5'; server = '127.0.0.1'; port = $fixture.SocksPort; udp = $true })
            rules = @('IP-CIDR,203.0.113.7/32,OWNED_FIXTURE,no-resolve', 'IP-CIDR6,2001:db8::7/128,OWNED_FIXTURE,no-resolve', 'MATCH,REJECT')
        }
        $configPath = Assert-LabPath (Join-Path $lab "$phase-config.json")
        [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12))
        $child = Start-OwnedCore $phase $configPath
        Wait-Gate "$phase native controller" {
            if ($child.Process.HasExited) { throw 'Core exited before readiness; kernel/driver/config gate failed.' }
            try { $version = Invoke-CoreApi GET '/version' | ConvertFrom-Json; return $version.version -ceq $pins.version } catch [Net.Http.HttpRequestException] { return $false } catch [Threading.Tasks.TaskCanceledException] { return $false }
        }
        Wait-Gate "$phase TUN adapter Up" { $a = Get-OwnedAdapter $name; $a.Count -eq 1 -and $a[0].Status -eq 'Up' }
        $a = (Get-OwnedAdapter $name)[0]
        $adapter = [pscustomobject]@{ Name = $name; Index = [int]$a.ifIndex; Guid = [string]$a.InterfaceGuid; Pnp = [string]$a.PnPDeviceID }
        $ownedAdapters.Add($adapter)
        Wait-Gate "$phase TUN addresses usable after duplicate-address detection" {
            $usable = @(Get-NetIPAddress -InterfaceIndex $adapter.Index | Where-Object { $_.AddressState -eq 'Preferred' } | ForEach-Object { $_.IPAddress })
            '203.0.113.1' -in $usable -and '2001:db8::1' -in $usable
        }
        $addresses = @(Get-NetIPAddress -InterfaceIndex $adapter.Index | ForEach-Object { $_.IPAddress })
        if ('203.0.113.1' -notin $addresses -or '2001:db8::1' -notin $addresses) { throw 'TUN did not receive both fixture-family addresses.' }
        # A new instance can be live while Win32_PnPSignedDriver still has no row.
        # Exact current PnP binding + fresh signed package bytes can establish
        # Crash readiness against the signed package already observed at Stop.
        # A present unsigned, foreign or changed row is never a fallback case.
        $driverObservation = [ordered]@{ phase = $phase; adapterPnpDeviceId = $adapter.Pnp;
            exactIdentityRequired = $true; signatureRequired = $true; providerRequired = 'WireGuard';
            identityComparison = 'OrdinalIgnoreCase';
            attempts = @(); status = 'FAILED' }
        $receipt.driverObservations += $driverObservation
        $driverWait = [Diagnostics.Stopwatch]::StartNew()
        $drivers = @()
        $driverReady = $null
        $pnpFilterValue = $adapter.Pnp.Replace('\', '\\').Replace("'", "\'")
        do {
            # Query only the owned device. Enumerating every host driver is both
            # unnecessary and too slow for a short cold-start WMI timeout.
            try { $inventory = @(Get-CimInstance Win32_PnPSignedDriver -Filter "DeviceID = '$pnpFilterValue'" -OperationTimeoutSec 15) }
            catch {
                $driverObservation.attempts += [ordered]@{ elapsedMs = [int]$driverWait.ElapsedMilliseconds; queryError = $_.Exception.Message }
                if ($driverWait.Elapsed.TotalSeconds -ge 15) { break }
                Start-Sleep -Milliseconds 300
                continue
            }
            $drivers = @($inventory | Where-Object { [string]::Equals([string]$_.DeviceID, $adapter.Pnp, [StringComparison]::OrdinalIgnoreCase) })
            Assert-OwnedDriverRows $adapter.Pnp $inventory
            $scopedRows = @($drivers | Select-Object DeviceID, IsSigned, DriverProviderName, DriverVersion, InfName, Signer)
            $driverObservation.attempts += [ordered]@{ elapsedMs = [int]$driverWait.ElapsedMilliseconds;
                fullIdentityMatchCount = $drivers.Count; caseSensitiveMatchCount = @($inventory | Where-Object { $_.DeviceID -ceq $adapter.Pnp }).Count; scopedDrivers = $scopedRows }
            $binding = $null
            try { $binding = Read-OwnedPnpBinding $adapter }
            catch { $driverObservation.attempts[-1]['pnpQueryError'] = $_.Exception.Message }
            if ($null -eq $binding) { Start-Sleep -Milliseconds 300; continue }
            $driverObservation.attempts[-1]['currentPnpBinding'] = $binding
            if ($drivers.Count -eq 1 -or ($phase -ceq 'crash' -and $null -ne $signedPackageProof)) {
                $package = Read-DriverPackageProof $binding $phase
                $driverReady = Resolve-OwnedDriverProof $phase $adapter.Pnp $inventory $binding $package $signedPackageProof
                if ($null -ne $driverReady -and $phase -ceq 'stop') {
                    $signedPackageProof = [pscustomobject]@{ phase = $phase; binding = $binding; signedDriver = $drivers[0]; package = $package }
                }
            }
            if ($null -ne $driverReady) {
                $driverObservation.status = 'PASS'
                $driverObservation.proof = $driverReady
                break
            }
            Start-Sleep -Milliseconds 300
        } while ($driverWait.Elapsed.TotalSeconds -lt 15)
        if ($driverObservation.status -cne 'PASS') { throw 'Observed TUN driver is not a signed WireGuard PnP driver; read scoped driverObservations.' }
        if (@(Get-NetRoute -InterfaceIndex $adapter.Index -PolicyStore ActiveStore | Where-Object { $_.DestinationPrefix -in @('0.0.0.0/0', '::/0', '0.0.0.0/1', '128.0.0.0/1', '::/1', '8000::/1') }).Count) { throw 'Unexpected broad TUN route; scoped-route gate failed.' }
        foreach ($prefix in $prefixes) {
            $nextHop = if ($prefix -eq $prefixes[0]) { '0.0.0.0' } else { '::' }
            $route = [pscustomobject]@{ Prefix = $prefix; Index = $adapter.Index; Guid = $adapter.Guid; Name = $name; NextHop = $nextHop; Cleaned = $false }
            $ownedRoutes.Add($route) # Record intent before mutation, including partial failures.
            $null = New-NetRoute -DestinationPrefix $prefix -InterfaceIndex $adapter.Index -NextHop $nextHop -RouteMetric 5 -PolicyStore ActiveStore
            $observed = @(Get-NetRoute -DestinationPrefix $prefix -InterfaceIndex $adapter.Index -PolicyStore ActiveStore | Where-Object { $_.NextHop -ceq $nextHop })
            if ($observed.Count -ne 1) { throw "Missing/ambiguous owned route: $prefix" }
        }
        Assert-HostInvariant
        $stage = [ordered]@{ phase = $phase; status = 'FAILED'; adapter = $adapter; adapterStatus = [string]$a.Status;
            driver = $driverReady;
            observedRoutes = @($ownedRoutes | Where-Object { $_.Guid -eq $adapter.Guid }); probes = @() }
        $receipt.stages += $stage
        foreach ($family in @('v4', 'v6')) {
            $target = if ($family -eq 'v4') { '203.0.113.7' } else { '2001:db8::7' }
            $resolver = if ($family -eq 'v4') { '203.0.113.53' } else { '2001:db8::53' }
            $type = if ($family -eq 'v4') { 1 } else { 28 }
            $payload = "$nonce|$phase|$family"
            $tcpSource = [TunLabFixture]::NativeTcp($target, $fixture.EchoPort, "$payload|tcp", $fixture.Marker)
            $udpSource = [TunLabFixture]::NativeUdp($target, $fixture.EchoPort, "$payload|udp", $fixture.Marker)
            $queryName = "lab-$phase-$family-$nonce.autopilot.test"
            $dnsSource = [TunLabFixture]::NativeDns($resolver, $queryName, $type)
            if ($tcpSource -notin $addresses -or $udpSource -notin $addresses -or $dnsSource -notin $addresses) { throw 'Native client source did not belong to the observed TUN interface.' }
            if (@($fixture.TcpHits.ToArray() | Where-Object { $_ -ceq "$payload|tcp" }).Count -ne 1 -or
                @($fixture.UdpHits.ToArray() | Where-Object { $_ -ceq "$payload|udp" }).Count -ne 1 -or
                "$queryName|$type" -notin $fixture.DnsHits.ToArray()) { throw 'Native traffic did not reach the owned echo/DNS fixture exactly as requested.' }
            $stage.probes += @{ family = $family; tcp = $true; udp = $true; dns = $true; nativeSocket = $true;
                source = $tcpSource; tcpSource = $tcpSource; udpSource = $udpSource; dnsSource = $dnsSource; dnsType = $type }
        }
        # Core outbounds and DNS use loopback; their destination must never select the TUN.
        $loopback = @(Find-NetRoute -RemoteIPAddress '127.0.0.1' | Where-Object { $_.PSObject.Properties.Name -contains 'DestinationPrefix' })
        if ($loopback.Count -ne 1 -or $loopback[0].InterfaceIndex -eq $adapter.Index) { throw 'Loopback outbound selected TUN; loop prevention failed.' }
        $null = [TunLabFixture]::NativeTcp('127.0.0.1', $fixture.EchoPort, "$nonce|$phase|loopback", $fixture.Marker)
        if ($fixture.Unexpected.Count -ne 0) { throw 'Fixture observed an unexpected destination, protocol or error.' }
        $stage.loopbackBypassObserved = $true
        if ($phase -eq 'stop') {
            # Supervisor owns manual routes; native PATCH disables the adapter without killing the process.
            Remove-OwnedRoutes
            $null = Invoke-CoreApi PATCH '/configs' '{"tun":{"enable":false}}'
            Assert-CleanStage $adapter 'stop'
            if ($child.Process.HasExited) { throw 'Stop cleanup was not observed with the native process alive.' }
            Stop-OwnedChild $child
        } else {
            # Deliberately bypass native shutdown, then perform supervisor-owned route cleanup.
            Stop-OwnedChild $child
            Remove-OwnedRoutes
            Assert-CleanStage $adapter 'crash'
        }
        $stage.status = 'PASS'
    }
    Assert-LabAcceptance $receipt $fixture.Unexpected.Count
    $receipt.status = 'PASS'
} catch {
    $failure = $_
    $receipt.errors += $_.Exception.Message
} finally {
    foreach ($child in $ownedChildren) {
        try { Stop-OwnedChild $child } catch { $receipt.errors += "child cleanup: $($_.Exception.Message)"; $receipt.status = 'FAILED' }
    }
    try { Remove-OwnedRoutes } catch { $receipt.errors += "route cleanup: $($_.Exception.Message)"; $receipt.status = 'FAILED' }
    foreach ($adapter in $ownedAdapters) {
        try {
            if (@(Get-NetAdapter -IncludeHidden | Where-Object { [string]$_.InterfaceGuid -eq $adapter.Guid }).Count) {
                # Do not delete a shared driver package or reset networking. A residual adapter is a failed gate;
                # GitHub destroys this VM after the job, including a failed/cancelled job.
                $receipt.errors += "Residual owned adapter: $($adapter.Name)"; $receipt.status = 'FAILED'
            }
        } catch { $receipt.errors += "adapter cleanup observation: $($_.Exception.Message)"; $receipt.status = 'FAILED' }
    }
    if ($null -ne $fixture) {
        try { $fixture.Dispose() } catch { $receipt.errors += "fixture cleanup: $($_.Exception.Message)"; $receipt.status = 'FAILED' }
        if ($fixture.Unexpected.Count -ne 0) { $receipt.errors += 'Fixture recorded an unexpected destination, protocol or error.'; $receipt.status = 'FAILED' }
        Write-Json 'fixture.json' @{ tcpHits = $fixture.TcpHits.ToArray(); udpHits = $fixture.UdpHits.ToArray(); dnsHits = $fixture.DnsHits.ToArray(); unexpected = $fixture.Unexpected.ToArray() }
    }
    if ($null -ne $api) { $api.Dispose() }
    if ($null -ne $baseline) {
        try { Assert-HostInvariant } catch { $receipt.errors += $_.Exception.Message; $receipt.status = 'FAILED' }
    }
    $receipt.finishedAt = [DateTime]::UtcNow.ToString('o')
    Write-Json 'receipt.json' $receipt
    # Only logs/receipts are artifacts. Configs, controller tokens, downloads and EXEs stay in runner temp.
    Write-Output "WINDOWS_TUN_LAB_RESULT status=$($receipt.status) scope=reserved-prefix-fixture receipt=$results\receipt.json"
}
if ($receipt.status -cne 'PASS') { if ($null -ne $failure) { throw $failure }; throw 'Windows TUN lab failed; read receipt.json.' }
