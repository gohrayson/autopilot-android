# Pure preparation validation. This never imports runtime helper functions,
# compiles/executes native code, elevates, installs a service, or changes a NIC.
[CmdletBinding()]
param([string]$Workspace=(Split-Path (Split-Path $PSScriptRoot)))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$Workspace=[IO.Path]::GetFullPath($Workspace)
function Parse([string]$Relative){$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $Workspace $Relative),[ref]$tokens,[ref]$errors);if($errors.Count){throw ('SOURCE_PARSE_FAILED '+$Relative)};return $ast}
$run=Parse 'scripts/tun-service-acceptance/run.ps1'
$null=Parse 'src/main/tun/service-setup.ps1'
$support=Parse 'android/tools/windows-whole-device-tun-lab.ps1'
$assignments=@($run.FindAll({param($node)$node -is [Management.Automation.Language.AssignmentStatementAst]},$true)|Where-Object {$_.Left.Extent.Text -ceq '$functionNames'})
if($assignments.Count -ne 1){throw 'FIXTURE_FUNCTION_ALLOWLIST_MISSING'}
$array=$assignments[0].Right.Expression
if($array -isnot [Management.Automation.Language.ArrayExpressionAst] -or $array.SubExpression.Statements.Count -ne 1 -or $array.SubExpression.Statements[0].PipelineElements.Count -ne 1){throw 'FIXTURE_FUNCTION_ALLOWLIST_NOT_LITERAL'}
$array=$array.SubExpression.Statements[0].PipelineElements[0].Expression
if($array -isnot [Management.Automation.Language.ArrayLiteralAst]){throw 'FIXTURE_FUNCTION_ALLOWLIST_NOT_LITERAL'}
$names=@(foreach($item in $array.Elements){if($item -isnot [Management.Automation.Language.StringConstantExpressionAst]){throw 'FIXTURE_FUNCTION_ALLOWLIST_NOT_CONSTANT'};$item.Value})
if($names.Count -lt 1 -or @($names|Sort-Object -Unique).Count -ne $names.Count){throw 'FIXTURE_FUNCTION_ALLOWLIST_INVALID'}
foreach($name in $names){$matches=@($support.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ $name);if($matches.Count -ne 1){throw ('FIXTURE_FUNCTION_MISSING '+$name)}}
foreach($name in @('pins','fixtureSource')){$matches=@($support.FindAll({param($node)$node -is [Management.Automation.Language.AssignmentStatementAst]},$true)|Where-Object {$_.Left.Extent.Text -ceq ('$'+$name)});if($matches.Count -ne 1){throw ('FIXTURE_LITERAL_MISSING '+$name)};$expression=$matches[0].Right.Expression;if($name -ceq 'pins'){if($expression -isnot [Management.Automation.Language.ConvertExpressionAst] -or $expression.Type.TypeName.FullName -cne 'ordered' -or $expression.Child -isnot [Management.Automation.Language.HashtableAst]){throw 'PIN_LITERAL_SHAPE'};$value=$expression.Child.SafeGetValue();if($value.exeSha256 -cne 'b5c5fe6acefc43e5fdd057ad7a3640e746c638ea0f659ca014b4c9996067ebbf'){throw 'NATIVE_PIN_MISMATCH'}}else{if($expression -isnot [Management.Automation.Language.StringConstantExpressionAst]){throw 'C_SHARP_LITERAL_SHAPE'};$value=$expression.Value;if(-not $value.Contains('public sealed class WholeDeviceFixture') -or -not $value.Contains('public static class RestrictedBackend')){throw 'RESTRICTED_FIXTURE_SOURCE_MISSING'}}}
$text=$run.Extent.Text
foreach($required in @('github-hosted','workflow_dispatch','gohrayson/autopilot-android','LocalSystem','CLIENT_DIRECT_PARENT_REQUIRED','CLIENT_PARENT_IDENTITY','policyConnectionsClosed','capture-crash','broker-crash','parent-crash','Assert-Cleanup','Probe-SystemDns','Probe-DataPlane','Get-AuthenticodeSignature','ContainsEmbeddedDll','realProviderCoverage=$false')){if(-not $text.Contains($required)){throw ('ACCEPTANCE_GATE_MISSING '+$required)}}
foreach($required in @('Save-BackendDiagnostics','backendLogs','maximumTailBytesPerStream','backendDiagnostics','failedStage')){if(-not $text.Contains($required)){throw ('BOUNDED_DIAGNOSTIC_GATE_MISSING '+$required)}}
foreach($required in @('Get-SafeExceptionDiagnostic','exceptionChain','hResultHex','nativeErrorCode','socketErrorCode','fixture-ca-root-sign','fixture-ca-leaf-sign','fixture-ca-store-verify','fixture-listeners-start','fixture-parent-config-write','retained-literal-address','syntheticAddressReturned=$false','applicationDnsLookup=$false')){if(-not $text.Contains($required)){throw ('STAGED_EXCEPTION_OR_ADDRESS_GATE_MISSING '+$required)}}
foreach($required in @('Select-SetupReceiptEvidence','setupReceipt','OwnedFixtureLeafKey]::Create','ownedLeafKey.Proof()','ownedLeafKey.CloseAndDelete()','absentAfterCleanup')){if(-not $text.Contains($required)){throw ('SETUP_EVIDENCE_OR_OWNED_TLS_KEY_GATE_MISSING '+$required)}}
foreach($required in @('fixture.StrictDohPreflight','strictDohPreflight','Select-TlsDiagnosticEvidence','fixture.TlsDiagnostics.ToArray()','messagesIncluded=$false')){if(-not $text.Contains($required)){throw ('CANONICAL_STRICT_TLS_EVIDENCE_MISSING '+$required)}}
foreach($required in @('OwnedDesktopProof()','CloseOwnedDesktop()','Assert-OrdinaryChildrenExited','Track-OrdinaryChild','parent-crash-inherited-job','before-owned-desktop-close')){if(-not $text.Contains($required)){throw ('OWNED_RESOURCE_OBSERVATION_MISSING '+$required)}}
$parentSource=Get-Content -LiteralPath (Join-Path $Workspace 'scripts/tun-service-acceptance/fixture-parent.cs') -Raw
foreach($required in @('RedirectStandardOutput=true','RedirectStandardError=true','FixtureLogBuffer','MaximumTailBytes=2048','CapacityChars=32768','value.Attach(process);value.SetStage("identity")','backends.Add(tag,value)','FixtureLogSanitizer.Tail')){if(-not $parentSource.Contains($required)){throw ('CHILD_DIAGNOSTIC_CAPTURE_MISSING '+$required)}}
if(-not $parentSource.Contains('WinGuard.BindBrokerLifetime()') -or -not $parentSource.Contains('GetProcessTimes(retained')){throw 'ATOMIC_INHERITED_JOB_OR_BIRTH_PROOF_MISSING'}
foreach($forbidden in @('SkipCertificateCheck','DangerousAcceptAnyServerCertificateValidator','ServerCertificateValidationCallback','pnputil /delete-driver','netsh winsock reset','netsh int ip reset')){if($text.Contains($forbidden)){throw ('FORBIDDEN_GLOBAL_OR_TLS_BYPASS '+$forbidden)}}
$workflow=Get-Content -LiteralPath (Join-Path $Workspace 'android/ci/windows-tun-service-acceptance.yml') -Raw
foreach($required in @('runs-on: windows-2022','workflow_dispatch','persist-credentials: false','retention-days: 7','scripts/tun-service-acceptance/run.ps1 -DisposableRunner')){if(-not $workflow.Contains($required)){throw ('WORKFLOW_GATE_MISSING '+$required)}}
if($workflow -match '(?m)^\s*runs-on:.*self-hosted'){throw 'SELF_HOSTED_RUNTIME_FORBIDDEN'}
$guard=$text.IndexOf("if(-not `$DisposableRunner")
$firstMutation=$text.IndexOf('$null=New-Item')
if($guard -lt 0 -or $firstMutation -le $guard){throw 'HOSTED_GUARD_ORDER_INVALID'}
'TUN_SERVICE_ACCEPTANCE_SOURCE_VALIDATION_PASS runtimeExecuted=false serviceInstalled=false driverActivated=false'
