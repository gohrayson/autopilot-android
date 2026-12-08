# Pure synthetic exception/receipt tests. No key, certificate, certificate
# store, socket, native child, service, desktop, or driver operation is invoked.
[CmdletBinding()]
param([string]$Workspace=(Split-Path (Split-Path $PSScriptRoot)))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$currentProcess=[Diagnostics.Process]::GetCurrentProcess();$originalAffinity=$currentProcess.ProcessorAffinity
try{
  $currentProcess.ProcessorAffinity=[IntPtr]3
  $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $Workspace 'scripts/tun-service-acceptance/run.ps1'),[ref]$tokens,[ref]$errors)
  if($errors.Count){throw 'HARNESS_PARSE_FAILED'}
  foreach($name in @('Need','Limit-DiagnosticText','Protect-ExceptionText','Get-SafeExceptionDiagnostic')){$matches=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ $name);if($matches.Count -ne 1){throw 'DIAGNOSTIC_FUNCTION_MISSING'};. ([scriptblock]::Create($matches[0].Extent.Text))}
  $script:passed=0
  function Test([string]$Name,[scriptblock]$Run){& $Run;$script:passed++;'EXCEPTION_DIAGNOSTIC_CASE_PASS '+$Name}
  function Record([Exception]$Exception){return [Management.Automation.ErrorRecord]::new($Exception,'SYNTHETIC_ONLY',[Management.Automation.ErrorCategory]::NotSpecified,$null)}
  function Format([Exception]$Exception,[string[]]$PrivateValues=@()){return Get-SafeExceptionDiagnostic (Record $Exception) 'fixture-listeners-start' $PrivateValues}
  Test 'native-error-code-survives-outer-wrapper' {$inner=[ComponentModel.Win32Exception]::new(10013,'Synthetic socket access denied');$outer=[Reflection.TargetInvocationException]::new('Synthetic constructor failed',$inner);$result=Format $outer;Need ($result.exceptionChain.Count -eq 2 -and $result.exceptionChain[1].nativeErrorCode -eq 10013) 'NATIVE_CODE_LOST'}
  Test 'socket-error-enum-survives-inner-chain' {$inner=[Net.Sockets.SocketException]::new(10048);$result=Format ([InvalidOperationException]::new('Synthetic outer',$inner));Need ($result.exceptionChain[1].socketErrorCode -ceq 'AddressAlreadyInUse' -and $result.exceptionChain[1].nativeErrorCode -eq 10048) 'SOCKET_CODE_LOST'}
  Test 'signed-hresult-and-safe-hex-preserved' {$exception=[InvalidOperationException]::new('Synthetic failure');$result=Format $exception;Need ($result.exceptionChain[0].hResult -eq $exception.HResult -and $result.exceptionChain[0].hResultHex -cmatch '^0x[0-9a-f]{8}$') 'HRESULT_LOST'}
  Test 'private-windows-path-redacted' {$result=Format ([InvalidOperationException]::new('open C:\Users\private-owner\config.json: access denied'));Need ($result.message -notmatch 'private-owner|[A-Z]:\\' -and $result.message.Contains('access denied')) 'PATH_LEAK'}
  Test 'private-unc-and-unix-paths-redacted' {$result=Format ([InvalidOperationException]::new('open \\private-server\share\file then /home/private-owner/file'));Need ($result.message -notmatch 'private-server|private-owner') 'PATH_LEAK'}
  Test 'equal-length-private-values-all-redacted' {$result=Format ([InvalidOperationException]::new('alpha-private-value bravo-private-value')) @('alpha-private-value','bravo-private-value');Need ($result.message -notmatch 'alpha|bravo') 'EQUAL_LENGTH_SECRET_LEAK'}
  Test 'bearer-and-credential-url-redacted' {$result=Format ([InvalidOperationException]::new('Bearer fake-bearer-secret https://fake-user:fake-password@private-host/api'));Need ($result.message -notmatch 'fake-bearer-secret|fake-password|private-host') 'CREDENTIAL_LEAK'}
  Test 'quoted-spaced-password-redacted' {$result=Format ([InvalidOperationException]::new('{"password":"synthetic password with spaces"}'));Need ($result.message -notmatch 'synthetic password|with spaces') 'QUOTED_SECRET_LEAK'}
  Test 'long-opaque-controller-secret-redacted' {$result=Format ([InvalidOperationException]::new(('a'*64)));Need ($result.message -notmatch 'a{24}') 'OPAQUE_SECRET_LEAK'}
  Test 'inner-messages-use-the-same-redaction' {$result=Format ([InvalidOperationException]::new('Outer',[InvalidOperationException]::new('password=inner-secret-sentinel')));Need ($result.exceptionChain[1].message -notmatch 'inner-secret-sentinel') 'INNER_SECRET_LEAK'}
  Test 'inner-chain-depth-is-bounded-and-labelled' {$exception=[InvalidOperationException]::new('inner');1..10|ForEach-Object{$exception=[InvalidOperationException]::new('wrapped',$exception)};$result=Format $exception;Need ($result.exceptionChain.Count -eq 6 -and $result.innerDepthLimitReached) 'DEPTH_BOUND_LOST'}
  Test 'message-limit-is-utf8-byte-bound' {$result=Format ([InvalidOperationException]::new(('界'*2000)));$bytes=[Text.Encoding]::UTF8.GetBytes($result.message);Need ($bytes.Length -le 512 -and ([Text.UTF8Encoding]::new($false,$true)).GetString($bytes) -ceq $result.message) 'MESSAGE_BYTE_BOUND_LOST'}
  Test 'unsafe-controls-are-removed' {$result=Format ([InvalidOperationException]::new("synthetic`e[31m error`0`a"));Need ($result.message -notmatch '[\x00-\x08\x1b]') 'CONTROL_LEAK'}
  Test 'safe-stage-is-preserved-without-source-path' {$result=Format ([InvalidOperationException]::new('safe'));Need ($result.stage -ceq 'fixture-listeners-start' -and $result.source -ceq 'service-acceptance/run.ps1' -and $result.redacted) 'STAGE_LOST'}
  Test 'diagnostic-json-is-bounded-and-contains-no-stack' {$exception=[InvalidOperationException]::new(('"'*2000));1..6|ForEach-Object{$exception=[InvalidOperationException]::new(('"'*2000),$exception)};$result=Format $exception;$json=$result|ConvertTo-Json -Depth 12 -Compress;Need ([Text.Encoding]::UTF8.GetByteCount($json) -le 16384 -and $json -notmatch 'StackTrace|TargetObject|Data\":') 'RECEIPT_BOUND_OR_STACK_LEAK'}
  & (Join-Path $PSScriptRoot 'validate-source.ps1') -Workspace $Workspace
  if(-not $?){throw 'SOURCE_VALIDATION_FAILED'}
  'EXCEPTION_DIAGNOSTICS_PASS passed='+$script:passed+' failed=0 certificateCreated=false certificateStoreOpened=false socketOpened=false nativeStarted=false serviceInstalled=false'
}finally{$currentProcess.ProcessorAffinity=$originalAffinity;$currentProcess.Dispose()}
