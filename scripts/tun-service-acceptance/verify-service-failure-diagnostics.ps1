# Pure actual-assembly formatter -> JSON -> hosted receipt whitelist checks.
# Build the payload first. Loading its assembly does not execute its entrypoint;
# only TunFailureDiagnostic.Build and SafeJson.Encode are invoked. No production
# Win32/file-pin/service/native/network/key API is called.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
try{
  $process.ProcessorAffinity=[IntPtr]3
  $manifest=[IO.File]::ReadAllText([IO.Path]::Combine($Workspace,'assets\tun\service-manifest.json'))|ConvertFrom-Json
  $assemblyFile=[IO.Path]::Combine($Workspace,'assets\tun\AutopilotTunService.exe');$sha=[Security.Cryptography.SHA256]::Create();try{$actual=[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($assemblyFile))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
  if($actual -cne $manifest.serviceHash){throw 'ACTUAL_FORMATTER_ASSEMBLY_HASH_MISMATCH'}
  $null=[Reflection.Assembly]::LoadFrom($assemblyFile)
  $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($Workspace,'scripts\tun-service-acceptance\run.ps1'),[ref]$tokens,[ref]$errors);if($errors.Count){throw 'HARNESS_PARSE_FAILED'}
  foreach($name in @('Need','Select-RouteReadinessEvidence','Select-ServiceFailureEvidence')){$matches=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ $name);if($matches.Count -ne 1){throw 'PURE_SERVICE_FAILURE_RECEIVER_MISSING'};. ([scriptblock]::Create($matches[0].Extent.Text))}
  $script:passed=0
  function Test([string]$name,[scriptblock]$run){& $run;$script:passed++;'SERVICE_FAILURE_CASE_PASS '+$name}
  function Value([Exception]$exception,[string]$stage='capture-spawn',$exitCode=$null){$raw=[Autopilot.Tun.TunFailureDiagnostic]::Build($stage,$exception,1796764000000L,$exitCode);$bytes=[Autopilot.Tun.SafeJson]::Encode($raw,16384);return [Text.Encoding]::UTF8.GetString($bytes)|ConvertFrom-Json}
  function Reject([scriptblock]$run){$rejected=$false;try{$null=& $run}catch{$rejected=$true};Need $rejected 'INVALID_SERVICE_DIAGNOSTIC_ACCEPTED'}
  Test 'actual-managed-formatter-retains-native-inner-cause' {$safe=Select-ServiceFailureEvidence (Value ([IO.IOException]::new('CAPTURE_CREATE_SUSPENDED',[ComponentModel.Win32Exception]::new(5,'private-path-and-token'))));Need ($safe.code -ceq 'CAPTURE_CREATE_SUSPENDED' -and $safe.exceptionChain[1].nativeErrorCode -eq 5 -and $safe.exceptionChain[1].type -ceq 'System.ComponentModel.Win32Exception') 'NATIVE_INNER_CAUSE_LOST'}
  Test 'prelease-authorization-native-cause-has-an-explicit-stage' {$safe=Select-ServiceFailureEvidence (Value ([ComponentModel.Win32Exception]::new(5,'private-parent-path')) 'capture-authorize');Need ($safe.stage -ceq 'capture-authorize' -and $safe.exceptionChain[0].nativeErrorCode -eq 5) 'PRELEASE_AUTHORIZATION_CAUSE_LOST'}
  Test 'last-safe-csharp-code-survives-readiness-wrapper' {$safe=Select-ServiceFailureEvidence (Value ([IO.IOException]::new('CAPTURE_NOT_READY',[IO.IOException]::new('OWNED_ADAPTER_NOT_READY'))) 'capture-ready');Need ($safe.code -ceq 'OWNED_ADAPTER_NOT_READY' -and $safe.exceptionChain[0].code -ceq 'CAPTURE_NOT_READY') 'LAST_CLOSED_CAUSE_LOST'}
  Test 'arbitrary-message-path-url-and-secret-never-leave-formatter' {$safe=Select-ServiceFailureEvidence (Value ([InvalidOperationException]::new('C:\Users\private-user\secret.json https://private.invalid/?token=abcdef password=private-secret')));$json=$safe|ConvertTo-Json -Depth 12 -Compress;Need ($safe.code -ceq 'TUN_SERVICE_OPERATION_FAILED' -and $json -notmatch 'private-user|secret.json|private.invalid|abcdef|private-secret|StackTrace|TargetSite|\"message\"') 'PRIVATE_FAILURE_DATA_LEAK'}
  Test 'socket-native-number-and-closed-status-survive-pipeline' {$safe=Select-ServiceFailureEvidence (Value ([Net.Sockets.SocketException]::new(10013)));Need ($safe.exceptionChain[0].nativeErrorCode -eq 10013 -and $safe.exceptionChain[0].socketErrorCode -ceq 'AccessDenied') 'SOCKET_METADATA_LOST'}
  Test 'web-status-retained-without-controller-url' {$safe=Select-ServiceFailureEvidence (Value ([Net.WebException]::new('http://private.invalid:43210/private-token',[Net.WebExceptionStatus]::Timeout)));Need ($safe.exceptionChain[0].webStatus -ceq 'Timeout') 'WEB_STATUS_LOST'}
  Test 'deep-chain-bound-is-explicit' {$exception=[InvalidOperationException]::new('private inner');1..8|ForEach-Object{$exception=[InvalidOperationException]::new('private outer',$exception)};$safe=Select-ServiceFailureEvidence (Value $exception);Need ($safe.exceptionChain.Count -eq 6 -and $safe.innerDepthLimitReached) 'CHAIN_NOT_BOUNDED'}
  Test 'owned-capture-signed-exit-code-is-retained' {$safe=Select-ServiceFailureEvidence (Value ([IO.IOException]::new('CAPTURE_NOT_READY')) 'capture-ready' -1073741502);Need ($safe.captureExitCode -eq -1073741502) 'SIGNED_EXIT_CODE_LOST'}
  Test 'producer-rejects-noncanonical-stage' {Reject {Value ([Exception]::new('private')) 'C:\private\stage'}}
  Test 'receiver-uses-production-catalog-to-reject-unknown-stage' {$value=Value ([Exception]::new('private'));$value.stage='capture-unknown-future-stage';Reject {Select-ServiceFailureEvidence $value}}
  Test 'receiver-rejects-raw-extra-message' {$value=Value ([Exception]::new('private'));$value.exceptionChain[0]|Add-Member NoteProperty message 'private-secret';Reject {Select-ServiceFailureEvidence $value}}
  Test 'receiver-rejects-forged-hresult-encoding' {$value=Value ([Exception]::new('private'));$value.exceptionChain[0].hResultHex='0x00000000';Reject {Select-ServiceFailureEvidence $value}}
  Test 'receiver-rejects-boolean-numeric-fields' {$value=Value ([Exception]::new('private'));$value.recordedAtMs=$true;Reject {Select-ServiceFailureEvidence $value}}
  Test 'receiver-rejects-code-not-derived-from-the-chain' {$value=Value ([IO.IOException]::new('ACTUAL_CLOSED_CODE'));$value.code='FORGED_CODE';Reject {Select-ServiceFailureEvidence $value}}
  Test 'receiver-validates-http-number-without-response-body' {$value=Value ([Net.WebException]::new('private',[Net.WebExceptionStatus]::ProtocolError));$value.exceptionChain[0]|Add-Member NoteProperty httpStatusCode 400;$safe=Select-ServiceFailureEvidence $value;Need ($safe.exceptionChain[0].httpStatusCode -eq 400) 'HTTP_STATUS_LOST';$value.exceptionChain[0].httpStatusCode=1000;Reject {Select-ServiceFailureEvidence $value}}
  'SERVICE_FAILURE_DIAGNOSTICS_PASS passed='+$script:passed+' failed=0 productionWin32Invoked=false serviceInstalled=false nativeStarted=false socketOpened=false actualAssemblySha256='+$actual
}finally{$process.ProcessorAffinity=$affinity;$process.Dispose()}
