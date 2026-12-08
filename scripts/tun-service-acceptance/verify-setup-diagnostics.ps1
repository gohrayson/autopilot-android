# Pure production setup formatter -> JSON -> harness evidence receiver tests.
# Intended for Framework PowerShell 5.1 too. No administrator operation, native
# helper compilation, certificate/key, service, desktop, or socket is invoked.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=Split-Path (Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path))}
$currentProcess=[Diagnostics.Process]::GetCurrentProcess();$originalAffinity=$currentProcess.ProcessorAffinity
try{
  $currentProcess.ProcessorAffinity=[IntPtr]3
  foreach($source in @(@{file='src/main/tun/service-setup.ps1';names=@('Get-SetupFailure','Get-SetupResultBytes')},@{file='scripts/tun-service-acceptance/run.ps1';names=@('Need','Select-SetupReceiptEvidence','Select-TlsDiagnosticEvidence')})){
    $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $Workspace $source.file),[ref]$tokens,[ref]$errors);if($errors.Count){throw 'SOURCE_PARSE_FAILED'}
    foreach($name in $source.names){$matches=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ $name);if($matches.Count -ne 1){throw 'PURE_SETUP_FUNCTION_MISSING'};. ([scriptblock]::Create($matches[0].Extent.Text))}
  }
  $script:passed=0;$stage='payload-native'
  function Test([string]$Name,[scriptblock]$Run){& $Run;$script:passed++;'SETUP_DIAGNOSTIC_CASE_PASS '+$Name}
  function Fail([Exception]$Exception){return Get-SetupFailure ([Management.Automation.ErrorRecord]::new($Exception,'SYNTHETIC_ONLY',[Management.Automation.ErrorCategory]::NotSpecified,$null))}
  function Value([Exception]$Exception){$failure=Fail $Exception;$bytes=Get-SetupResultBytes 'failed' $failure.code $failure.diagnostic;return [Text.Encoding]::UTF8.GetString($bytes)|ConvertFrom-Json}
  function Reject([scriptblock]$Run){$rejected=$false;try{$null=& $Run}catch{$rejected=$true};Need $rejected 'INVALID_RECEIPT_ACCEPTED'}
  Test 'closed-outer-code-preserved' {$result=Fail ([IO.IOException]::new('SETUP_INSTALLED_OWNER'));Need ($result.code -ceq 'SETUP_INSTALLED_OWNER') 'OUTER_CODE_LOST'}
  Test 'closed-inner-code-survives-powershell-style-wrapper' {$result=Fail ([Reflection.TargetInvocationException]::new('Exception calling Pin with arguments',[IO.IOException]::new('UNSAFE_PATH')));Need ($result.code -ceq 'UNSAFE_PATH' -and $result.diagnostic.exceptionChain[1].code -ceq 'UNSAFE_PATH') 'INNER_CODE_LOST'}
  Test 'first-safe-code-wins' {$result=Fail ([InvalidOperationException]::new('FIRST_SAFE_CODE',[IO.IOException]::new('SECOND_SAFE_CODE')));Need ($result.code -ceq 'FIRST_SAFE_CODE') 'FIRST_CODE_REPLACED'}
  Test 'first-generic-safe-code-is-not-replaced' {$result=Fail ([InvalidOperationException]::new('SERVICE_SETUP_FAILED',[IO.IOException]::new('SECOND_SAFE_CODE')));Need ($result.code -ceq 'SERVICE_SETUP_FAILED') 'FIRST_GENERIC_CODE_REPLACED'}
  Test 'unknown-message-stays-generic-and-private' {$result=Value ([InvalidOperationException]::new('open C:\Users\private-owner\secret.json password=private-secret-token'));$json=$result|ConvertTo-Json -Depth 12 -Compress;Need ($result.code -ceq 'SERVICE_SETUP_FAILED' -and $json -notmatch 'private-owner|secret.json|private-secret-token|message|StackTrace|TargetObject') 'PRIVATE_MESSAGE_LEAK'}
  Test 'native-hresult-and-error-code-retained' {$result=Value ([Reflection.TargetInvocationException]::new('wrapper',[ComponentModel.Win32Exception]::new(5,'Synthetic access denied')));$frame=$result.diagnostic.exceptionChain[1];Need ($frame.nativeErrorCode -eq 5 -and $frame.hResultHex -cmatch '^0x[0-9a-f]{8}$') 'NATIVE_CODE_LOST'}
  Test 'socket-code-retained-without-message' {$result=Value ([Net.Sockets.SocketException]::new(10013));Need ($result.diagnostic.exceptionChain[0].socketErrorCode -ceq 'AccessDenied' -and $result.diagnostic.exceptionChain[0].nativeErrorCode -eq 10013) 'SOCKET_CODE_LOST'}
  Test 'inner-chain-bound-retained' {$exception=[InvalidOperationException]::new('inner message');1..10|ForEach-Object{$exception=[InvalidOperationException]::new('outer message',$exception)};$result=Value $exception;Need ($result.diagnostic.exceptionChain.Count -eq 6 -and $result.diagnostic.innerDepthLimitReached) 'CHAIN_NOT_BOUNDED'}
  Test 'actual-formatter-json-receiver-pipeline' {$result=Select-SetupReceiptEvidence (Value ([Reflection.TargetInvocationException]::new('wrapper',[IO.IOException]::new('FILE_IDENTITY_CHANGED'))));Need ($result.code -ceq 'FILE_IDENTITY_CHANGED' -and $result.diagnostic.stage -ceq 'payload-native' -and $result.diagnostic.source -ceq 'service-setup.ps1') 'PIPELINE_CONTRACT_BROKEN'}
  Test 'receiver-rejects-raw-message-field' {$value=Value ([InvalidOperationException]::new('safe'));$value.diagnostic.exceptionChain[0]|Add-Member NoteProperty message 'C:\private\token';Reject {Select-SetupReceiptEvidence $value}}
  Test 'receiver-rejects-unknown-top-field' {$value=Value ([InvalidOperationException]::new('safe'));$value|Add-Member NoteProperty rawConfig 'sensitive';Reject {Select-SetupReceiptEvidence $value}}
  Test 'receiver-rejects-boolean-schema-version' {$value=Value ([InvalidOperationException]::new('safe'));$value.diagnostic.schemaVersion=$true;Reject {Select-SetupReceiptEvidence $value}}
  Test 'receiver-rejects-boolean-depth' {$value=Value ([InvalidOperationException]::new('safe'));$value.diagnostic.exceptionChain[0].depth=$false;Reject {Select-SetupReceiptEvidence $value}}
  Test 'receiver-rejects-hresult-encoding-mismatch' {$value=Value ([InvalidOperationException]::new('safe'));$value.diagnostic.exceptionChain[0].hResultHex='0x00000000';Reject {Select-SetupReceiptEvidence $value}}
  Test 'receiver-rejects-source-path' {$value=Value ([InvalidOperationException]::new('safe'));$value.diagnostic.source='C:\private\service-setup.ps1';Reject {Select-SetupReceiptEvidence $value}}
  Test 'receiver-rejects-more-than-six-frames' {$value=Value ([InvalidOperationException]::new('safe'));$value.diagnostic.exceptionChain=@($value.diagnostic.exceptionChain[0])*7;Reject {Select-SetupReceiptEvidence $value}}
  Test 'installing-and-complete-old-shape-remain-valid' {foreach($state in @('installing','complete')){$bytes=Get-SetupResultBytes $state 'SERVICE_SETUP_RUNNING';$value=[Text.Encoding]::UTF8.GetString($bytes)|ConvertFrom-Json;$result=Select-SetupReceiptEvidence $value;Need ($result.state -ceq $state) 'PROGRESS_RECEIPT_BROKEN'}}
  Test 'producer-receipt-bound-is-enforced' {$saved=$stage;try{$stage='x'*17000;Reject {Get-SetupResultBytes 'failed' 'SERVICE_SETUP_FAILED'}}finally{$stage=$saved}}
  function TlsRow {return @{role='client';stage='client-authenticate';success=$false;hasPrivateKey=$true;messagesIncluded=$false;frames=@(@{depth=0;type='Win32Exception';hResult=-2146233087;hResultHex='0x80131501';nativeErrorCode=5})}}
  Test 'tls-native-code-survives-message-free-whitelist' {$safe=Select-TlsDiagnosticEvidence @((TlsRow));Need ($safe.Count -eq 1 -and $safe[0].frames[0].nativeErrorCode -eq 5 -and -not $safe[0].messagesIncluded) 'TLS_NATIVE_CODE_LOST'}
  Test 'tls-extra-private-fields-are-never-forwarded' {$row=TlsRow;$row.frames[0].message='C:\private\token';$row.rawSecret='private-secret';$safe=Select-TlsDiagnosticEvidence @($row);$json=$safe|ConvertTo-Json -Depth 12 -Compress;Need ($json -notmatch 'private-secret|C:|message\":|rawSecret') 'TLS_PRIVATE_FIELD_LEAK'}
  Test 'tls-diagnostic-count-bound-enforced' {$rows=@((TlsRow))*17;Reject {Select-TlsDiagnosticEvidence $rows}}
  Test 'tls-message-included-claim-rejected' {$row=TlsRow;$row.messagesIncluded=$true;Reject {Select-TlsDiagnosticEvidence @($row)}}
  Test 'empty-tls-diagnostics-stay-an-empty-array' {$safe=Select-TlsDiagnosticEvidence @();Need ($safe -is [array] -and $safe.Count -eq 0) 'EMPTY_TLS_SHAPE_CHANGED'}
  'SETUP_DIAGNOSTICS_PASS passed='+$script:passed+' failed=0 powershell='+$PSVersionTable.PSVersion.ToString()+' elevatedOperation=false serviceInstalled=false certificateCreated=false socketOpened=false'
}finally{$currentProcess.ProcessorAffinity=$originalAffinity;$currentProcess.Dispose()}
