# Pure fixture validation. Parse the lab, then load only explicitly listed pure
# function definitions. The lab body, driver queries and network code never run.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = Join-Path $PSScriptRoot 'windows-tun-lab.ps1'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$names = @('Get-TextSha', 'Assert-NativeLabMetadata', 'Assert-NativeArtifactProvenance', 'Test-OwnedSignedDriver', 'Get-PnpRowIdentity',
    'Get-PnpDriverBinding', 'Get-DriverPackageFingerprint', 'Test-SignedPackageContinuity', 'Assert-OwnedDriverRows', 'Resolve-OwnedDriverProof', 'Assert-LabAcceptance')
$allowedCommands = $names + @('Where-Object', 'Sort-Object', 'ConvertTo-Json')
foreach ($name in $names) {
    $functions = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name }, $true))
    if ($functions.Count -ne 1) { throw "Expected one pure function: $name" }
    foreach ($command in $functions[0].FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)) {
        if ($command.GetCommandName() -notin $allowedCommands) { throw 'Pure fixture loader refused an I/O or unknown command.' }
    }
    . ([scriptblock]::Create($functions[0].Extent.Text))
}
$pinAssignments = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.AssignmentStatementAst] -and
    $node.Left -is [Management.Automation.Language.VariableExpressionAst] -and $node.Left.VariablePath.UserPath -ceq 'pins' }, $true))
if ($pinAssignments.Count -ne 1 -or @($pinAssignments[0].Right.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)).Count) { throw 'Pins must be one static literal assignment.' }
. ([scriptblock]::Create($pinAssignments[0].Extent.Text))
$script:checks = 0
function Check([bool]$Condition, [string]$Label) { if (-not $Condition) { throw "Pure gate failed: $Label" }; $script:checks++ }
function Reject([scriptblock]$Action, [string]$Label) { $rejected = $false; try { $null = & $Action } catch { $rejected = $true }; Check $rejected $Label }
function Copy-Fixture($Value) { return $Value | ConvertTo-Json -Depth 30 | ConvertFrom-Json }

$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../native/artifact-manifest.json') -Raw | ConvertFrom-Json
$patch = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../native/mihomo-patch.json') -Raw | ConvertFrom-Json
$provenance = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../native/source-provenance.json') -Raw | ConvertFrom-Json
$product = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../app/src/main/assets/product-contract.json') -Raw | ConvertFrom-Json
Assert-NativeLabMetadata $pins $manifest $patch $provenance $product; Check $true 'real canonical native/app metadata'
foreach ($field in @('version', 'upstreamCommit', 'wrapperCommit')) {
    $bad = Copy-Fixture $manifest; $bad.$field = 'wrong'
    Reject { Assert-NativeLabMetadata $pins $bad $patch $provenance $product } "manifest $field"
}
foreach ($field in @('sha256', 'file', 'sizeBytes')) {
    $bad = Copy-Fixture $manifest; $bad.windows.$field = if ($field -ceq 'sizeBytes') { 1 } else { 'wrong' }
    Reject { Assert-NativeLabMetadata $pins $bad $patch $provenance $product } "Windows $field"
}
$bad = Copy-Fixture $manifest; $bad.capabilities = @('old-core')
Reject { Assert-NativeLabMetadata $pins $bad $patch $provenance $product } 'fragmentation capability'
$bad = Copy-Fixture $provenance; $bad.upstream.commit = 'wrong'
Reject { Assert-NativeLabMetadata $pins $manifest $patch $bad $product } 'source provenance'
$bad = Copy-Fixture $patch; $bad.wrapper.commit = 'wrong'
Reject { Assert-NativeLabMetadata $pins $manifest $bad $provenance $product } 'wrapper patch provenance'
$bad = Copy-Fixture $product; $bad.productVersion = 'future-garbage'
Reject { Assert-NativeLabMetadata $pins $manifest $patch $provenance $bad } 'source app metadata schema'
$differentApp = Copy-Fixture $product; $differentApp.productVersion = '0.5.9'
Assert-NativeLabMetadata $pins $manifest $patch $provenance $differentApp
Check $true 'native bundle remains pinned independently of current app source version'

$run = [pscustomobject]@{ id = $pins.nativeRunId; run_attempt = 1; status = 'completed'; conclusion = 'success'; event = 'workflow_dispatch';
    head_sha = $pins.nativeHeadSha; path = $pins.nativeWorkflow; repository = @{ id = 1428359961; full_name = 'gohrayson/autopilot-android'; private = $false };
    head_repository = @{ full_name = 'gohrayson/autopilot-android' } }
$artifact = [pscustomobject]@{ id = $pins.nativeArtifactId; name = $pins.nativeArtifactName; size_in_bytes = $pins.nativeArchiveSize;
    digest = 'sha256:' + $pins.nativeArchiveSha256; expired = $false;
    workflow_run = @{ id = $pins.nativeRunId; head_sha = $pins.nativeHeadSha; repository_id = 1428359961; head_repository_id = 1428359961 } }
Assert-NativeArtifactProvenance $pins $run $artifact; Check $true 'fixed hosted provenance'
foreach ($field in @('id', 'run_attempt', 'status', 'conclusion', 'event', 'path', 'head_sha')) {
    $bad = Copy-Fixture $run; $bad.$field = 'wrong'
    Reject { Assert-NativeArtifactProvenance $pins $bad $artifact } "run $field"
}
foreach ($field in @('id', 'name', 'size_in_bytes', 'digest', 'expired')) {
    $bad = Copy-Fixture $artifact; $bad.$field = if ($field -ceq 'expired') { $true } else { 'wrong' }
    Reject { Assert-NativeArtifactProvenance $pins $run $bad } "artifact $field"
}
foreach ($field in @('id', 'head_sha', 'repository_id', 'head_repository_id')) {
    $bad = Copy-Fixture $artifact; $bad.workflow_run.$field = 'wrong'
    Reject { Assert-NativeArtifactProvenance $pins $run $bad } "artifact workflow $field"
}
$bad = Copy-Fixture $run; $bad.repository.private = $true
Reject { Assert-NativeArtifactProvenance $pins $bad $artifact } 'private or foreign repository'

$stop = [pscustomobject]@{ Guid = '{A0741F42-AFA2-7C27-2992-77FB90D9DFF5}'; Pnp = 'SWD\Wintun\{A0741F42-AFA2-7C27-2992-77FB90D9DFF5}'; Name = 'aptun-stop-fixture'; Index = 19 }
$crash = [pscustomobject]@{ Guid = '{47809B9C-5394-6859-E7E9-3CFD16A5065F}'; Pnp = 'SWD\Wintun\{47809B9C-5394-6859-E7E9-3CFD16A5065F}'; Name = 'aptun-crash-fixture'; Index = 20 }
function Binding-Fixture($Adapter) {
    $device = [pscustomobject]@{ InstanceId = $Adapter.Pnp.ToUpperInvariant(); Status = 'OK'; Class = 'Net' }
    $props = @()
    foreach ($entry in @{ DEVPKEY_Device_DriverInfPath = 'oem13.inf'; DEVPKEY_Device_DriverProvider = 'WireGuard LLC'; DEVPKEY_Device_DriverVersion = '0.14.0.0' }.GetEnumerator()) {
        $props += [pscustomobject]@{ InstanceId = $Adapter.Pnp.ToUpperInvariant(); KeyName = $entry.Key; Data = $entry.Value }
    }
    return [pscustomobject]@{ devices = @($device); properties = $props }
}
$stopPnp = Binding-Fixture $stop; $crashPnp = Binding-Fixture $crash
$stopBinding = Get-PnpDriverBinding $stop $stopPnp.devices $stopPnp.properties
$crashBinding = Get-PnpDriverBinding $crash $crashPnp.devices $crashPnp.properties
Check ($null -ne $stopBinding -and $null -ne $crashBinding) 'full case-insensitive current PnP IDs'
$bridgedDevice = [pscustomobject]@{ DeviceID = $crash.Pnp.ToUpperInvariant(); Status = 'OK'; PNPClass = 'Net' }
$bridgedProps = @($crashPnp.properties | ForEach-Object { [pscustomobject]@{ Device = $_.InstanceId; KeyName = $_.KeyName; Data = $_.Data } })
Check ($null -ne (Get-PnpDriverBinding $crash @($bridgedDevice) $bridgedProps)) 'deserialized PNPClass/DeviceID/Device aliases retain full binding'
foreach ($mutate in @(
    { param($x) $x.devices[0].InstanceId = $stop.Pnp },
    { param($x) $x.properties[0].InstanceId = $stop.Pnp },
    { param($x) $x.devices[0].Status = 'Error' },
    { param($x) $x.devices[0].Class = 'Other' },
    { param($x) $x.properties += $x.properties[0] },
    { param($x) $x.properties = @($x.properties | Where-Object { $_.KeyName -cne 'DEVPKEY_Device_DriverVersion' }) },
    { param($x) ($x.properties | Where-Object KeyName -eq 'DEVPKEY_Device_DriverInfPath').Data = '../oem13.inf' },
    { param($x) ($x.properties | Where-Object KeyName -eq 'DEVPKEY_Device_DriverProvider').Data = 'Other Vendor' }
)) {
    $bad = Copy-Fixture $crashPnp; & $mutate $bad
    Check ($null -eq (Get-PnpDriverBinding $crash $bad.devices $bad.properties)) 'foreign, incomplete or duplicate PnP binding'
}
$bad = Copy-Fixture $crash; $bad.Guid = $stop.Guid
Check ($null -eq (Get-PnpDriverBinding $bad $crashPnp.devices $crashPnp.properties)) 'PnP ID must contain actual adapter GUID'
$signed = [pscustomobject]@{ DeviceID = $stop.Pnp.ToUpperInvariant(); IsSigned = $true; DriverProviderName = 'WireGuard LLC';
    DriverVersion = '0.14.0.0'; InfName = 'oem13.inf'; Signer = 'Microsoft Windows Hardware Compatibility Publisher' }
$files = @()
foreach ($extension in @('inf', 'cat', 'sys')) {
    $files += [pscustomobject]@{ file = "wintun.$extension"; sizeBytes = [long]3; sha256 = ($extension[0].ToString().PadRight(64, 'a')).Replace('i', 'd').Replace('s', 'b');
        signatureStatus = $(if ($extension -ceq 'inf') { $null } else { 'Valid' });
        signerThumbprint = $(if ($extension -ceq 'inf') { $null } else { 'A' * 40 });
        signerSubject = $(if ($extension -ceq 'inf') { $null } else { 'CN=Microsoft Windows Hardware Compatibility Publisher' }) }
}
$package = [pscustomobject]@{ infName = 'oem13.inf'; provider = 'WireGuard LLC'; version = '0.14.0.0';
    originalInfFile = 'wintun.inf'; publishedInfSha256 = $files[0].sha256; files = $files }
Check ($null -ne (Get-DriverPackageFingerprint $package)) 'current signed bounded package fingerprint'
$previous = [pscustomobject]@{ phase = 'stop'; binding = $stopBinding; signedDriver = $signed; package = $package }
$normal = Resolve-OwnedDriverProof 'stop' $stop.Pnp @($signed) $stopBinding $package $null
Check ($normal.signed -and $normal.proofMethod -ceq 'exact-WMI-plus-current-PnP-signed-package') 'normal Stop signed proof'
$fallback = Resolve-OwnedDriverProof 'crash' $crash.Pnp @() $crashBinding $package $previous
Check ($fallback.signed -and $fallback.currentWmiRows -eq 0 -and $fallback.pnpInstanceId -ceq $crash.Pnp -and
    $fallback.priorSignedPnpInstanceId -ceq $stop.Pnp) 'new full Crash PnP instance binds unchanged signed Stop package'
Check ($null -eq (Resolve-OwnedDriverProof 'stop' $stop.Pnp @() $stopBinding $package $null)) 'Stop cannot invent first signed proof'
Check ($null -eq (Resolve-OwnedDriverProof 'crash' $crash.Pnp @() $crashBinding $package $null)) 'Crash cannot infer absent prior signature'
foreach ($mutate in @(
    { param($x) $x.IsSigned = $false }, { param($x) $x.IsSigned = 'false' },
    { param($x) $x.DriverProviderName = 'Other Vendor' }, { param($x) $x.DeviceID = $stop.Pnp },
    { param($x) $x.InfName = 'oem14.inf' }, { param($x) $x.DriverVersion = '1.0.0.0' }
)) {
    $bad = Copy-Fixture $signed; $bad.DeviceID = $crash.Pnp; & $mutate $bad
    Reject { Resolve-OwnedDriverProof 'crash' $crash.Pnp @($bad) $crashBinding $package $previous } 'present invalid WMI row cannot select fallback'
}
$row = Copy-Fixture $signed; $row.DeviceID = $crash.Pnp
Reject { Resolve-OwnedDriverProof 'crash' $crash.Pnp @($row, $row) $crashBinding $package $previous } 'duplicate WMI rows'
foreach ($mutate in @(
    { param($x) $x.files[2].sha256 = 'f' * 64 }, { param($x) $x.publishedInfSha256 = 'f' * 64 },
    { param($x) $x.files[1].signatureStatus = 'NotSigned' }, { param($x) $x.files[2].signatureStatus = 'HashMismatch' },
    { param($x) $x.files[1].signerThumbprint = 'B' * 40 }, { param($x) $x.files[1].signerSubject = 'CN=Other' },
    { param($x) $x.files[0].file = '../wintun.inf' }, { param($x) $x.files[0].sizeBytes = 0 },
    { param($x) $x.files += $x.files[1] }, { param($x) $x.infName = 'oem14.inf' }
)) {
    $bad = Copy-Fixture $package; & $mutate $bad
    Reject { Resolve-OwnedDriverProof 'crash' $crash.Pnp @() $crashBinding $bad $previous } 'INF name alone cannot authorize changed/unsigned package'
}

$complete = [pscustomobject]@{ nativeStack = 'mips'; stages = @(); cleanup = @() }
foreach ($phase in @('stop', 'crash')) {
    $adapter = if ($phase -ceq 'stop') { $stop } else { $crash }
    $routes = @()
    foreach ($prefix in @('203.0.113.0/24', '2001:db8::/64')) {
        $routes += [pscustomobject]@{ Prefix = $prefix; Name = $adapter.Name; Guid = $adapter.Guid; Index = $adapter.Index;
            NextHop = $(if ($prefix -ceq '203.0.113.0/24') { '0.0.0.0' } else { '::' }); Cleaned = $true }
    }
    $probes = @()
    foreach ($family in @('v4', 'v6')) {
        $address = if ($family -ceq 'v4') { '203.0.113.1' } else { '2001:db8::1' }
        $probes += [pscustomobject]@{ family = $family; tcp = $true; udp = $true; dns = $true; nativeSocket = $true;
            tcpSource = $address; udpSource = $address; dnsSource = $address; dnsType = $(if ($family -ceq 'v4') { 1 } else { 28 }) }
    }
    $complete.stages += [pscustomobject]@{ phase = $phase; status = 'PASS'; driver = @{ signed = $true }; adapter = $adapter;
        loopbackBypassObserved = $true; probes = $probes; observedRoutes = $routes }
    $complete.cleanup += [pscustomobject]@{ phase = $phase; adapterAbsent = $true; ownedRoutesAbsent = $true; defaultRouteUnchanged = $true; hostDnsUnchanged = $true }
}
Assert-LabAcceptance $complete 0; Check $true 'both-stage complete native client families/DNS/cleanup'
foreach ($mutate in @(
    { param($x) $x.stages = @($x.stages[0]) }, { param($x) $x.cleanup = @($x.cleanup[0]) },
    { param($x) $x.stages[1].status = 'FAILED' }, { param($x) $x.stages[1].probes = @($x.stages[1].probes[0]) },
    { param($x) $x.stages[1].probes[1].tcp = $false }, { param($x) $x.stages[1].probes[0].udp = $false },
    { param($x) $x.stages[0].probes[1].dns = $false }, { param($x) $x.stages[0].probes[1].nativeSocket = $false },
    { param($x) $x.stages[0].probes[0].tcpSource = '127.0.0.1' }, { param($x) $x.stages[0].probes[1].udpSource = '::1' },
    { param($x) $x.stages[1].probes[1].dnsSource = '::1' }, { param($x) $x.stages[1].probes[1].dnsType = 1 },
    { param($x) $x.stages[1].observedRoutes[0].Cleaned = $false }, { param($x) $x.stages[1].observedRoutes[0].Guid = $stop.Guid },
    { param($x) $x.cleanup[1].adapterAbsent = $false }, { param($x) $x.cleanup[0].hostDnsUnchanged = $false },
    { param($x) $x.cleanup[1].defaultRouteUnchanged = $false }, { param($x) $x.stages[0].loopbackBypassObserved = $false },
    { param($x) $x.nativeStack = 'gvisor' }
)) {
    $bad = Copy-Fixture $complete; & $mutate $bad
    Reject { Assert-LabAcceptance $bad 0 } 'incomplete native family, socket, driver, route or cleanup evidence'
}
Reject { Assert-LabAcceptance $complete 1 } 'unexpected fixture event'

# Test compatibility availability using fake command/module lookups only. No
# actual module import, Windows PowerShell helper, PnP or DISM query is started.
$moduleFunction = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Initialize-LabWindowsModules' }, $true))
Check ($moduleFunction.Count -eq 1) 'one explicit compatibility loader'
foreach ($command in $moduleFunction[0].FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)) {
    Check ($command.GetCommandName() -in @('Get-Command', 'Import-Module', 'Where-Object')) 'compatibility loader only resolves/imports required commands'
}
. ([scriptblock]::Create($moduleFunction[0].Extent.Text))
$script:missingCommands = @('Get-PnpDevice', 'Get-PnpDeviceProperty', 'Get-WindowsDriver')
$script:imports = @(); $script:permitImport = $true
function Get-Command { param([string]$Name, $ErrorAction)
    if ($Name -in $script:missingCommands) { return $null }
    return [pscustomobject]@{ Name = $Name; Source = 'pure-fixture'; CommandType = 'Cmdlet' }
}
function Import-Module { param([string]$Name, [switch]$UseWindowsPowerShell, [switch]$Global, $ErrorAction)
    Check ([bool]$UseWindowsPowerShell) 'missing Desktop modules use explicit Windows PowerShell compatibility'
    Check ([bool]$Global) 'imported commands survive the loader function scope'
    $script:imports += $Name
    if ($script:permitImport) {
        if ($Name -ceq 'PnpDevice') { $script:missingCommands = @($script:missingCommands | Where-Object { $_ -notin @('Get-PnpDevice', 'Get-PnpDeviceProperty') }) }
        if ($Name -ceq 'Dism') { $script:missingCommands = @($script:missingCommands | Where-Object { $_ -cne 'Get-WindowsDriver' }) }
    }
}
$providers = Initialize-LabWindowsModules
Check ($providers.Count -eq 10 -and $script:imports.Count -eq 2 -and 'PnpDevice' -in $script:imports -and 'Dism' -in $script:imports) 'missing PnP/DISM commands explicitly loaded and verified'
$script:imports = @(); $null = Initialize-LabWindowsModules
Check ($script:imports.Count -eq 0) 'available commands do not need a compatibility process'
$script:missingCommands = @('Get-PnpDevice'); $script:permitImport = $false
Reject { Initialize-LabWindowsModules } 'unavailable commands fail closed after compatibility import'
Write-Output "WINDOWS_TUN_PURE_GATES_PASS checks=$script:checks labBodyExecuted=false driverQueries=false networkMutation=false"
