param([Parameter(Mandatory=$true)][string]$ConfigBase64)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$cfg=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ConfigBase64)) | ConvertFrom-Json
$stage='bootstrap';$receipt=$null;$pins=New-Object 'Collections.Generic.List[IDisposable]'
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32.SafeHandles;
public static class AutopilotServiceSetup {
  [StructLayout(LayoutKind.Sequential)] struct FileInfo {public uint Attr,C1,C2,A1,A2,W1,W2,Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow;}
  [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle file,out FileInfo info);
  [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenSCManager(string machine,string database,uint access);
  [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenService(IntPtr manager,string name,uint access);
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool SetServiceObjectSecurity(IntPtr service,uint flags,byte[] descriptor);
  [DllImport("advapi32.dll")] static extern bool CloseServiceHandle(IntPtr handle);
  public static SafeFileHandle PinDirectory(string path){var h=CreateFile(path,0x80000000u,3,IntPtr.Zero,3,0x02200000,IntPtr.Zero);FileInfo f;if(h.IsInvalid||!GetFileInformationByHandle(h,out f)||(f.Attr&0x400)!=0||(f.Attr&0x10)==0){h.Dispose();throw new IOException("UNSAFE_DIRECTORY");}return h;}
  public static FileStream Open(string path,bool write,string expected){var h=CreateFile(path,write?0xC0000000u:0x80000000u,3,IntPtr.Zero,3,0x00200000,IntPtr.Zero);FileInfo f;if(h.IsInvalid||!GetFileInformationByHandle(h,out f)||f.Links!=1||(f.Attr&0x410)!=0||(f.Volume+":"+f.IndexHigh+":"+f.IndexLow)!=expected){h.Dispose();throw new IOException("UNSAFE_SETUP_FILE");}return new FileStream(h,write?FileAccess.ReadWrite:FileAccess.Read);}
  public static void ValidateTarget(string path){using(var h=CreateFile(path,0x80000000u,7,IntPtr.Zero,3,0x00200000,IntPtr.Zero)){FileInfo f;if(h.IsInvalid||!GetFileInformationByHandle(h,out f)||f.Links!=1||(f.Attr&0x410)!=0)throw new IOException("UNSAFE_SETUP_TARGET");}}
  public static SafeFileHandle PinTarget(string path){var h=CreateFile(path,0x80000000u,3,IntPtr.Zero,3,0x00200000,IntPtr.Zero);FileInfo f;if(h.IsInvalid||!GetFileInformationByHandle(h,out f)||f.Links!=1||(f.Attr&0x410)!=0){h.Dispose();throw new IOException("UNSAFE_SETUP_TARGET");}return h;}
  public static Mutex AcquireSetup(string sidHash){
    var admins=new SecurityIdentifier("S-1-5-32-544");var system=new SecurityIdentifier("S-1-5-18");var acl=new MutexSecurity();acl.SetOwner(admins);acl.SetAccessRuleProtection(true,false);foreach(var sid in new[]{admins,system})acl.AddAccessRule(new MutexAccessRule(sid,MutexRights.FullControl,AccessControlType.Allow));
    bool created;var mutex=new Mutex(false,"Global\\AutopilotProtectionSetup_"+sidHash,out created,acl);
    try{var actual=mutex.GetAccessControl();string owner=actual.GetOwner(typeof(SecurityIdentifier)).Value;if((owner!=admins.Value&&owner!=system.Value)||!actual.AreAccessRulesProtected)throw new IOException("SETUP_MUTEX_OWNER");foreach(MutexAccessRule r in actual.GetAccessRules(true,true,typeof(SecurityIdentifier)))if(r.AccessControlType==AccessControlType.Allow&&r.IdentityReference.Value!=admins.Value&&r.IdentityReference.Value!=system.Value)throw new IOException("SETUP_MUTEX_ACL");try{if(!mutex.WaitOne(30000))throw new IOException("SETUP_BUSY");}catch(AbandonedMutexException){}return mutex;}catch{mutex.Dispose();throw;}
  }
  public static void WriteProtected(string path,byte[] bytes){
    var admins=new SecurityIdentifier("S-1-5-32-544");var system=new SecurityIdentifier("S-1-5-18");var acl=new FileSecurity();acl.SetOwner(admins);acl.SetAccessRuleProtection(true,false);
    foreach(var sid in new[]{admins,system})acl.AddAccessRule(new FileSystemAccessRule(sid,FileSystemRights.FullControl,AccessControlType.Allow));
    using(var file=new FileStream(path,FileMode.CreateNew,FileSystemRights.FullControl,FileShare.None,4096,FileOptions.None,acl)){file.Write(bytes,0,bytes.Length);file.Flush(true);}
  }
  public static void ServiceSecurity(string name,string userSid){
    // Only SYSTEM/Administrators administer the service. The approved user can
    // query configuration/status and start it, never change/stop/delete it.
    string sddl="O:BAG:SYD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;CCLCRP;;;"+userSid+")";
    var sd=new RawSecurityDescriptor(sddl);var data=new byte[sd.BinaryLength];sd.GetBinaryForm(data,0);
    IntPtr m=OpenSCManager(null,null,1);if(m==IntPtr.Zero)throw new IOException("SERVICE_SECURITY_FAILED");try{IntPtr s=OpenService(m,name,0x000E0000);if(s==IntPtr.Zero)throw new IOException("SERVICE_SECURITY_FAILED");try{if(!SetServiceObjectSecurity(s,7,data))throw new IOException("SERVICE_SECURITY_FAILED");}finally{CloseServiceHandle(s);}}finally{CloseServiceHandle(m);}
  }
}
'@
function Assert-Parent {
  $parent=Get-Process -Id ([int]$cfg.parentPid) -ErrorAction Stop
  if([string]$parent.StartTime.ToUniversalTime().Ticks -cne [string]$cfg.parentTicks){throw 'SETUP_PARENT'}
  $owner=(Get-CimInstance Win32_Process -Filter "ProcessId=$([int]$cfg.parentPid)" | Invoke-CimMethod -MethodName GetOwnerSid).Sid
  if($owner -ne $cfg.userSid){throw 'SETUP_PARENT_OWNER'}
}
function Assert-UserOwner([string]$path,[bool]$directory) {
  $item=Get-Item -LiteralPath $path -Force
  if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.PSIsContainer -ne $directory){throw 'SETUP_PATH'}
  if($item.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $cfg.userSid){throw 'SETUP_OWNER'}
}
function Pin-Ancestors([string]$path) {
  $full=[IO.Path]::GetFullPath($path);if($full -ne $path -or $full.StartsWith('\\')){throw 'SETUP_PATH'}
  $current=[IO.Path]::GetPathRoot($full)
  foreach($part in $full.Substring($current.Length).Split('\')){if(!$part){continue};$current=Join-Path $current $part;$pins.Add([AutopilotServiceSetup]::PinDirectory($current))}
}
function Admin-Directory([string]$path) {
  Assert-Parent
  $admins=New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544');$system=New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
  if(!(Test-Path -LiteralPath $path)) {
    $a=New-Object Security.AccessControl.DirectorySecurity;$a.SetAccessRuleProtection($true,$false);$a.SetOwner($admins)
    foreach($sid in @($admins,$system)){$a.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow')))}
    [void][IO.Directory]::CreateDirectory($path,$a)
  }
  $item=Get-Item -LiteralPath $path -Force
  if(!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SETUP_ADMIN_PATH'}
  $a=$item.GetAccessControl();$owner=$a.GetOwner([Security.Principal.SecurityIdentifier]).Value
  if($owner -notin @($admins.Value,$system.Value) -or !$a.AreAccessRulesProtected){throw 'SETUP_ADMIN_OWNER'}
  foreach($r in $a.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){if($r.AccessControlType -eq 'Allow' -and $r.IdentityReference.Value -notin @($admins.Value,$system.Value)){throw 'SETUP_ADMIN_ACL'}}
  $pins.Add([AutopilotServiceSetup]::PinDirectory($path))
}
function Bytes-From([IO.FileStream]$stream,[int]$limit) {
  if($stream.Length -gt $limit){throw 'SETUP_PAYLOAD_SIZE'}
  $b=New-Object byte[] ([int]$stream.Length);$stream.Position=0;$at=0
  while($at -lt $b.Length){$n=$stream.Read($b,$at,$b.Length-$at);if($n -eq 0){throw 'SETUP_PAYLOAD_READ'};$at+=$n};return ,$b
}
function Hash-Bytes([byte[]]$bytes){$h=[Security.Cryptography.SHA256]::Create();try{return [BitConverter]::ToString($h.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()}}
function Write-Owned([string]$target,[byte[]]$bytes) {
  Assert-Parent
  $temp=Join-Path (Split-Path $target) ([Guid]::NewGuid().ToString('N')+'.tmp')
  [AutopilotServiceSetup]::WriteProtected($temp,$bytes)
  if(Test-Path -LiteralPath $target) {
    [AutopilotServiceSetup]::ValidateTarget($target)
    $item=Get-Item -LiteralPath $target -Force
    if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SETUP_TARGET_PATH'}
    $acl=$item.GetAccessControl();if($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin @('S-1-5-32-544','S-1-5-18')){throw 'SETUP_TARGET_OWNER'}
    foreach($r in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){if($r.AccessControlType -eq 'Allow' -and $r.IdentityReference.Value -notin @('S-1-5-32-544','S-1-5-18')){throw 'SETUP_TARGET_ACL'}}
    [IO.File]::Replace($temp,$target,[System.Management.Automation.Language.NullString]::Value)
  } else {[IO.File]::Move($temp,$target)}
  $pins.Add([AutopilotServiceSetup]::PinTarget($target))
  $verified=(Get-Item -LiteralPath $target -Force).GetAccessControl()
  if($verified.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin @('S-1-5-32-544','S-1-5-18') -or !$verified.AreAccessRulesProtected){throw 'SETUP_TARGET_OWNER'}
  foreach($r in $verified.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){if($r.AccessControlType -eq 'Allow' -and $r.IdentityReference.Value -notin @('S-1-5-32-544','S-1-5-18')){throw 'SETUP_TARGET_ACL'}}
}
function Publish-Result($handle,$value) {
  if(!$handle){return};$b=[Text.Encoding]::UTF8.GetBytes(($value | ConvertTo-Json -Depth 5 -Compress));$handle.Position=0;$handle.Write($b,0,$b.Length);$handle.SetLength($b.Length);$handle.Flush($true)
}
try {
  if($cfg.protocolVersion -ne 1 -or $cfg.serviceVersion -ne '1.0.0' -or $cfg.userSid -notmatch '^S-1-(?:\d+-){1,14}\d+$' -or $cfg.sidHash -cnotmatch '^[a-f0-9]{16}$'){throw 'SETUP_CONFIG'}
  $actualHash=(Hash-Bytes ([Text.Encoding]::UTF8.GetBytes([string]$cfg.userSid))).Substring(0,16)
  if($actualHash -cne $cfg.sidHash -or $cfg.serviceName -cne ('AutopilotProtection_'+$cfg.sidHash) -or $cfg.pipeName -cne $cfg.serviceName){throw 'SETUP_CONFIG'}
  Assert-Parent
  $root=[IO.Path]::GetFullPath([string]$cfg.userDataRoot);$setup=[IO.Path]::GetFullPath([string]$cfg.stagingDirectory)
  if($root -ne [string]$cfg.userDataRoot -or $setup -ne [string]$cfg.stagingDirectory -or (Split-Path (Split-Path $setup)) -ne $root -or (Split-Path -Leaf $setup) -notmatch '^service-setup-[A-Za-z0-9]+$' -or (Split-Path -Leaf (Split-Path $setup)) -ne 'protection'){throw 'SETUP_STAGE_PATH'}
  Pin-Ancestors $setup;Assert-UserOwner $root $true;Assert-UserOwner (Split-Path $setup) $true;Assert-UserOwner $setup $true
  foreach($f in @('service.exe','collector.ps1','setup-state.json')){Assert-UserOwner (Join-Path $setup $f) $false}
  $receipt=[AutopilotServiceSetup]::Open((Join-Path $setup 'setup-state.json'),$true,[string]$cfg.receiptIdentity)
  $stage='approval';$identity=[Security.Principal.WindowsIdentity]::GetCurrent();$principal=New-Object Security.Principal.WindowsPrincipal($identity)
  if(!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'SETUP_ADMIN_REQUIRED'}
  $setupLock=[AutopilotServiceSetup]::AcquireSetup([string]$cfg.sidHash)
  Publish-Result $receipt @{state='installing';stage=$stage;code='SERVICE_SETUP_RUNNING'}
  $stage='payload'
  $sourceExe=[AutopilotServiceSetup]::Open((Join-Path $setup 'service.exe'),$false,[string]$cfg.serviceIdentity);$pins.Add($sourceExe)
  $sourceCollector=[AutopilotServiceSetup]::Open((Join-Path $setup 'collector.ps1'),$false,[string]$cfg.collectorIdentity);$pins.Add($sourceCollector)
  $exeBytes=Bytes-From $sourceExe 262144;$collectorBytes=Bytes-From $sourceCollector 131072
  if((Hash-Bytes $exeBytes) -cne $cfg.serviceHash -or (Hash-Bytes $collectorBytes) -cne $cfg.collectorHash){throw 'SETUP_PAYLOAD_HASH'}
  $programData=[Environment]::GetFolderPath('CommonApplicationData');$pins.Add([AutopilotServiceSetup]::PinDirectory($programData))
  $product=Join-Path $programData 'Autopilot';Admin-Directory $product
  $serviceParent=Join-Path $product 'ProtectionService';Admin-Directory $serviceParent
  $destination=Join-Path $serviceParent $cfg.sidHash;Admin-Directory $destination
  $existing=Get-Service -Name $cfg.serviceName -ErrorAction SilentlyContinue
  if($existing) {
    $serviceInfo=Get-CimInstance Win32_Service -Filter "Name='$($cfg.serviceName)'"
    $expected='"'+(Join-Path $destination 'AutopilotProtectionService.exe')+'" "'+(Join-Path $destination 'config.json')+'"'
    if($serviceInfo.PathName -cne $expected -or $serviceInfo.StartName -ne 'LocalSystem'){throw 'SETUP_EXISTING_SERVICE_IDENTITY'}
    if($existing.Status -ne 'Stopped'){Assert-Parent;Stop-Service -Name $cfg.serviceName -ErrorAction Stop;$existing.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(25))}
  }
  $stage='copy'
  Write-Owned (Join-Path $destination 'AutopilotProtectionService.exe') $exeBytes
  Write-Owned (Join-Path $destination 'collector.ps1') $collectorBytes
  $config=@{protocolVersion=1;serviceVersion='1.0.0';serviceName=[string]$cfg.serviceName;pipeName=[string]$cfg.pipeName;userSid=[string]$cfg.userSid;userDataRoot=$root;collectorHash=[string]$cfg.collectorHash;serviceHash=[string]$cfg.serviceHash}
  Write-Owned (Join-Path $destination 'config.json') ([Text.Encoding]::UTF8.GetBytes(($config|ConvertTo-Json -Compress)))
  $binary='"'+(Join-Path $destination 'AutopilotProtectionService.exe')+'" "'+(Join-Path $destination 'config.json')+'"'
  $stage='service'
  Assert-Parent
  if(!$existing){[void](New-Service -Name $cfg.serviceName -BinaryPathName $binary -DisplayName 'Autopilot Protection' -Description 'Protected local network firewall broker for Autopilot.' -StartupType Automatic)}else{Set-Service -Name $cfg.serviceName -StartupType Automatic}
  [AutopilotServiceSetup]::ServiceSecurity([string]$cfg.serviceName,[string]$cfg.userSid)
  Assert-Parent
  Start-Service -Name $cfg.serviceName -ErrorAction Stop
  $service=Get-Service -Name $cfg.serviceName;$service.WaitForStatus('Running',[TimeSpan]::FromSeconds(20))
  # COMPLETE is the handoff to ordinary session preparation. Retire all setup
  # ancestor/payload pins first; retain the exact receipt handle and setup mutex.
  # No further path-dependent privileged operation follows this boundary.
  foreach($pin in $pins){$pin.Dispose()};$pins.Clear()
  Publish-Result $receipt @{state='complete';stage='complete';code='SERVICE_SETUP_COMPLETE'}
} catch {
  $code=$(if($_.Exception.Message -cmatch '^[A-Z][A-Z0-9_]{1,70}$'){$_.Exception.Message}else{'SERVICE_SETUP_FAILED'})
  Publish-Result $receipt @{state='failed';stage=$stage;code=$code;exceptionType=$_.Exception.GetType().Name}
} finally {if($receipt){$receipt.Dispose()};foreach($pin in $pins){try{$pin.Dispose()}catch{}};if($setupLock){try{$setupLock.ReleaseMutex()}finally{$setupLock.Dispose()}}}
