param([Parameter(Mandatory=$true)][string]$ConfigBase64)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
function Assert-SetupOsPath([string]$path,[bool]$directory){
  # This bootstrap cannot use cmdlets from a not-yet-trusted module. Anchor OS
  # files to the native SystemDirectory, inspect every descendant with .NET,
  # and reject reparse points or write access granted outside OS authorities.
  $system=[Environment]::SystemDirectory;$windows=[IO.Directory]::GetParent($system).FullName
  $full=[IO.Path]::GetFullPath($path).TrimEnd('\')
  if($full -ine $path.TrimEnd('\') -or ($full -ine $windows -and !$full.StartsWith($windows+'\',[StringComparison]::OrdinalIgnoreCase))){throw 'SETUP_OS_PATH'}
  $drive=[IO.DirectoryInfo]::new([IO.Path]::GetPathRoot($full));if($drive.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'SETUP_OS_REPARSE'}
  $allowed=@('S-1-5-32-544','S-1-5-18','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
  $writes=[Security.AccessControl.FileSystemRights]::Write -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
  $cursor=$windows;$relative=$full.Substring($windows.Length).TrimStart('\');$parts=@();if($relative){$parts=$relative.Split('\')}
  for($i=-1;$i -lt $parts.Count;$i++){
    if($i -ge 0){$cursor=[IO.Path]::Combine($cursor,$parts[$i])}
    $isDirectory=($i -lt $parts.Count-1 -or $directory)
    if($isDirectory){$item=[IO.DirectoryInfo]::new($cursor)}else{$item=[IO.FileInfo]::new($cursor)}
    if(!$item.Exists -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SETUP_OS_REPARSE'}
    $acl=$item.GetAccessControl();if($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $allowed){throw 'SETUP_OS_OWNER'}
    foreach($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){if($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and !($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and $rule.IdentityReference.Value -notin $allowed -and ($rule.FileSystemRights -band $writes)){throw 'SETUP_OS_WRITABLE'}}
  }
}
function Get-SetupModuleCatalog {
  return @(
    @{name='Microsoft.PowerShell.Core';commands=@('Where-Object')},
    @{name='Microsoft.PowerShell.Utility';commands=@('Add-Type','ConvertFrom-Json','ConvertTo-Json','New-Object')},
    @{name='Microsoft.PowerShell.Management';commands=@('Get-Item','Get-Process','Get-Service','Join-Path','New-Service','Set-Service','Split-Path','Start-Service','Stop-Service','Test-Path')},
    @{name='CimCmdlets';commands=@('Get-CimInstance','Invoke-CimMethod')}
  )
}
function Initialize-TrustedSetupModules {
  if(![Environment]::Is64BitProcess){throw 'SETUP_X64_REQUIRED'}
  $system=[Environment]::SystemDirectory;$windows=[IO.Directory]::GetParent($system).FullName
  $root=[IO.Path]::Combine($system,'WindowsPowerShell\v1.0\Modules')
  # Only this setup process/runspace changes. No machine/user environment,
  # execution policy, module installation, or original caller state is changed.
  $env:PSModulePath=$root;$script:PSModuleAutoLoadingPreference='None'
  Assert-SetupOsPath $root $true
  foreach($entry in (Get-SetupModuleCatalog)){
    # Core is the already-loaded engine snap-in, not a discoverable module.
    if($entry.name -cne 'Microsoft.PowerShell.Core'){
      $manifest=[IO.Path]::Combine($root,$entry.name+'\'+$entry.name+'.psd1')
      Assert-SetupOsPath $manifest $false
      Microsoft.PowerShell.Core\Import-Module -Name $manifest -ErrorAction Stop
    }
    foreach($name in $entry.commands){
      $command=Microsoft.PowerShell.Core\Get-Command -Name $name -ErrorAction Stop
      if($command.CommandType -ne [Management.Automation.CommandTypes]::Cmdlet -or $command.ModuleName -cne $entry.name -or $null -eq $command.ImplementingType){throw 'SETUP_OS_COMMAND_PROVIDER'}
      # CimCmdlets legitimately reports its GAC DLL as Module.Path; neither
      # manifest nor assembly is allowed to resolve to an ambient user module.
      $files=@($command.ImplementingType.Assembly.Location)
      if($entry.name -cne 'Microsoft.PowerShell.Core'){if($null -eq $command.Module){throw 'SETUP_OS_COMMAND_PROVIDER'};$files+=$command.Module.Path}
      foreach($file in $files){
        $gac=[IO.Path]::Combine($windows,'Microsoft.NET\assembly\GAC_MSIL')
        if(!$file.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase) -and !$file.StartsWith($gac+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'SETUP_OS_MODULE_LOCATION'}
        Assert-SetupOsPath $file $false
      }
    }
  }
}
Initialize-TrustedSetupModules
$cfg=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ConfigBase64)) | ConvertFrom-Json
$receipt=$null;$setupLock=$null;$stage='bootstrap';$pins=New-Object 'Collections.Generic.List[IDisposable]'
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32.SafeHandles;
public static class AutopilotTunSetupNative {
  [StructLayout(LayoutKind.Sequential)] struct FileInfo {public uint Attr,C1,C2,A1,A2,W1,W2,Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow;}
  [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle file,out FileInfo info);
  [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenSCManager(string machine,string database,uint access);
  [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenService(IntPtr manager,string name,uint access);
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool SetServiceObjectSecurity(IntPtr service,uint flags,byte[] descriptor);
  [DllImport("advapi32.dll")] static extern bool CloseServiceHandle(IntPtr handle);
  public static SafeFileHandle PinDirectory(string path){var h=CreateFile(path,0x80000000u,3,IntPtr.Zero,3,0x02200000u,IntPtr.Zero);FileInfo f;if(h.IsInvalid||!GetFileInformationByHandle(h,out f)||(f.Attr&0x400)!=0||(f.Attr&0x10)==0){h.Dispose();throw new IOException("SETUP_UNSAFE_DIRECTORY");}return h;}
  public static FileStream OpenReceipt(string path,string expected){var h=CreateFile(path,0xC0000000u,3,IntPtr.Zero,3,0x00200000u,IntPtr.Zero);FileInfo f;if(h.IsInvalid||!GetFileInformationByHandle(h,out f)||f.Links!=1||(f.Attr&0x410)!=0||f.Volume+":"+f.IndexHigh+":"+f.IndexLow!=expected){h.Dispose();throw new IOException("SETUP_RECEIPT_IDENTITY");}return new FileStream(h,FileAccess.ReadWrite);}
  public static Mutex Lock(string hash){var a=new SecurityIdentifier("S-1-5-32-544");var s=new SecurityIdentifier("S-1-5-18");var acl=new MutexSecurity();acl.SetOwner(a);acl.SetAccessRuleProtection(true,false);foreach(var sid in new[]{a,s})acl.AddAccessRule(new MutexAccessRule(sid,MutexRights.FullControl,AccessControlType.Allow));bool created;var m=new Mutex(false,"Global\\AutopilotTunSetup_"+hash,out created,acl);try{var actual=m.GetAccessControl();string owner=actual.GetOwner(typeof(SecurityIdentifier)).Value;if((owner!=a.Value&&owner!=s.Value)||!actual.AreAccessRulesProtected)throw new IOException("SETUP_MUTEX_OWNER");foreach(MutexAccessRule r in actual.GetAccessRules(true,true,typeof(SecurityIdentifier)))if(r.AccessControlType==AccessControlType.Allow&&r.IdentityReference.Value!=a.Value&&r.IdentityReference.Value!=s.Value)throw new IOException("SETUP_MUTEX_ACL");try{if(!m.WaitOne(30000))throw new IOException("SETUP_BUSY");}catch(AbandonedMutexException){}return m;}catch{m.Dispose();throw;}}
  public static void ServiceSecurity(string name,string sid){string sddl="O:BAG:SYD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;CCLCRP;;;"+sid+")";var sd=new RawSecurityDescriptor(sddl);var b=new byte[sd.BinaryLength];sd.GetBinaryForm(b,0);IntPtr m=OpenSCManager(null,null,1);if(m==IntPtr.Zero)throw new IOException("SETUP_SERVICE_SECURITY");try{IntPtr s=OpenService(m,name,0x000E0000);if(s==IntPtr.Zero)throw new IOException("SETUP_SERVICE_SECURITY");try{if(!SetServiceObjectSecurity(s,7,b))throw new IOException("SETUP_SERVICE_SECURITY");}finally{CloseServiceHandle(s);}}finally{CloseServiceHandle(m);}}
}
'@
function Full([string]$path){if(!$path -or $path.StartsWith('\\') -or [IO.Path]::GetFullPath($path) -ine $path){throw 'SETUP_CANONICAL_PATH'};return $path.TrimEnd('\')}
function Pin-Ancestors([string]$path){$full=Full $path;$cursor=[IO.Path]::GetPathRoot($full);foreach($part in $full.Substring($cursor.Length).Split('\')){if(!$part){continue};$cursor=Join-Path $cursor $part;$pins.Add([AutopilotTunSetupNative]::PinDirectory($cursor))}}
function Hash-Bytes([byte[]]$bytes){$hash=[Security.Cryptography.SHA256]::Create();try{return [BitConverter]::ToString($hash.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()}finally{$hash.Dispose()}}
function Trusted-Installed([string]$path,[bool]$directory){
  $item=Get-Item -LiteralPath $path -Force
  if($item.PSIsContainer -ne $directory -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SETUP_INSTALLED_PATH'}
  $acl=$item.GetAccessControl();$allowed=@('S-1-5-32-544','S-1-5-18','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
  if($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $allowed){throw 'SETUP_INSTALLED_OWNER'}
  $writes=[Security.AccessControl.FileSystemRights]::Write -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
  foreach($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){if($rule.AccessControlType -eq 'Allow' -and !($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and $rule.IdentityReference.Value -notin $allowed -and ($rule.FileSystemRights -band $writes)){throw 'SETUP_INSTALLED_WRITABLE'}}
}
$appRoot=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Autopilot'
$assetRoot=Join-Path $appRoot 'resources\tun'
$appExe=Join-Path $appRoot 'Autopilot.exe';$appAsar=Join-Path $appRoot 'resources\app.asar'
function Assert-Parent {
  $parent=Get-Process -Id ([int]$cfg.parentPid) -ErrorAction Stop
  if([string]$parent.StartTime.ToUniversalTime().Ticks -cne [string]$cfg.parentTicks -or $parent.Path -ine $appExe){throw 'SETUP_PARENT_IDENTITY'}
  $owner=(Get-CimInstance Win32_Process -Filter "ProcessId=$([int]$cfg.parentPid)" | Invoke-CimMethod -MethodName GetOwnerSid).Sid
  if($owner -ne $cfg.userSid){throw 'SETUP_PARENT_OWNER'}
}
function Assert-UserOwner([string]$path,[bool]$directory){$item=Get-Item -LiteralPath $path -Force;if($item.PSIsContainer -ne $directory -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $cfg.userSid){throw 'SETUP_STAGE_OWNER'}}
function Get-SetupFailure([Management.Automation.ErrorRecord]$record){
  # Only fixed stage labels, type/method names and numeric error metadata leave
  # this administrator process. Arbitrary exception messages/paths never do.
  $code='SERVICE_SETUP_FAILED';$foundCode=$false;$frames=New-Object 'Collections.Generic.List[object]';$exception=$record.Exception
  for($depth=0;$null -ne $exception -and $depth -lt 6;$depth++){
    $type=$exception.GetType().FullName;if($type -cnotmatch '^[A-Za-z][A-Za-z0-9_.+`]{0,159}$'){$type='System.Exception'}
    $number=[int]$exception.HResult;$frame=[ordered]@{depth=$depth;type=$type;hResult=$number;hResultHex=('0x{0:x8}' -f [uint32]([long]$number -band 0xffffffffL))}
    if($exception.Message -cmatch '^[A-Z][A-Z0-9_]{1,70}$'){$frame.code=$exception.Message;if(!$foundCode){$code=$exception.Message;$foundCode=$true}}
    if($exception -is [ComponentModel.Win32Exception]){$frame.nativeErrorCode=[int]$exception.NativeErrorCode}
    if($exception -is [Net.Sockets.SocketException]){$socket=[string]$exception.SocketErrorCode;if($socket -cmatch '^[A-Za-z][A-Za-z0-9]{0,63}$'){$frame.socketErrorCode=$socket}}
    if($null -ne $exception.TargetSite -and $exception.TargetSite.Name -cmatch '^[A-Za-z_.][A-Za-z0-9_.]{0,79}$'){$frame.method=$exception.TargetSite.Name}
    $frames.Add($frame);$exception=$exception.InnerException
  }
  $line=$null;if($null -ne $record.InvocationInfo -and $record.InvocationInfo.ScriptLineNumber -gt 0){$line=[int]$record.InvocationInfo.ScriptLineNumber}
  return @{code=$code;diagnostic=@{schemaVersion=1;stage=$stage;source='service-setup.ps1';sourceLine=$line;exceptionChain=$frames.ToArray();innerDepthLimitReached=($null -ne $exception)}}
}
function Get-SetupResultBytes([string]$state,[string]$code,$diagnostic=$null){$value=@{state=$state;phase=$state;stage=$stage;code=$code};if($null -ne $diagnostic){$value.diagnostic=$diagnostic};$bytes=[Text.Encoding]::UTF8.GetBytes(($value|ConvertTo-Json -Depth 12 -Compress));if($bytes.Length -gt 16384){throw 'SETUP_RECEIPT_BOUND'};return ,$bytes}
function Publish-Result([string]$state,[string]$code,$diagnostic=$null){if(!$receipt){return};$bytes=Get-SetupResultBytes $state $code $diagnostic;$receipt.Position=0;$receipt.Write($bytes,0,$bytes.Length);$receipt.SetLength($bytes.Length);$receipt.Flush($true)}
try {
  $keys=@('protocolVersion','serviceVersion','userSid','userDataRoot','parentPid','parentTicks','directory','receiptIdentity','expectedManifestSha256')
  if(@($cfg.PSObject.Properties.Name).Count -ne $keys.Count -or @($cfg.PSObject.Properties.Name|Where-Object{$_ -notin $keys}).Count -ne 0 -or $cfg.protocolVersion -ne 1 -or $cfg.serviceVersion -cne '1.0.0' -or $cfg.userSid -notmatch '^S-1-(?:\d+-){1,14}\d+$' -or $cfg.expectedManifestSha256 -cnotmatch '^[a-f0-9]{64}$' -or $cfg.receiptIdentity -cnotmatch '^[0-9]+:[0-9]+:[0-9]+$'){throw 'SETUP_CONFIG'}
  $stage='caller-identity';Assert-Parent
  $dataRoot=Full ([string]$cfg.userDataRoot);$directory=Full ([string]$cfg.directory)
  if((Split-Path -Leaf $dataRoot) -cne 'Autopilot' -or (Split-Path (Split-Path $directory)) -ine $dataRoot -or (Split-Path -Leaf (Split-Path $directory)) -cne 'tun' -or (Split-Path -Leaf $directory) -cnotmatch '^service-setup-[A-Za-z0-9]+$'){throw 'SETUP_STAGE_PATH'}
  $stage='stage-ownership';Pin-Ancestors $directory;foreach($folder in @($dataRoot,(Split-Path $directory),$directory)){Assert-UserOwner $folder $true}
  $receiptPath=Join-Path $directory 'setup-state.json';Assert-UserOwner $receiptPath $false
  $stage='receipt-open';$receipt=[AutopilotTunSetupNative]::OpenReceipt($receiptPath,[string]$cfg.receiptIdentity)
  $stage='administrator'
  $principal=New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
  if(!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'SETUP_ADMIN_REQUIRED'}
  $sidHash=(Hash-Bytes ([Text.Encoding]::UTF8.GetBytes([string]$cfg.userSid))).Substring(0,16)
  $stage='setup-lock';$serviceName='AutopilotTun_'+$sidHash;$setupLock=[AutopilotTunSetupNative]::Lock($sidHash)
  $stage='payload';Publish-Result 'installing' 'SERVICE_SETUP_RUNNING'
  $stage='installed-directories';Pin-Ancestors $assetRoot
  foreach($folder in @($appRoot,(Join-Path $appRoot 'resources'),$assetRoot)){Trusted-Installed $folder $true}
  $stage='installed-app-files';foreach($file in @($appExe,$appAsar)){Trusted-Installed $file $false}
  $stage='manifest-read';$manifestPath=Join-Path $assetRoot 'service-manifest.json';Trusted-Installed $manifestPath $false
  $manifestBytes=[IO.File]::ReadAllBytes($manifestPath)
  if($manifestBytes.Length -gt 16384 -or (Hash-Bytes $manifestBytes) -cne $cfg.expectedManifestSha256){throw 'SETUP_MANIFEST_CHANGED'}
  $manifest=[Text.Encoding]::UTF8.GetString($manifestBytes)|ConvertFrom-Json
  if($manifest.protocolVersion -ne 1 -or $manifest.serviceVersion -cne '1.0.0' -or $manifest.serviceFile -cne 'AutopilotTunService.exe' -or $manifest.clientFile -cne 'AutopilotTunClient.exe' -or $manifest.nativeHash -cne 'b5c5fe6acefc43e5fdd057ad7a3640e746c638ea0f659ca014b4c9996067ebbf' -or $manifest.nativeSize -ne 60469248){throw 'SETUP_MANIFEST_IDENTITY'}
  $stage='service-assembly';$serviceSource=Join-Path $assetRoot $manifest.serviceFile;Trusted-Installed $serviceSource $false
  if((Hash-Bytes ([IO.File]::ReadAllBytes($serviceSource))) -cne $manifest.serviceHash){throw 'SETUP_SERVICE_HASH'}
  [void][Reflection.Assembly]::LoadFrom($serviceSource)
  $payloads=@(
    @{source=$serviceSource;target='AutopilotTunService.exe';hash=$manifest.serviceHash},
    @{source=(Join-Path $appRoot 'resources\mihomo\mihomo.exe');target='mihomo.exe';hash=$manifest.nativeHash},
    @{source=(Join-Path $assetRoot 'geoip.metadb');target='geoip.metadb';hash=$manifest.geoipHash},
    @{source=(Join-Path $assetRoot 'windows-tun-contract.json');target='windows-tun-contract.json';hash=$manifest.contractHash},
    @{source=(Join-Path $assetRoot 'product-contract.json');target='product-contract.json';hash=$manifest.productContractHash},
    @{source=$manifestPath;target='service-manifest.json';hash=$cfg.expectedManifestSha256}
  )
  $payloadStages=@('payload-service','payload-native','payload-geoip','payload-contract','payload-product','payload-manifest');$payloadIndex=0
  foreach($entry in $payloads){$stage=$payloadStages[$payloadIndex++];Trusted-Installed $entry.source $false;$pin=[Autopilot.Tun.WinGuard]::Pin($entry.source,$false,$null);$pins.Add($pin);$entry.bytes=[IO.File]::ReadAllBytes($entry.source);if((Hash-Bytes $entry.bytes) -cne $entry.hash){throw 'SETUP_PAYLOAD_CHANGED'}}
  if($payloads[1].bytes.Length -ne 60469248){throw 'SETUP_NATIVE_SIZE'}
  $stage='contract-validation';[Autopilot.Tun.TunConfiguration]::ValidateRpcContract($payloads[3].bytes)
  $stage='app-identity-pins';$clientSource=Join-Path $assetRoot 'AutopilotTunClient.exe';Trusted-Installed $clientSource $false
  foreach($entry in @(@{path=$appExe},@{path=$appAsar},@{path=$clientSource})){$pin=[Autopilot.Tun.WinGuard]::Pin($entry.path,$false,$null);$pins.Add($pin);$entry.identity=$pin.Identity;$entry.hash=[Autopilot.Tun.WinGuard]::Hash($entry.path);if($entry.path -ieq $appExe){$appIdentity=$entry.identity;$appHash=$entry.hash}elseif($entry.path -ieq $appAsar){$asarIdentity=$entry.identity;$asarHash=$entry.hash}else{$clientIdentity=$entry.identity;$clientHash=$entry.hash}}
  if($clientHash -cne $manifest.clientHash){throw 'SETUP_CLIENT_HASH'}
  $stage='programdata-root';$programData=[Environment]::GetFolderPath('CommonApplicationData');$pins.Add([AutopilotTunSetupNative]::PinDirectory($programData))
  foreach($folder in @((Join-Path $programData 'Autopilot'),(Join-Path $programData 'Autopilot\TunService'))){[Autopilot.Tun.WinGuard]::MakeAdminDirectory($folder);$pins.Add([Autopilot.Tun.WinGuard]::Pin($folder,$true,$null))}
  $stage='programdata-user';$destination=Join-Path $programData ('Autopilot\TunService\'+$sidHash);[Autopilot.Tun.WinGuard]::MakeAdminDirectory($destination);$pins.Add([Autopilot.Tun.WinGuard]::Pin($destination,$true,$null))
  $expectedBinary='"'+(Join-Path $destination 'AutopilotTunService.exe')+'" "'+(Join-Path $destination 'config.json')+'"'
  $stage='existing-service';$existing=Get-Service -Name $serviceName -ErrorAction SilentlyContinue
  if($existing){$serviceInfo=Get-CimInstance Win32_Service -Filter "Name='$serviceName'";if($serviceInfo.PathName -cne $expectedBinary -or $serviceInfo.StartName -cne 'LocalSystem'){throw 'SETUP_EXISTING_SERVICE_IDENTITY'};if($existing.Status -ne 'Stopped'){Assert-Parent;Stop-Service -Name $serviceName -ErrorAction Stop;$existing.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(35))}}
  $stage='copy';Assert-Parent
  $copyStages=@('copy-service','copy-native','copy-geoip','copy-contract','copy-product','copy-manifest');$payloadIndex=0
  foreach($entry in $payloads){$stage=$copyStages[$payloadIndex++];[Autopilot.Tun.WinGuard]::WriteAdmin((Join-Path $destination $entry.target),$entry.bytes,(Test-Path -LiteralPath (Join-Path $destination $entry.target)))}
  $serviceConfig=@{protocolVersion=1;serviceVersion='1.0.0';serviceName=$serviceName;pipeName=$serviceName;userSid=[string]$cfg.userSid;userDataRoot=$dataRoot;serviceHash=[string]$manifest.serviceHash;clientHash=$clientHash;nativeHash=[string]$manifest.nativeHash;nativeSize=60469248;geoipHash=[string]$manifest.geoipHash;contractHash=[string]$manifest.contractHash;productContractHash=[string]$manifest.productContractHash;appExeHash=$appHash;appAsarHash=$asarHash;appExeIdentity=$appIdentity;appAsarIdentity=$asarIdentity;clientIdentity=$clientIdentity;manifestSha256=[string]$cfg.expectedManifestSha256}
  $stage='write-config';[Autopilot.Tun.WinGuard]::WriteAdmin((Join-Path $destination 'config.json'),[Text.Encoding]::UTF8.GetBytes(($serviceConfig|ConvertTo-Json -Depth 5 -Compress)),(Test-Path -LiteralPath (Join-Path $destination 'config.json')))
  $stage='service';Assert-Parent
  $stage='scm-register';if(!$existing){[void](New-Service -Name $serviceName -BinaryPathName $expectedBinary -DisplayName 'Autopilot Network Tunnel' -Description 'Closed whole-device capture broker for Autopilot.' -StartupType Automatic)}else{Set-Service -Name $serviceName -StartupType Automatic}
  $stage='scm-security';[AutopilotTunSetupNative]::ServiceSecurity($serviceName,[string]$cfg.userSid)
  $stage='scm-start';Start-Service -Name $serviceName -ErrorAction Stop;$service=Get-Service -Name $serviceName;$stage='scm-wait';$service.WaitForStatus('Running',[TimeSpan]::FromSeconds(20))
  $stage='complete';Publish-Result 'complete' 'SERVICE_SETUP_COMPLETE'
} catch {
  $failure=Get-SetupFailure $_
  Publish-Result 'failed' $failure.code $failure.diagnostic
} finally {
  if($receipt){$receipt.Dispose()};foreach($pin in $pins){try{$pin.Dispose()}catch{}};if($setupLock){try{$setupLock.ReleaseMutex()}finally{$setupLock.Dispose()}}
}
