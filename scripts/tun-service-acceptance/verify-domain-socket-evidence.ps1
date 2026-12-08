# Pure exact-fixture DNS/socket evidence checks. Uses only IPAddress values and
# synthetic owned DoH hit strings; no DNS lookup, socket, native or service call.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
try{
  $process.ProcessorAffinity=[IntPtr]3
  $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($Workspace,'scripts\tun-service-acceptance\run.ps1'),[ref]$tokens,[ref]$errors);if($errors.Count){throw 'DOMAIN_SOCKET_SOURCE_PARSE_FAILED'}
  foreach($name in @('Need','Get-DomainSocketEvidence')){$found=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ $name);if($found.Count -ne 1){throw 'ACTUAL_DOMAIN_EVIDENCE_HELPER_MISSING'};. ([scriptblock]::Create($found[0].Extent.Text))}
  $script:passed=0;$domain='probe-11111111111111111111111111111111.whole-device.autopilot.test';$a="$domain|1|trusted-tls";$aaaa="$domain|28|trusted-tls"
  function Test([string]$name,[scriptblock]$run){& $run;$script:passed++;'DOMAIN_SOCKET_CASE_PASS '+$name}
  function Evidence([string]$address,[string[]]$hits){return Get-DomainSocketEvidence $domain ([Net.IPAddress]::Parse($address)) $hits}
  Test 'exact-ipv4-peer-requires-owned-a-answer' {$value=Evidence '203.0.113.7' @($a);Need ($value.verified -and $value.dnsRecordType -eq 1 -and $value.normalizedPeer -ceq '203.0.113.7' -and -not $value.ipv4MappedToIpv6 -and $value.actualAddressFamily -ceq 'InterNetwork') 'OWNED_IPV4_ANSWER_NOT_VERIFIED'}
  Test 'only-mapped-ipv6-normalizes-to-ipv4-and-keeps-a-proof' {$value=Evidence '::ffff:203.0.113.7' @($a);Need ($value.verified -and $value.ipv4MappedToIpv6 -and $value.actualAddressFamily -ceq 'InterNetworkV6' -and $value.actualPeer -ceq '::ffff:203.0.113.7' -and $value.normalizedPeer -ceq '203.0.113.7' -and $value.dnsRecordType -eq 1) 'MAPPED_IPV4_FAMILY_PROOF_LOST'}
  Test 'exact-ipv6-peer-requires-owned-aaaa-answer' {$value=Evidence '2001:db8::7' @($aaaa);Need ($value.verified -and -not $value.ipv4MappedToIpv6 -and $value.normalizedPeer -ceq '2001:db8::7' -and $value.dnsRecordType -eq 28) 'OWNED_IPV6_ANSWER_NOT_VERIFIED'}
  Test 'wrong-answer-family-cannot-prove-peer' {Need (-not (Evidence '::ffff:203.0.113.7' @($aaaa)).verified -and -not (Evidence '2001:db8::7' @($a)).verified) 'WRONG_DOH_RECORD_TYPE_ACCEPTED'}
  Test 'fixture-address-without-owned-dns-hit-rejects' {Need (-not (Evidence '203.0.113.7' @()).verified -and -not (Evidence '2001:db8::7' @()).verified) 'UNOBSERVED_DNS_ANSWER_ACCEPTED'}
  Test 'another-hostname-query-cannot-prove-this-socket' {Need (-not (Evidence '203.0.113.7' @('probe-22222222222222222222222222222222.whole-device.autopilot.test|1|trusted-tls')).verified) 'OTHER_DOMAIN_DNS_HIT_ACCEPTED'}
  Test 'synthetic-private-and-compatible-addresses-reject-and-redact' {foreach($address in @('198.19.1.2','10.20.30.40','::203.0.113.7','203.0.113.8')){$value=Evidence $address @($a,$aaaa);Need (-not $value.verified -and -not $value.fixtureAddressMatched -and $value.actualPeer -ceq '<unexpected-address>' -and $null -eq $value.normalizedPeer) 'ARBITRARY_OR_SYNTHETIC_PEER_ACCEPTED'}}
  Test 'approved-retained-literal-survives-json-without-dns-lookup' {foreach($address in @('::ffff:203.0.113.7','2001:db8::7')){$value=Evidence $address @($a,$aaaa);$copy=$value|ConvertTo-Json -Depth 4 -Compress|ConvertFrom-Json;Need ($copy.verified -and ([Net.IPAddress]::Parse($copy.normalizedPeer)).ToString() -ceq $copy.normalizedPeer -and $copy.dnsRecordType -in @(1,28)) 'APPROVED_LITERAL_HANDOVER_CHANGED'}}
  'DOMAIN_SOCKET_EVIDENCE_PASS passed='+$script:passed+' failed=0 dnsLookupPerformed=false socketOpened=false assemblyLoaded=false nativeStarted=false serviceInstalled=false'
}finally{$process.ProcessorAffinity=$affinity;$process.Dispose()}
