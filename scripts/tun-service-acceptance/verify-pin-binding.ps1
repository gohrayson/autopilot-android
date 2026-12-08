# CLR-only Framework 5.1 binder regression. The actual production overload and
# strict identity comparison are extracted, but all filesystem/kernel calls are
# replaced with a fixed in-memory identity. No production native method runs.
[CmdletBinding()]
param([string]$Workspace)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if([string]::IsNullOrEmpty($Workspace)){$Workspace=[IO.Directory]::GetParent([IO.Directory]::GetParent([IO.Directory]::GetParent($MyInvocation.MyCommand.Path).FullName).FullName).FullName}
$process=[Diagnostics.Process]::GetCurrentProcess();$affinity=$process.ProcessorAffinity
try{
  $process.ProcessorAffinity=[IntPtr]3
  if($PSVersionTable.PSVersion.Major -ne 5){throw 'FRAMEWORK_51_PROBE_REQUIRED'}
  $guard=[IO.File]::ReadAllText([IO.Path]::Combine($Workspace,'src\main\tun\tun-native-guard.cs'))
  $overload=[regex]::Match($guard,'public static FilePin Pin\(string path,bool directory\)\{return Pin\(path,directory,null\);\}')
  $comparison=[regex]::Match($guard,'if\(expected!=null&&id!=expected\)\{handle.Dispose\(\);throw new IOException\("FILE_IDENTITY_CHANGED"\);\}')
  if(!$overload.Success -or !$comparison.Success){throw 'PRODUCTION_PIN_CONTRACT_NOT_FOUND'}
  $managed=@'
using System;
using System.IO;
namespace Autopilot.Tun.BindingProbe {
  public sealed class FilePin {public readonly string Identity,Expected;public FilePin(string identity,string expected){Identity=identity;Expected=expected;}}
  public sealed class ManagedHandle {public bool Disposed;public void Dispose(){Disposed=true;}}
  public static class WinGuard {
    public static bool LastExpectedWasNull,LastExpectedWasEmpty,LastDisposed;
    __OVERLOAD__
    public static FilePin Pin(string path,bool directory,string expected){
      var id="fixture-identity";var handle=new ManagedHandle();LastExpectedWasNull=expected==null;LastExpectedWasEmpty=expected==String.Empty;
      try{__COMPARISON__return new FilePin(id,expected);}finally{LastDisposed=handle.Disposed;}
    }
  }
}
'@
  $managed=$managed.Replace('__OVERLOAD__',$overload.Value).Replace('__COMPARISON__',$comparison.Value)
  if($managed -match 'DllImport|CreateFile|kernel32|advapi32'){throw 'NATIVE_METHOD_FORBIDDEN_IN_BINDER_PROBE'}
  Add-Type -TypeDefinition $managed
  $script:passed=0
  function Need([bool]$value,[string]$code){if(!$value){throw $code}}
  function Test([string]$name,[scriptblock]$run){& $run;$script:passed++;'PIN_BINDER_CASE_PASS '+$name}
  function Reject([scriptblock]$run){$code=$null;try{$null=& $run}catch{$exception=$_.Exception;while($null -ne $exception){if($exception.Message -ceq 'FILE_IDENTITY_CHANGED'){$code=$exception.Message;break};$exception=$exception.InnerException}};Need ($code -ceq 'FILE_IDENTITY_CHANGED') 'STRICT_IDENTITY_NOT_REJECTED'}
  Test 'powershell-null-to-string-reproduces-empty-identity-rejection' {Reject {[Autopilot.Tun.BindingProbe.WinGuard]::Pin('fixture',$false,$null)};Need ([Autopilot.Tun.BindingProbe.WinGuard]::LastExpectedWasEmpty -and ![Autopilot.Tun.BindingProbe.WinGuard]::LastExpectedWasNull -and [Autopilot.Tun.BindingProbe.WinGuard]::LastDisposed) 'POWERSHELL_NULL_CONVERSION_NOT_REPRODUCED'}
  Test 'actual-two-argument-overload-passes-genuine-clr-null' {$pin=[Autopilot.Tun.BindingProbe.WinGuard]::Pin('fixture',$false);Need ($pin.Identity -ceq 'fixture-identity' -and $null -eq $pin.Expected -and [Autopilot.Tun.BindingProbe.WinGuard]::LastExpectedWasNull -and ![Autopilot.Tun.BindingProbe.WinGuard]::LastDisposed) 'OVERLOAD_NULL_SENTINEL_LOST'}
  Test 'three-argument-empty-identity-still-rejects' {Reject {[Autopilot.Tun.BindingProbe.WinGuard]::Pin('fixture',$false,'')};Need ([Autopilot.Tun.BindingProbe.WinGuard]::LastDisposed) 'REJECTED_IDENTITY_NOT_RELEASED'}
  Test 'three-argument-wrong-identity-still-rejects' {Reject {[Autopilot.Tun.BindingProbe.WinGuard]::Pin('fixture',$false,'foreign-identity')};Need ([Autopilot.Tun.BindingProbe.WinGuard]::LastDisposed) 'REJECTED_IDENTITY_NOT_RELEASED'}
  Test 'three-argument-correct-identity-still-accepts' {$pin=[Autopilot.Tun.BindingProbe.WinGuard]::Pin('fixture',$false,'fixture-identity');Need ($pin.Expected -ceq $pin.Identity -and ![Autopilot.Tun.BindingProbe.WinGuard]::LastDisposed) 'EXACT_IDENTITY_REJECTED'}
  Test 'every-production-powershell-pin-call-uses-two-arguments' {
    $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($Workspace,'src\main\tun\service-setup.ps1'),[ref]$tokens,[ref]$errors);Need ($errors.Count -eq 0) 'SETUP_PARSE_FAILED';$count=0
    foreach($call in $ast.FindAll({param($node)$node -is [Management.Automation.Language.InvokeMemberExpressionAst]},$true)){if($call.Expression.Extent.Text -ceq '[Autopilot.Tun.WinGuard]' -and $call.Member.Extent.Text -ceq 'Pin'){Need ($call.Arguments.Count -eq 2) 'POWERSHELL_STRING_NULL_SENTINEL_REMAINS';$count++}}
    Need ($count -gt 0) 'NO_PRODUCTION_PIN_CALLS_VERIFIED'
  }
  'PIN_BINDER_PASS passed='+$script:passed+' failed=0 powershell='+$PSVersionTable.PSVersion.ToString()+' productionWin32Invoked=false serviceInstalled=false nativeStarted=false socketOpened=false'
}finally{$process.ProcessorAffinity=$affinity;$process.Dispose()}
