# Read-only Framework 5.1 probe of the actual administrator-script bootstrap.
# AST imports named functions only; setup top-level and service/native APIs are
# never executed. The deliberately bad module path is process-local and restored.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
$oldModulePath=$env:PSModulePath;$oldAutoloadVariable=$ExecutionContext.SessionState.PSVariable.Get('PSModuleAutoLoadingPreference');$oldAutoload=$null;if($null -ne $oldAutoloadVariable){$oldAutoload=$oldAutoloadVariable.Value}
try{
  $process.ProcessorAffinity=[IntPtr]3
  if($PSVersionTable.PSVersion.Major -ne 5 -or ![Environment]::Is64BitProcess){throw 'FRAMEWORK_51_X64_PROBE_REQUIRED'}
  $source=[IO.Path]::Combine($Workspace,'src\main\tun\service-setup.ps1')
  $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
  if($errors.Count){throw 'SETUP_SOURCE_PARSE_FAILED'}
  $functions=$ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)
  foreach($name in @('Assert-SetupOsPath','Get-SetupModuleCatalog','Initialize-TrustedSetupModules','Hash-Bytes')){
    $found=$null;$count=0;foreach($function in $functions){if($function.Name -ceq $name){$found=$function;$count++}}
    if($count -ne 1){throw 'SETUP_BOOTSTRAP_FUNCTION_MISSING'}
    . ([scriptblock]::Create($found.Extent.Text))
  }
  $script:passed=0
  function Need([bool]$value,[string]$code){if(!$value){throw $code}}
  function Test([string]$name,[scriptblock]$run){& $run;$script:passed++;'SETUP_MODULE_CASE_PASS '+$name}
  $fixedRoot=[IO.Path]::Combine([Environment]::SystemDirectory,'WindowsPowerShell\v1.0\Modules')
  $env:PSModulePath=[IO.Path]::Combine([IO.Path]::GetTempPath(),'AutopilotSyntheticUntrustedModules')
  Test 'production-bootstrap-ignores-synthetic-ambient-module-path' {Initialize-TrustedSetupModules;Need ($env:PSModulePath -ceq $fixedRoot) 'AMBIENT_MODULE_PATH_RETAINED'}
  Test 'process-runspace-autoload-is-disabled' {Need ($PSModuleAutoLoadingPreference -ceq 'None') 'AUTOLOAD_STILL_ENABLED'}
  Test 'effective-providers-are-closed-os-cmdlets' {
    foreach($entry in (Get-SetupModuleCatalog)){foreach($name in $entry.commands){$command=Microsoft.PowerShell.Core\Get-Command $name;Need ($command.CommandType -eq 'Cmdlet' -and $command.ModuleName -ceq $entry.name) 'EFFECTIVE_PROVIDER_CHANGED';'SETUP_MODULE_PROVIDER '+$name+' module='+$command.ModuleName+' assembly='+[IO.Path]::GetFileName($command.ImplementingType.Assembly.Location)}}
  }
  Test 'every-external-production-command-has-an-explicit-provider' {
    $allowed=@('Microsoft.PowerShell.Core\Get-Command','Microsoft.PowerShell.Core\Import-Module');foreach($entry in (Get-SetupModuleCatalog)){$allowed+=$entry.commands};foreach($function in $functions){$allowed+=$function.Name}
    foreach($command in $ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst]},$true)){Need ($command.GetCommandName() -cin $allowed) 'PRODUCTION_COMMAND_NOT_IN_TRUSTED_CATALOG'}
  }
  Test 'bootstrap-precedes-json-and-native-helper-compilation' {
    $text=$ast.Extent.Text;$call=$text.IndexOf("`nInitialize-TrustedSetupModules`n");Need ($call -ge 0 -and $call -lt $text.IndexOf('$cfg=') -and $call -lt $text.IndexOf("`nAdd-Type -TypeDefinition")) 'BOOTSTRAP_ORDER_INVALID'
  }
  Test 'managed-assembly-hash-matches-protected-utility-reference' {
    $reference=Microsoft.PowerShell.Core\Get-Command Get-FileHash;Need ($reference.ModuleName -ceq 'Microsoft.PowerShell.Utility' -and $reference.CommandType -eq 'Function') 'HASH_REFERENCE_PROVIDER_CHANGED'
    Need ($reference.ScriptBlock.File.StartsWith($fixedRoot+'\Microsoft.PowerShell.Utility\',[StringComparison]::OrdinalIgnoreCase)) 'HASH_REFERENCE_NOT_PROTECTED_OS_MODULE'
    Assert-SetupOsPath $reference.ScriptBlock.File $false
    $managed=Hash-Bytes ([IO.File]::ReadAllBytes($source));$referenceHash=(Microsoft.PowerShell.Utility\Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToLowerInvariant()
    Need ($managed -ceq $referenceHash -and $managed -cmatch '^[a-f0-9]{64}$') 'MANAGED_HASH_MISMATCH';'SETUP_MODULE_HASH_EQUAL sha256='+$managed
  }
  Test 'production-hashing-has-no-get-filehash-command' {
    foreach($command in $ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst]},$true)){Need ($command.GetCommandName() -ine 'Get-FileHash') 'AMBIENT_HASH_COMMAND_REMAINS'}
  }
  Test 'repository-path-is-rejected-as-os-module-authority' {
    $rejected=$false;try{Assert-SetupOsPath $source $false}catch{$rejected=$_.Exception.Message -cmatch 'SETUP_OS_PATH'};Need $rejected 'UNPROTECTED_AUTHORITY_ACCEPTED'
  }
  'SETUP_MODULES_PASS passed='+$script:passed+' failed=0 powershell='+$PSVersionTable.PSVersion.ToString()+' elevatedOperation=false serviceInstalled=false nativeStarted=false machineEnvironmentChanged=false'
}finally{$env:PSModulePath=$oldModulePath;if($null -ne $oldAutoloadVariable){$script:PSModuleAutoLoadingPreference=$oldAutoload}else{$ExecutionContext.SessionState.PSVariable.Remove('PSModuleAutoLoadingPreference')};$process.ProcessorAffinity=$affinity;$process.Dispose()}
