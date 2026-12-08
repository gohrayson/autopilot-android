# Actual harness assertion under StrictMode with complete synthetic RPC replies.
# AST imports only Need and one assertion; no harness top-level/native APIs run.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
try{
  $process.ProcessorAffinity=[IntPtr]3
  $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($Workspace,'scripts\tun-service-acceptance\run.ps1'),[ref]$tokens,[ref]$errors);if($errors.Count){throw 'REPLY_ASSERTION_SOURCE_PARSE_FAILED'}
  $needs=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ 'Need');if($needs.Count -ne 1){throw 'ACTUAL_NEED_FUNCTION_MISSING'};. ([scriptblock]::Create($needs[0].Extent.Text))
  $calls=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst]},$true)|Where-Object {$_.GetCommandName() -ceq 'Need' -and $_.Extent.Text.Contains("'Real service start did not reach running state.'")});if($calls.Count -ne 1){throw 'ACTUAL_START_ASSERTION_MISSING'};$assertion=[scriptblock]::Create($calls[0].Extent.Text)
  $script:passed=0
  function Test([string]$name,[scriptblock]$run){& $run;$script:passed++;'REPLY_OPTIONALITY_CASE_PASS '+$name}
  function Reply {return '{"protocolVersion":1,"ok":true,"serviceVersion":"1.0.0","pid":42,"manifestSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","phase":"running","sessionId":"11111111111111111111111111111111","capturePid":43,"backendPid":44,"backendPort":7891,"cleanupPending":false,"restorationVerified":false,"cleanupOutcome":"none","policyConnectionsClosed":false}'|ConvertFrom-Json}
  function ExpectedFailure($reply,[bool]$requiredMissing){$started=$reply;$errorRecord=$null;try{& $assertion}catch{$errorRecord=$_};Need ($null -ne $errorRecord) 'INVALID_REPLY_ACCEPTED';if($requiredMissing){Need ($errorRecord.Exception -is [Management.Automation.PropertyNotFoundException]) 'REQUIRED_FIELD_STRICTNESS_WEAKENED'}else{Need ($errorRecord.Exception.Message -ceq 'Real service start did not reach running state.') 'OPTIONAL_CODE_PROPERTY_MASKED_RESULT'}}
  Test 'full-success-reply-with-no-optional-code-passes' {$started=Reply;Need ($null -eq $started.PSObject.Properties['code']) 'SUCCESS_FIXTURE_HAS_OPTIONAL_CODE';& $assertion}
  Test 'coded-failure-without-success-phase-reaches-real-assertion' {ExpectedFailure ('{"protocolVersion":1,"ok":false,"code":"CAPTURE_NOT_READY"}'|ConvertFrom-Json) $false}
  Test 'full-error-status-with-code-fails-with-stable-message' {$value=Reply;$value.phase='error';$value|Add-Member NoteProperty code 'CAPTURE_NOT_READY';ExpectedFailure $value $false}
  Test 'full-nonrunning-status-without-optional-code-still-fails' {$value=Reply;$value.phase='starting';ExpectedFailure $value $false}
  Test 'missing-required-phase-still-rejects-under-strict-mode' {$value=Reply;$value.PSObject.Properties.Remove('phase');ExpectedFailure $value $true}
  Test 'missing-required-ok-still-rejects-under-strict-mode' {$value=Reply;$value.PSObject.Properties.Remove('ok');ExpectedFailure $value $true}
  'REPLY_OPTIONALITY_PASS passed='+$script:passed+' failed=0 harnessTopLevelExecuted=false assemblyLoaded=false nativeStarted=false serviceInstalled=false socketOpened=false'
}finally{$process.ProcessorAffinity=$affinity;$process.Dispose()}
