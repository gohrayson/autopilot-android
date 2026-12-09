param([Parameter(Mandatory=$true)][string]$ConfigBase64)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$cfg = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ConfigBase64)) | ConvertFrom-Json

# This script is shipped with the application and transmitted as immutable encoded bytes
# to the UAC child. The elevated process never executes a user-writable script or command.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class AutopilotProtectionNative {
  [StructLayout(LayoutKind.Sequential)] public struct AuditPolicy { public Guid Sub; public uint Flags; public Guid Category; }
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool AuditQuerySystemPolicy([In] Guid[] sub,uint count,out IntPtr info);
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool AuditSetSystemPolicy([In] AuditPolicy[] info,uint count);
  [DllImport("advapi32.dll")] static extern void AuditFree(IntPtr p);
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
  [DllImport("advapi32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool LookupPrivilegeValue(string system,string name,out long luid);
  [StructLayout(LayoutKind.Sequential,Pack=4)] struct TokenPrivilege { public uint Count; public long Luid; public uint Attributes; }
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr token,bool disable,ref TokenPrivilege state,uint len,IntPtr prev,IntPtr returned);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
  [StructLayout(LayoutKind.Sequential)] struct FileInfo { public uint Attr, C1,C2,A1,A2,W1,W2,Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow; }
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle file,out FileInfo info);
  static Guid Sub = new Guid("0CCE9226-69AE-11D9-BED3-505054503030");
  public static uint AuditSemanticBits(uint flags) { if(flags>7)throw new ArgumentOutOfRangeException("flags");return flags&3; }
  public static uint AuditNativeSetValue(uint flags) { uint bits=AuditSemanticBits(flags);return bits==0?4u:bits; }
  public static uint AuditFlags() { IntPtr p; if(!AuditQuerySystemPolicy(new[]{Sub},1,out p)) throw new System.ComponentModel.Win32Exception(); try{return ((AuditPolicy)Marshal.PtrToStructure(p,typeof(AuditPolicy))).Flags;}finally{AuditFree(p);} }
  // Zero is UNCHANGED to AuditSetSystemPolicy, not disabled. Explicit NONE is
  // required to restore a disabled baseline; queried raw flags stay untouched.
  public static void SetAudit(uint flags) { uint native=AuditNativeSetValue(flags);IntPtr token; if(!OpenProcessToken(System.Diagnostics.Process.GetCurrentProcess().Handle,0x28,out token)) throw new System.ComponentModel.Win32Exception(); try{long luid; if(!LookupPrivilegeValue(null,"SeSecurityPrivilege",out luid))throw new System.ComponentModel.Win32Exception(); var s=new TokenPrivilege{Count=1,Luid=luid,Attributes=2}; if(!AdjustTokenPrivileges(token,false,ref s,0,IntPtr.Zero,IntPtr.Zero)||Marshal.GetLastWin32Error()!=0)throw new System.ComponentModel.Win32Exception(); if(!AuditSetSystemPolicy(new[]{new AuditPolicy{Sub=Sub,Flags=native}},1))throw new System.ComponentModel.Win32Exception();}finally{CloseHandle(token);} }
  static string Id(FileInfo f){return f.Volume.ToString()+":"+f.IndexHigh.ToString()+":"+f.IndexLow.ToString();}
  public static string FileIdentity(string path) { using(var s=OpenExisting(path,false,null)){FileInfo f;if(!GetFileInformationByHandle(s.SafeFileHandle,out f))throw new System.ComponentModel.Win32Exception();return Id(f);} }
  public static SafeFileHandle PinDirectory(string path) {var h=CreateFile(path,0x80000000u,3,IntPtr.Zero,3,0x02200000,IntPtr.Zero);if(h.IsInvalid)throw new System.ComponentModel.Win32Exception();FileInfo f;if(!GetFileInformationByHandle(h,out f)||(f.Attr&0x400)!=0||(f.Attr&0x10)==0){h.Dispose();throw new Exception("Unsafe protection directory");}return h;}
  public static string RecoveryStatus(){bool unknown=false;string p=System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"Autopilot","Protection","policy.json");foreach(string f in new[]{p,p+".bak"}){try{var a=System.IO.File.GetAttributes(f);if((a&System.IO.FileAttributes.ReparsePoint)!=0)return "unknown";return "required";}catch(System.IO.FileNotFoundException){}catch(System.IO.DirectoryNotFoundException){}catch{unknown=true;}}return unknown?"unknown":"none";}
  public static System.IO.FileStream OpenExisting(string path,bool write,string expected) { var h=CreateFile(path,write?0xC0000000u:0x80000000u,3,IntPtr.Zero,3,0x00200000,IntPtr.Zero); if(h.IsInvalid)throw new System.ComponentModel.Win32Exception(); FileInfo f; if(!GetFileInformationByHandle(h,out f)||f.Links!=1||(f.Attr&0x410)!=0||(expected!=null&&Id(f)!=expected)){h.Dispose();throw new Exception("Unsafe protection IPC file");} return new System.IO.FileStream(h,write?System.IO.FileAccess.ReadWrite:System.IO.FileAccess.Read); }
}
'@

function Get-FirewallProfiles($fw) {
  @(@{name='Domain';mask=1},@{name='Private';mask=2},@{name='Public';mask=4}) | ForEach-Object {
    @{name=$_.name;enabled=[bool]$fw.FirewallEnabled($_.mask);blockAllInbound=[bool]$fw.BlockAllInboundTraffic($_.mask);defaultInbound=$(if([int]$fw.DefaultInboundAction($_.mask) -eq 0){'block'}else{'allow'})}
  }
}
function Active-Profiles($fw) {
  $mask=[int]$fw.CurrentProfileTypes
  @(@{name='Domain';mask=1},@{name='Private';mask=2},@{name='Public';mask=4}) | Where-Object {($mask -band $_.mask) -ne 0} | ForEach-Object {$_.name}
}
function Firewall-ServiceRunning {try{return (Get-Service -Name MpsSvc -ErrorAction Stop).Status -eq 'Running'}catch{return $false}}
function Firewall-Effective($fw) {return (Firewall-ServiceRunning) -and [int]$fw.LocalPolicyModifyState -ne 1}
function Local-Addresses {
  $addresses=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  [void]$addresses.Add('127.0.0.1');[void]$addresses.Add('::1')
  foreach($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
    try{foreach($entry in $nic.GetIPProperties().UnicastAddresses){[void]$addresses.Add($entry.Address.ToString().Split('%')[0])}}catch{}
  }
  return ,$addresses
}
function Convert-BlockedEvent([xml]$xml,[string]$recordId,[DateTime]$timeCreated,$localAddresses) {
  if([int]$xml.Event.System.EventID -ne 5157){return $null}
  $d=@{}; foreach($item in $xml.Event.EventData.Data){$d[[string]$item.Name]=[string]$item.'#text'}
  if($d.Direction -ne '%%14592'){return $null}
  $src=$null;$dst=$null;$port=0;$protocol=0
  # Documentation presents a local Source endpoint, while packet-oriented records
  # can reverse it. Require actual interface evidence: exactly ONE endpoint local.
  # Ambiguous records never become source identities, scans, traces or block targets.
  $first=$null;$second=$null
  if(![Net.IPAddress]::TryParse($d.SourceAddress,[ref]$first) -or ![Net.IPAddress]::TryParse($d.DestAddress,[ref]$second)){return $null}
  $firstLocal=$null -ne $localAddresses -and $localAddresses.Contains($first.ToString().Split('%')[0])
  $secondLocal=$null -ne $localAddresses -and $localAddresses.Contains($second.ToString().Split('%')[0])
  if($firstLocal -eq $secondLocal){return $null}
  $src=$(if($firstLocal){$second}else{$first});$dst=$(if($firstLocal){$first}else{$second})
  $localPort=$(if($firstLocal){$d.SourcePort}else{$d.DestPort})
  if(![int]::TryParse($localPort,[ref]$port) -or ![int]::TryParse($d.Protocol,[ref]$protocol)){return $null}
  if($port -lt 0 -or $port -gt 65535 -or $protocol -notin @(6,17,1,58)){return $null}
  $at=([DateTimeOffset]$timeCreated.ToUniversalTime()).ToUnixTimeMilliseconds()
  return @{id=$recordId;eventId=5157;direction='inbound';source=$src.ToString();destination=$dst.ToString();port=$port;protocol=$protocol;at=$at;endpointRole='interface-verified'}
}
function Read-Events {
  $query = New-Object System.Diagnostics.Eventing.Reader.EventLogQuery('Security',[System.Diagnostics.Eventing.Reader.PathType]::LogName,"*[System[(EventID=5157) and TimeCreated[timediff(@SystemTime) <= 120000]] and EventData[Data[@Name='Direction']='%%14592']]")
  $query.ReverseDirection = $true
  $reader = New-Object System.Diagnostics.Eventing.Reader.EventLogReader($query)
  $result = New-Object System.Collections.Generic.List[object]
  $locals=Local-Addresses;$script:unattributedEvents=0;$script:evidenceAtLimit=$false;$readCount=0
  try {
    for($i=0;$i -lt 300;$i++) {
      $e=$reader.ReadEvent(); if($null -eq $e){break}
      $readCount++
      try {
        [xml]$eventXml=$e.ToXml()
        $converted=Convert-BlockedEvent $eventXml ([string]$e.RecordId) $e.TimeCreated $locals
        if($null -ne $converted){$result.Add($converted)}elseif(@($eventXml.Event.EventData.Data | Where-Object {$_.Name -eq 'Direction' -and $_.'#text' -eq '%%14592'}).Count -gt 0){$script:unattributedEvents++}
      } finally { $e.Dispose() }
    }
  } finally { $reader.Dispose() }
  $script:evidenceAtLimit=$readCount -ge 300
  return ,$result.ToArray()
}
function Now-Ms { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function Read-Control($handle) {
  for($attempt=0;$attempt -lt 3;$attempt++) {
    if($handle.Length -gt 8192){return $null}
    $handle.Position=0; $bytes=New-Object byte[] ([int]$handle.Length); $count=$handle.Read($bytes,0,$bytes.Length)
    try {$j=[Text.Encoding]::UTF8.GetString($bytes,0,$count) | ConvertFrom-Json;if($j.nonce -ne $cfg.nonce){return $null};return $j}
    catch {if($attempt -lt 2){Start-Sleep -Milliseconds 5}}
  }
  return $null
}
function Write-OutputState($value,$handle) {
  $value.nonce=$cfg.nonce; $value.at=Now-Ms
  $bytes=[Text.Encoding]::UTF8.GetBytes(($value | ConvertTo-Json -Depth 8 -Compress))
  if($bytes.Length -gt 262144){throw 'Protection output exceeded limit'}
  # The collector runs in a nested scriptblock, not a .ps1 script scope. Never
  # resolve the pinned local stream through $script:output (which is null there).
  if($null -eq $handle){throw 'Missing pinned output stream'}
  $handle.Position=0;$handle.Write($bytes,0,$bytes.Length);$handle.SetLength($bytes.Length);$handle.Flush($true)
}
function Public-Address([string]$text) {
  $ip=$null;if(![Net.IPAddress]::TryParse($text,[ref]$ip) -or $text.Contains('%')){return $false}
  $b=$ip.GetAddressBytes()
  if($b.Length -eq 4){return !($b[0] -eq 0 -or $b[0] -eq 10 -or $b[0] -eq 127 -or $b[0] -ge 224 -or ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) -or ($b[0] -eq 169 -and $b[1] -eq 254) -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and ($b[1] -eq 0 -or $b[1] -eq 168)) -or ($b[0] -eq 198 -and ($b[1] -in @(18,19) -or ($b[1] -eq 51 -and $b[2] -eq 100))) -or ($b[0] -eq 203 -and $b[1] -eq 0 -and $b[2] -eq 113))}
  if(($b[0] -band 0xe0) -ne 0x20){return $false}
  if($b[0] -eq 0x20 -and $b[1] -eq 1 -and (($b[2] -lt 2) -or ($b[2] -eq 0x0d -and $b[3] -eq 0xb8))){return $false}
  return !(($b[0] -eq 0x20 -and $b[1] -eq 2) -or ($b[0] -eq 0x3f -and $b[1] -eq 0xff))
}
function Trusted-Directory([string]$path) {
  $admins=New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544');$system=New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
  if(!(Test-Path -LiteralPath $path)) {
    $acl=New-Object Security.AccessControl.DirectorySecurity;$acl.SetAccessRuleProtection($true,$false);$acl.SetOwner($admins)
    foreach($sid in @($admins,$system)){$acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow')))}
    [void][IO.Directory]::CreateDirectory($path,$acl)
  }
  # CreateDirectory may return a raced, pre-existing directory without setting our
  # requested ACL. Pin the actual object (no delete sharing), then always revalidate.
  $handle=[AutopilotProtectionNative]::PinDirectory($path)
  try {
    $d=Get-Item -LiteralPath $path -Force
    if(!$d.PSIsContainer -or ($d.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Unsafe protection journal directory'}
    $acl=$d.GetAccessControl();$owner=$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    if($owner -notin @($admins.Value,$system.Value)){throw 'Untrusted protection journal owner'}
    foreach($ace in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
      if($ace.AccessControlType -eq 'Allow' -and $ace.IdentityReference.Value -notin @($admins.Value,$system.Value)){throw 'Untrusted protection journal permissions'}
    }
    if(!$acl.AreAccessRulesProtected){throw 'Protection journal permissions inherit'}
  } catch {$handle.Dispose();throw}
  return $handle
}
function Assert-Lifetimes($parent,$brokerProcess=$null,$brokerStop=$null) {
  try{$parent.Refresh();if($parent.HasExited -or [string]$parent.StartTime.ToUniversalTime().Ticks -ne [string]$cfg.parentTicks){throw 'COLLECTOR_CANCELLED'}}catch{throw 'COLLECTOR_CANCELLED'}
  if($null -ne $cfg.brokerPid) {
    if($null -eq $brokerProcess -or $null -eq $brokerStop){throw 'COLLECTOR_CANCELLED'}
    try{$brokerProcess.Refresh();if($brokerProcess.HasExited -or [string]$brokerProcess.StartTime.ToUniversalTime().Ticks -ne [string]$cfg.brokerTicks -or $brokerStop.WaitOne(0)){throw 'COLLECTOR_CANCELLED'}}catch{throw 'COLLECTOR_CANCELLED'}
  }
}
function Assert-Lease($control,$parent,$brokerProcess=$null,$brokerStop=$null) {
  $request=Read-Control $control;$now=Now-Ms
  if($null -eq $request -or $request.stop -eq $true -or $request.leaseAt -lt ($now-25000) -or $request.leaseAt -gt ($now+10000)){throw 'COLLECTOR_CANCELLED'}
  Assert-Lifetimes $parent $brokerProcess $brokerStop
}
function Write-Journal($j) {
  # Every parent is admin-owned with a protected DACL. Never deserialize prior policy from userData.
  $temp=Join-Path ([IO.Path]::GetDirectoryName($script:journalPath)) ('policy-'+[Guid]::NewGuid().ToString('N')+'.tmp')
  $bytes=[Text.Encoding]::UTF8.GetBytes(($j | ConvertTo-Json -Depth 8 -Compress))
  $stream=New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
  if([IO.File]::Exists($script:journalPath)){[IO.File]::Replace($temp,$script:journalPath,($script:journalPath+'.bak'),$true)}else{[IO.File]::Move($temp,$script:journalPath)}
}
function Read-Journal {
  foreach($candidate in @($script:journalPath,($script:journalPath+'.bak'))) {
    if(!(Test-Path -LiteralPath $candidate)){continue}
    $f=Get-Item -LiteralPath $candidate -Force
    if(($f.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $f.Length -gt 65536){throw 'Unsafe prior policy journal'}
    try {$j=Get-Content -LiteralPath $candidate -Raw | ConvertFrom-Json;if($j.version -eq 1 -and $j.nonce -cmatch '^[a-f0-9]{32}$' -and $null -ne $j.auditBefore -and $null -ne $j.auditApplied -and @($j.profiles).Count -eq 3){return $j}}catch{}
  }
  throw 'No valid administrator-owned policy journal'
}
function Rule-NotFound($exception) {
  $e=$exception
  while($null -ne $e){if($e.HResult -eq -2147024894 -or $e.HResult -eq -2147023728){return $true};$e=$e.InnerException}
  return $false
}
function Remove-OwnedRule($name,$fw) {
  try{$rule=$fw.Rules.Item([string]$name)}catch{if(Rule-NotFound $_.Exception){return};throw}
  if($rule.Description -ne 'Autopilot: observed blocked source; expires in 30 minutes.'){throw 'Owned firewall rule changed'}
  $fw.Rules.Remove([string]$name)
  try{$remaining=$fw.Rules.Item([string]$name)}catch{if(Rule-NotFound $_.Exception){$remaining=$null}else{throw}}
  if($null -ne $remaining){throw 'Owned firewall rule removal not confirmed'}
}
function Enforced-Rules($j,$fw) {
  $found=@()
  foreach($r in @($j.rules)) {
    try{$native=$fw.Rules.Item([string]$r.name)}catch{if(Rule-NotFound $_.Exception){continue};throw}
    $addressText=[string]$native.RemoteAddresses
    $matchesAddress=$addressText -ceq [string]$r.source -or $addressText -ceq ([string]$r.source+'/32') -or $addressText -ceq ([string]$r.source+'/255.255.255.255') -or $addressText -ceq ([string]$r.source+'/128')
    if($native.Enabled -and [int]$native.Direction -eq 1 -and [int]$native.Action -eq 0 -and [int]$native.Protocol -eq 256 -and [int]$native.Profiles -eq 2147483647 -and $fw.FirewallEnabled(1) -and $fw.FirewallEnabled(2) -and $fw.FirewallEnabled(4) -and (Firewall-Effective $fw) -and $matchesAddress -and $native.Description -eq 'Autopilot: observed blocked source; expires in 30 minutes.') {
      $found+=@{source=$r.source;expiresAt=$r.expiresAt;enforced=$true}
    }
  }
  return $found
}
function Restore-Journal($j,$fw) {
  if($null -eq $j -or $j.version -ne 1){return}
  $failures=New-Object 'Collections.Generic.List[string]'
  try{
    $flags=[AutopilotProtectionNative]::AuditFlags()
    if([AutopilotProtectionNative]::AuditSemanticBits($flags) -eq [AutopilotProtectionNative]::AuditSemanticBits([uint32]$j.auditApplied)){
      [AutopilotProtectionNative]::SetAudit([uint32]$j.auditBefore)
      $restored=[AutopilotProtectionNative]::AuditFlags()
      if([AutopilotProtectionNative]::AuditSemanticBits($restored) -ne [AutopilotProtectionNative]::AuditSemanticBits([uint32]$j.auditBefore)){throw 'Audit policy restoration readback did not match baseline'}
    }else{
      # A later administrator owns the changed value. Observe it again without
      # writing; do not retire our journal if our applied value reappeared.
      $foreign=[AutopilotProtectionNative]::AuditFlags()
      if([AutopilotProtectionNative]::AuditSemanticBits($foreign) -eq [AutopilotProtectionNative]::AuditSemanticBits([uint32]$j.auditApplied)){throw 'Audit policy changed during foreign-policy verification'}
    }
  }catch{$failures.Add('audit')}
  foreach($p in @($j.profiles)) {
    if($p.mask -notin @(1,2,4)){$failures.Add('profile');continue}
    if($p.changed) {
      # Restore each field only while it still has our applied value. Respect a later administrator change.
      try{if(!$p.enabled -and [bool]$fw.FirewallEnabled([int]$p.mask) -eq $true){$fw.FirewallEnabled([int]$p.mask)=[bool]$p.enabled}}catch{$failures.Add('enabled')}
      try{if($p.inbound -ne 0 -and [int]$fw.DefaultInboundAction([int]$p.mask) -eq 0){$fw.DefaultInboundAction([int]$p.mask)=[int]$p.inbound}}catch{$failures.Add('inbound')}
      try{if($p.blockAll -ne $p.appliedBlockAll -and [bool]$fw.BlockAllInboundTraffic([int]$p.mask) -eq [bool]$p.appliedBlockAll){$fw.BlockAllInboundTraffic([int]$p.mask)=[bool]$p.blockAll}}catch{$failures.Add('shield')}
    }
  }
  # Recover any intent committed just before a crash, including a rule absent from a
  # last-known-good backup. Only this admin-journaled nonce's exact rule names qualify.
  $prefix='AutopilotProtection-'+[string]$j.nonce+'-'
  try{$names=@($fw.Rules | ForEach-Object {$_.Name} | Where-Object {$_ -cmatch ('^'+[regex]::Escape($prefix)+'[a-f0-9]{24}$')})}catch{$names=@();$failures.Add('rule-list')}
  foreach($name in $names){try{Remove-OwnedRule $name $fw}catch{$failures.Add('rule')}}
  if($failures.Count -gt 0){throw ('Protection restoration incomplete: '+($failures -join ','))}
}

if($cfg.mode -eq 'prepare') {
  [AutopilotProtectionClient]::PrepareSession([string]$cfg.directory,[int]$cfg.parentPid) | ConvertTo-Json -Compress
  exit 0
}
$fw=New-Object -ComObject HNetCfg.FwPolicy2
if($cfg.mode -eq 'inspect') {
  $audit=$null;$events=@();$state='stopped'
  try {$audit=(([AutopilotProtectionNative]::AuditFlags() -band 2) -ne 0);$events=Read-Events} catch {$state='permission-required'}
  @{nonce=$cfg.nonce;at=(Now-Ms);state=$state;auditEnabled=$audit;firewallProfiles=@(Get-FirewallProfiles $fw);activeProfiles=@(Active-Profiles $fw);firewallServiceRunning=(Firewall-ServiceRunning);firewallPolicyEffective=(Firewall-Effective $fw);recoveryStatus=([AutopilotProtectionNative]::RecoveryStatus());events=@($events);unattributedEvents=$script:unattributedEvents;evidenceAtLimit=$script:evidenceAtLimit;rules=@();publicShield=$false} | ConvertTo-Json -Depth 8 -Compress
  exit 0
}
$base=[IO.Path]::GetFullPath([string]$cfg.directory)
if($base -ne [string]$cfg.directory -or (Get-Item -LiteralPath $base -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Unsafe protection IPC directory'}
$output=$null;$control=$null;$journal=$null;$mutex=$null;$locked=$false;$journalWritten=$false;$programDataHandle=$null;$rootHandle=$null;$journalHandle=$null;$stage='ipc';$bootstrapDiagnostic=$null;$brokerProcess=$null;$brokerStop=$null
try {
  $output=[AutopilotProtectionNative]::OpenExisting((Join-Path $base 'state.json'),$true,[string]$cfg.outputIdentity)
  $control=[AutopilotProtectionNative]::OpenExisting((Join-Path $base 'control.json'),$false,[string]$cfg.controlIdentity)
  if($cfg.mode -notin @('monitor','recover') -or $cfg.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'Invalid collector configuration'}
  if($cfg.shieldScope -notin @('all','public','none')){throw 'Invalid shield scope'}
  $shieldScope=[string]$cfg.shieldScope
  $stage='privilege'
  $identity=[Security.Principal.WindowsIdentity]::GetCurrent();$principal=New-Object Security.Principal.WindowsPrincipal($identity)
  if(!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Administrator approval required'}
  Write-OutputState @{state='starting';shieldScope=$shieldScope;auditEnabled=$null;firewallProfiles=@(Get-FirewallProfiles $fw);activeProfiles=@(Active-Profiles $fw);firewallServiceRunning=(Firewall-ServiceRunning);firewallPolicyEffective=(Firewall-Effective $fw);recoveryStatus=([AutopilotProtectionNative]::RecoveryStatus());events=@();rules=@();publicShield=$false} $output
  $stage='parent'
  $parent=Get-Process -Id ([int]$cfg.parentPid) -ErrorAction Stop
  if([string]$parent.StartTime.ToUniversalTime().Ticks -ne [string]$cfg.parentTicks){throw 'Parent identity changed'}
  if($null -ne $cfg.brokerPid) {
    if([int]$cfg.brokerPid -lt 1 -or [string]$cfg.brokerTicks -notmatch '^\d{10,20}$' -or [string]$cfg.brokerStopEvent -cnotmatch '^Global\\AutopilotProtectionStop_[A-Fa-f0-9]{16,64}_[a-f0-9]{32}$' -or !([string]$cfg.brokerStopEvent).EndsWith([string]$cfg.nonce)){throw 'Invalid broker identity'}
    $brokerProcess=Get-Process -Id ([int]$cfg.brokerPid) -ErrorAction Stop
    $brokerStop=[Threading.EventWaitHandle]::OpenExisting([string]$cfg.brokerStopEvent,[Security.AccessControl.EventWaitHandleRights]::Synchronize)
  }
  Assert-Lease $control $parent $brokerProcess $brokerStop
  $mutex=New-Object Threading.Mutex($false,'Global\AutopilotProtectionCollector')
  try{$locked=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$locked=$true}
  if(!$locked){throw 'Another protection collector is running'}
  $stage='journal'
  $programData=[Environment]::GetFolderPath('CommonApplicationData')
  $programDataHandle=[AutopilotProtectionNative]::PinDirectory($programData)
  $root=Join-Path $programData 'Autopilot';$rootHandle=Trusted-Directory $root
  $journalDir=Join-Path $root 'Protection';$journalHandle=Trusted-Directory $journalDir
  $script:journalPath=Join-Path $journalDir 'policy.json'
  if((Test-Path -LiteralPath $journalPath) -or (Test-Path -LiteralPath ($journalPath+'.bak'))) {
    $stage='recovery'
    Assert-Lease $control $parent $brokerProcess $brokerStop
    $previous=Read-Journal;Restore-Journal $previous $fw
    foreach($file in @($journalPath,($journalPath+'.bak'))){if(Test-Path -LiteralPath $file){Remove-Item -LiteralPath $file -Force}}
  }
  if($cfg.mode -eq 'recover'){return}
  $stage='audit'
  $before=[AutopilotProtectionNative]::AuditFlags();$applied=($before -bor 2) -band 3
  $profileJournal=@()
  foreach($mask in @(1,2,4)) {
    $enabled=[bool]$fw.FirewallEnabled($mask);$inbound=[int]$fw.DefaultInboundAction($mask);$blockAll=[bool]$fw.BlockAllInboundTraffic($mask)
    $wanted=$blockAll -or $shieldScope -eq 'all' -or ($shieldScope -eq 'public' -and $mask -eq 4)
    $profileJournal+=@{mask=$mask;enabled=$enabled;inbound=$inbound;blockAll=$blockAll;appliedBlockAll=$wanted;changed=(!$enabled -or $inbound -ne 0 -or $wanted -ne $blockAll)}
  }
  $journal=@{version=1;nonce=$cfg.nonce;auditBefore=$before;auditApplied=$applied;profiles=$profileJournal;rules=@()}
  Assert-Lease $control $parent $brokerProcess $brokerStop
  Write-Journal $journal;$journalWritten=$true
  Assert-Lease $control $parent $brokerProcess $brokerStop
  [AutopilotProtectionNative]::SetAudit($applied)
  $stage='firewall'
  foreach($p in $profileJournal){if($p.changed){Assert-Lease $control $parent $brokerProcess $brokerStop;$fw.FirewallEnabled([int]$p.mask)=$true;Assert-Lease $control $parent $brokerProcess $brokerStop;$fw.DefaultInboundAction([int]$p.mask)=0;Assert-Lease $control $parent $brokerProcess $brokerStop;$fw.BlockAllInboundTraffic([int]$p.mask)=[bool]$p.appliedBlockAll}}
  $seenCommands=New-Object 'Collections.Generic.HashSet[string]';$lastCommand=$null;$lastRequest=Read-Control $control
  while($true) {
    $fresh=Read-Control $control;if($null -ne $fresh){$lastRequest=$fresh};$request=$lastRequest;$now=Now-Ms
    if($null -eq $request -or $request.stop -eq $true -or $request.leaseAt -lt ($now-25000) -or $request.leaseAt -gt ($now+10000)){break}
    try{Assert-Lifetimes $parent $brokerProcess $brokerStop}catch{break}
    foreach($r in @($journal.rules)){if($r.expiresAt -le $now){Remove-OwnedRule $r.name $fw;$journal.rules=@($journal.rules | Where-Object {$_.name -ne $r.name});Write-Journal $journal}}
    $audit=(([AutopilotProtectionNative]::AuditFlags() -band 2) -ne 0)
    $stage='events';$events=Read-Events
    if($null -ne $request.block -and $request.block.requestId -cmatch '^[a-f0-9]{24}$' -and $seenCommands.Add([string]$request.block.requestId)) {
      $id=[string]$request.block.requestId;$target=@($events | Where-Object {$_.id -ceq [string]$request.block.eventId}) | Select-Object -First 1
      $result='rejected'
      $currentLocals=Local-Addresses
      if($target -and $target.endpointRole -eq 'interface-verified' -and $journal.rules.Count -lt 32 -and (Public-Address $target.source) -and !$currentLocals.Contains($target.source) -and $target.source -notin @($cfg.protectedAddresses)) {
        Assert-Lease $control $parent $brokerProcess $brokerStop
        $name='AutopilotProtection-'+$cfg.nonce+'-'+$id
        $rule=New-Object -ComObject HNetCfg.FWRule;$rule.Name=$name;$rule.Description='Autopilot: observed blocked source; expires in 30 minutes.';$rule.Direction=1;$rule.Action=0;$rule.Enabled=$true;$rule.Profiles=2147483647;$rule.RemoteAddresses=[string]$target.source
        # Journal intent first, so even a crash immediately after COM Add is recoverable.
        $journal.rules+=@{name=$name;source=[string]$target.source;expiresAt=($now+1800000)};Write-Journal $journal
        try{Assert-Lease $control $parent $brokerProcess $brokerStop;$fw.Rules.Add($rule);$confirmed=@(Enforced-Rules $journal $fw | Where-Object {$_.source -eq $target.source});$result=$(if($confirmed.Count -gt 0){'blocked'}else{'failed'})}catch{$result='failed'}
      }
      $lastCommand=@{id=$id;result=$result}
      if($seenCommands.Count -gt 256){throw 'Protection command session limit reached'}
    }
    $effective=Firewall-Effective $fw;$state=$(if(!$effective){'unavailable'}elseif($audit){'monitoring'}else{'audit-disabled'})
    $stage='snapshot'
    Write-OutputState @{state=$state;shieldScope=$shieldScope;auditEnabled=$audit;auditPolicyFlags=([AutopilotProtectionNative]::AuditFlags());auditBaselineFlags=$journal.auditBefore;firewallProfiles=@(Get-FirewallProfiles $fw);activeProfiles=@(Active-Profiles $fw);firewallServiceRunning=(Firewall-ServiceRunning);firewallPolicyEffective=$effective;recoveryStatus='active';events=@($events);unattributedEvents=$script:unattributedEvents;evidenceAtLimit=$script:evidenceAtLimit;rules=@(Enforced-Rules $journal $fw);publicShield=($shieldScope -ne 'none');lastCommand=$lastCommand} $output
    Start-Sleep -Milliseconds 2000
  }
} catch {
  if($_.Exception.Message -notlike '*COLLECTOR_CANCELLED*'){$script:collectorFailed=$true}
  $failure=$_.Exception;for($depth=0;$depth -lt 8 -and $null -ne $failure.InnerException;$depth++){$failure=$failure.InnerException}
  $nativeCode=$(if($failure -is [ComponentModel.Win32Exception]){$failure.NativeErrorCode}else{$failure.HResult})
  $bootstrapDiagnostic=@{stage=$stage;code=$(if($_.Exception.Message -like '*COLLECTOR_CANCELLED*'){'COLLECTOR_CANCELLED'}else{'COLLECTOR_STAGE_FAILED'});exceptionType=$failure.GetType().Name;nativeCode=[int]$nativeCode}
} finally {
  if($journalWritten){try{Restore-Journal $journal $fw;foreach($file in @($journalPath,($journalPath+'.bak'))){if(Test-Path -LiteralPath $file){Remove-Item -LiteralPath $file -Force}}}catch{$script:collectorFailed=$true}}
  $finalState=$(if($script:collectorFailed){'error'}else{'stopped'})
  $finalAudit=$null;try{$finalAudit=[AutopilotProtectionNative]::AuditFlags()}catch{}
  if($output){try{Write-OutputState @{state=$finalState;shieldScope='none';auditEnabled=$(if($null -ne $finalAudit){($finalAudit -band 2) -ne 0}else{$null});auditPolicyFlags=$finalAudit;auditBaselineFlags=$(if($journal){$journal.auditBefore}else{$null});firewallProfiles=@(Get-FirewallProfiles $fw);activeProfiles=@(Active-Profiles $fw);firewallServiceRunning=(Firewall-ServiceRunning);firewallPolicyEffective=(Firewall-Effective $fw);recoveryStatus=([AutopilotProtectionNative]::RecoveryStatus());events=@();rules=@();publicShield=$false;bootstrapDiagnostic=$bootstrapDiagnostic} $output}catch{};$output.Dispose()}
  if($control){$control.Dispose()};if($locked -and $mutex){$mutex.ReleaseMutex()};if($mutex){$mutex.Dispose()}
  if($brokerStop){$brokerStop.Dispose()}
  if($journalHandle){$journalHandle.Dispose()};if($rootHandle){$rootHandle.Dispose()};if($programDataHandle){$programDataHandle.Dispose()}
}
