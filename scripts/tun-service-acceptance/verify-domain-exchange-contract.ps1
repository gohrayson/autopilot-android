# Pure bounded fixture-evidence and owned-source comparisons. No fixture
# constructor, network/DNS/socket, assembly/native/service operation runs.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
try{
  $process.ProcessorAffinity=[IntPtr]3
  $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($Workspace,'scripts\tun-service-acceptance\run.ps1'),[ref]$tokens,[ref]$errors);if($errors.Count){throw 'DOMAIN_EXCHANGE_HARNESS_PARSE_FAILED'}
  foreach($name in @('Need','Get-DomainExchangeEvidence','Get-OwnedSourceEvidence')){$found=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ $name);if($found.Count -ne 1){throw 'PURE_DOMAIN_EXCHANGE_HELPER_MISSING'};. ([scriptblock]::Create($found[0].Extent.Text))}
  $script:passed=0;$domain='probe-11111111111111111111111111111111.whole-device.autopilot.test';$payload='AUTOPILOT_SERVICE_11111111111111111111111111111111|inspect';$dns=@("$domain|1|trusted-tls");$header="fixture-initial|$domain|12345";$hit='fixture-initial|payload|'+$payload
  function Test([string]$name,[scriptblock]$run){& $run;$script:passed++;'DOMAIN_EXCHANGE_CASE_PASS '+$name}
  function Evidence([string[]]$socks,[string[]]$tcp,[int]$denied=0){return Get-DomainExchangeEvidence $domain 'initial' 12345 $dns $socks $tcp $denied}
  Test 'exact-owned-host-backend-port-payload-and-echo-are-observable' {$value=Evidence @($header,$hit) @($payload);Need ($value.ownedHostnameTargetObserved -and $value.markerSocksPayloadObserved -and $value.markerEchoObserved -and $value.ownedDohAObserved) 'EXACT_DOMAIN_EXCHANGE_PROOF_LOST'}
  Test 'another-backend-or-port-cannot-prove-owned-host-hop' {$value=Evidence @("fixture-other|$domain|12345","fixture-initial|$domain|23456") @();Need (-not $value.ownedHostnameTargetObserved -and -not $value.markerSocksPayloadObserved -and -not $value.markerEchoObserved) 'FOREIGN_BACKEND_OR_PORT_ACCEPTED'}
  Test 'literal-hop-does-not-masquerade-as-hostname-forwarding' {$value=Evidence @('fixture-initial|203.0.113.7|12345',$hit) @($payload);Need ($value.ownedIpv4LiteralTargetObserved -and -not $value.ownedHostnameTargetObserved) 'LITERAL_HOP_CLAIMED_AS_DOMAIN'}
  Test 'failure-evidence-retains-no-arbitrary-target-or-private-payload' {$value=Evidence @('fixture-initial|private.secret.invalid|443','fixture-initial|payload|private-secret') @('private-secret') 7;$json=$value|ConvertTo-Json -Depth 4 -Compress;Need ($value.deniedBackgroundConnections -eq 7 -and -not $value.rawTargetsRetained -and $json -notmatch 'private.secret.invalid|private-secret|AUTOPILOT_SERVICE_') 'UNBOUNDED_PRIVATE_FIXTURE_DATA_RETAINED'}
  Test 'mapped-local-source-matches-exact-owned-ipv4-address' {$value=Get-OwnedSourceEvidence '::ffff:198.19.0.1' @('198.19.0.1','fdfe:dcba:9876::1');Need ($value.ownedAddressMatched -and $value.rawSource -ceq '::ffff:198.19.0.1' -and $value.normalizedSource -ceq '198.19.0.1' -and $value.ipv4MappedToIpv6) 'MAPPED_OWNED_SOURCE_REJECTED'}
  Test 'unmapped-owned-v4-and-v6-sources-retain-their-family' {foreach($source in @('198.19.0.1','fdfe:dcba:9876::1')){$value=Get-OwnedSourceEvidence $source @('198.19.0.1','fdfe:dcba:9876::1');Need ($value.ownedAddressMatched -and -not $value.ipv4MappedToIpv6 -and $value.normalizedSource -ceq $source) 'OWNED_SOURCE_CHANGED'}}
  Test 'mapped-unowned-and-ipv4-compatible-sources-cannot-pass' {foreach($source in @('::ffff:10.20.30.40','::198.19.0.1','198.19.0.2')){$value=Get-OwnedSourceEvidence $source @('198.19.0.1','fdfe:dcba:9876::1');Need (-not $value.ownedAddressMatched -and $value.rawSource -ceq '<unexpected-source>' -and $null -eq $value.normalizedSource) 'UNOWNED_SOURCE_ACCEPTED'}}
  Test 'empty-exchange-remains-unverified-before-payload-arrives' {$value=Evidence @() @();Need (-not $value.ownedHostnameTargetObserved -and -not $value.markerSocksPayloadObserved -and -not $value.markerEchoObserved) 'EMPTY_EXCHANGE_MARKED_VERIFIED'}
  'DOMAIN_EXCHANGE_CONTRACT_PASS passed='+$script:passed+' failed=0 dnsLookupPerformed=false socketOpened=false fixtureConstructed=false assemblyLoaded=false nativeStarted=false serviceInstalled=false'
}finally{$process.ProcessorAffinity=$affinity;$process.Dispose()}
