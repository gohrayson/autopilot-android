# One focused pure observer-contract probe. Reconstructs the required baseline
# fields from a retained receipt and supplies an explicitly synthetic alias
# change; does not claim to reconstruct the unretained failing runtime inputs.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
if($PSVersionTable.PSVersion -lt [Version]'7.4'){throw 'CANONICAL_HARNESS_POWERSHELL74_REQUIRED'}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
try{
  $process.ProcessorAffinity=[IntPtr]3
  foreach($source in @(@{file='android\tools\windows-whole-device-tun-lab.ps1';names=@('Get-TextSha','Test-OwnedSignedDriver','Get-DriverPackageFingerprint','Test-SignedPackageContinuity')},@{file='scripts\tun-service-acceptance\run.ps1';names=@('Need','Measure-DriverEvidencePredicate','Get-DriverBindingEvidence','Get-DriverPackageDifference','Get-DriverContinuityEvidence','Test-SignedPackageContinuity')})){
    if($source.file.StartsWith('scripts\')){$script:canonicalSignedPackageContinuity=${function:Test-SignedPackageContinuity}}
    $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($Workspace,$source.file),[ref]$tokens,[ref]$errors);if($errors.Count){throw 'DRIVER_OBSERVER_SOURCE_PARSE_FAILED'}
    foreach($name in $source.names){$found=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object Name -CEQ $name);if($found.Count -ne 1){throw 'PURE_DRIVER_OBSERVER_FUNCTION_MISSING'};. ([scriptblock]::Create($found[0].Extent.Text))}
  }
  $archive=[IO.Path]::Combine($Workspace,'.data\tun-060\whole-device-48163072991-16219560722.zip');$sha=[Security.Cryptography.SHA256]::Create();try{$hash=[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($archive))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()};Need ($hash -ceq '45e1b05cd0337859cf81500c7bf8f7f7ebef572658522a45aae6796aabe91ef5') 'ACTUAL_DRIVER_RECEIPT_HASH_MISMATCH'
  $zip=[IO.Compression.ZipFile]::OpenRead($archive);try{$entry=@($zip.Entries|Where-Object Name -CEQ 'service-acceptance.json');Need ($entry.Count -eq 1) 'DRIVER_RECEIPT_MISSING';$reader=[IO.StreamReader]::new($entry[0].Open());try{$actual=$reader.ReadToEnd()|ConvertFrom-Json}finally{$reader.Dispose()}}finally{$zip.Dispose()}
  $proof=$actual.driverObservations[0].proof
  $binding=[pscustomobject]@{InstanceId=$proof.pnpInstanceId;InfName=$proof.infName;Provider=$proof.provider;Version=$proof.version}
  $row=[pscustomobject]@{DeviceID=$proof.pnpInstanceId;IsSigned=[bool]$proof.signed;DriverProviderName=$proof.provider;InfName=$proof.infName;DriverVersion=$proof.version;Signer=$proof.signer}
  $prior=[pscustomobject]@{phase='stop';binding=$binding;signedDriver=$row;package=$proof.packageProof};$receipt=[ordered]@{driverContinuityObservation=$null}
  $canonical=& $script:canonicalSignedPackageContinuity $binding $proof.packageProof $prior;$observed=Test-SignedPackageContinuity $binding $proof.packageProof $prior
  Need ($canonical -is [bool] -and $observed -is [bool] -and $canonical -and $observed -and $null -eq $receipt.driverContinuityObservation) 'CANONICAL_ACCEPTANCE_CHANGED'
  $changedBinding=[pscustomobject]@{InstanceId=$proof.pnpInstanceId;InfName='oem14.inf';Provider=$proof.provider;Version=$proof.version};$changedPackage=$proof.packageProof|ConvertTo-Json -Depth 12 -Compress|ConvertFrom-Json;$changedPackage.infName='oem14.inf'
  $canonical=& $script:canonicalSignedPackageContinuity $changedBinding $changedPackage $prior;$observed=Test-SignedPackageContinuity $changedBinding $changedPackage $prior;$diagnostic=$receipt.driverContinuityObservation
  Need ($canonical -is [bool] -and $observed -is [bool] -and -not $canonical -and -not $observed -and $null -ne $diagnostic) 'CANONICAL_REJECTION_CHANGED'
  Need ($diagnostic.priorPhaseIsStop -and $diagnostic.priorOwnedSignedRow -and $diagnostic.priorInfVersionMatches -and $diagnostic.currentPackageVsBindingMatches -and -not $diagnostic.currentVsPriorInfProviderVersionMatches -and $diagnostic.currentFingerprintPresent -and $diagnostic.priorFingerprintPresent -and -not $diagnostic.fingerprintsEqual -and $diagnostic.currentBinding.infName -ceq 'oem14.inf' -and $diagnostic.priorBinding.infName -ceq 'oem13.inf') 'FALSE_INPUT_PREDICATES_LOST'
  $json=$diagnostic|ConvertTo-Json -Depth 10 -Compress;Need ([Text.Encoding]::UTF8.GetByteCount($json) -le 16384 -and -not $diagnostic.additionalSystemQueries -and -not $diagnostic.rawRowsRetained -and $json -notmatch 'SWD\\|FileRepository|C:\\|DeviceID|\"signerSubject\"\s*:|rawRows\":\[') 'DRIVER_OBSERVER_PRIVACY_OR_BOUND_FAILED'
  'DRIVER_CONTINUITY_OBSERVER_PASS canonicalTruePreserved=true canonicalFalsePreserved=true falsePredicatesRetained=true syntheticCurrentAlias=true noExtraSystemQueries=true rawRowsRetained=false evidenceBoundBytes=16384 cimQueried=false packageRead=false nativeStarted=false serviceInstalled=false'
}finally{$process.ProcessorAffinity=$affinity;$process.Dispose()}
