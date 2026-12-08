# Pure validation/metadata/source-order probe. Never calls QueryFullProcessImageName,
# Process(), CreateProcess, ResumeThread, any other native API, or service entry.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
try{
  $process.ProcessorAffinity=[IntPtr]3
  $manifest=[IO.File]::ReadAllText([IO.Path]::Combine($Workspace,'assets\tun\service-manifest.json'))|ConvertFrom-Json;$assemblyFile=[IO.Path]::Combine($Workspace,'assets\tun\AutopilotTunService.exe')
  $sha=[Security.Cryptography.SHA256]::Create();try{$actual=[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($assemblyFile))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
  if($actual -cne $manifest.serviceHash){throw 'PROCESS_IMAGE_ASSEMBLY_HASH_MISMATCH'}
  $assembly=[Reflection.Assembly]::LoadFrom($assemblyFile);$guard=$assembly.GetType('Autopilot.Tun.WinGuard',$true);$flags=[Reflection.BindingFlags]::NonPublic -bor [Reflection.BindingFlags]::Static
  $validate=$guard.GetMethod('ValidateProcessImage',$flags);if($null -eq $validate){throw 'PURE_PROCESS_IMAGE_VALIDATOR_MISSING'}
  $source=[IO.File]::ReadAllText([IO.Path]::Combine($Workspace,'src\main\tun\tun-native-guard.cs'));$script:passed=0
  function Need([bool]$value,[string]$code){if(!$value){throw $code}}
  function Test([string]$name,[scriptblock]$run){& $run;$script:passed++;'PROCESS_IMAGE_CASE_PASS '+$name}
  function Validate([AllowNull()][string]$image,[uint32]$characters){return $validate.Invoke($null,[object[]]@($image,$characters))}
  function Reject([scriptblock]$run){$rejected=$false;try{$null=& $run}catch{$rejected=$true};Need $rejected 'INVALID_PROCESS_IMAGE_ACCEPTED'}
  Test 'actual-validator-accepts-canonical-kernel-win32-image' {$image='C:\AutopilotFixture\capture.exe';Need ((Validate $image $image.Length) -ceq $image) 'CANONICAL_KERNEL_IMAGE_REJECTED'}
  Test 'actual-validator-preserves-unicode-win32-image' {$image='C:\VPN\地区\capture.exe';Need ((Validate $image $image.Length) -ceq $image) 'UNICODE_KERNEL_IMAGE_CHANGED'}
  Test 'empty-kernel-response-rejected' {Reject {Validate '' 0}}
  Test 'reported-length-mismatch-rejected' {$image='C:\AutopilotFixture\capture.exe';Reject {Validate $image ($image.Length-1)}}
  Test 'oversized-response-rejected-at-existing-identity-bound' {$image='C:\'+('a'*2046);Reject {Validate $image $image.Length}}
  Test 'unc-kernel-response-rejected' {$image='\\foreign\share\capture.exe';Reject {Validate $image $image.Length}}
  Test 'native-device-path-format-rejected' {$image='\Device\HarddiskVolume1\capture.exe';Reject {Validate $image $image.Length}}
  Test 'embedded-nul-response-rejected' {$image="C:\capture`0.exe";Reject {Validate $image $image.Length}}
  Test 'relative-image-response-rejected' {$image='capture.exe';Reject {Validate $image $image.Length}}
  Test 'compiled-pinvoke-is-exact-unicode-kernel-query' {$query=$guard.GetMethod('QueryFullProcessImageName',$flags);Need ($null -ne $query) 'KERNEL_IMAGE_QUERY_MISSING';$attribute=[Runtime.InteropServices.DllImportAttribute]::GetCustomAttribute($query,[Runtime.InteropServices.DllImportAttribute]);Need ($attribute.Value -ceq 'kernel32.dll' -and $attribute.EntryPoint -ceq 'QueryFullProcessImageNameW' -and $attribute.ExactSpelling -and $attribute.SetLastError -and $attribute.CharSet -eq [Runtime.InteropServices.CharSet]::Unicode) 'KERNEL_QUERY_DECLARATION_CHANGED'}
  Test 'image-query-is-bounded-and-does-not-enumerate-mainmodule' {
    $begin=$source.IndexOf('public static ProcessPin Process(int pid)');$end=$source.IndexOf('public static int ParentPid', $begin);Need ($begin -ge 0 -and $end -gt $begin) 'PROCESS_QUERY_SOURCE_MISSING';$section=$source.Substring($begin,$end-$begin)
    Need ($section -notmatch '\.MainModule' -and $section.Contains('ProcessImage(process)') -and $section.Contains('new StringBuilder(2049)') -and $section.Contains('QueryFullProcessImageName(process.Handle,0,image,ref characters)')) 'LOADER_DEPENDENCY_OR_UNBOUNDED_QUERY_REINTRODUCED'
  }
  Test 'suspended-create-identity-and-journal-still-precede-resume' {
    $begin=$source.IndexOf('public static CaptureChild StartCapture(');$end=$source.IndexOf('public static void AdminOnly', $begin);Need ($begin -ge 0 -and $end -gt $begin) 'CAPTURE_LIFECYCLE_SOURCE_MISSING';$section=$source.Substring($begin,$end-$begin)
    $create=$section.IndexOf('0x08000404u');$identity=$section.IndexOf('result.Process=Process((int)created.pid)');$journal=$section.IndexOf('beforeResume(result.Process)');$resume=$section.IndexOf('ResumeThread(created.thread)')
    Need ($create -ge 0 -and $identity -gt $create -and $journal -gt $identity -and $resume -gt $journal -and $section.Contains('!SamePath(result.Process.Image,image)') -and $section.Contains('ParentPid(result.Process.Process)')) 'PRE_RESUME_IDENTITY_OR_JOURNAL_ORDER_CHANGED'
  }
  'PROCESS_IMAGE_CONTRACT_PASS passed='+$script:passed+' failed=0 kernelQueryInvoked=false childCreated=false childResumed=false serviceInstalled=false nativeStarted=false actualAssemblySha256='+$actual
}finally{$process.ProcessorAffinity=$affinity;$process.Dispose()}
