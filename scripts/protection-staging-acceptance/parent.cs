// Account-free disposable launcher. No new token or desktop implementation.
using System;
using System.IO;
using System.Diagnostics;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using Autopilot.Tun;
public static class ProtectionHostedParent {
  sealed class Tail {public const int CapacityChars=32768,MaximumTailBytes=2048;public readonly StringBuilder Text=new StringBuilder();public async Task Drain(StreamReader stream){var buffer=new char[1024];int read;while((read=await stream.ReadAsync(buffer,0,buffer.Length).ConfigureAwait(false))>0){lock(Text){Text.Append(buffer,0,read);if(Text.Length>CapacityChars)Text.Remove(0,Text.Length-CapacityChars);}}}public string Safe(){string text;lock(Text)text=Text.ToString();text=Regex.Replace(text,"(?i)[A-Z]:[\\\\/][^\\r\\n\"<>]*","<path>");text=Regex.Replace(text,"\\\\\\\\[^\\r\\n\"<>]+","<path>");text=Regex.Replace(text,"(?i)https?://[^\\s\"<>]+","<url>");text=Regex.Replace(text,"(?i)(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})","<credential>");text=Regex.Replace(text,"(?i)Bearer\\s+[A-Za-z0-9._~+/=-]+","Bearer <credential>");text=Regex.Replace(text,"[\\x00-\\x08\\x0b\\x0c\\x0e-\\x1f\\x7f]","?");byte[] bytes=Encoding.UTF8.GetBytes(text);int start=Math.Max(0,bytes.Length-MaximumTailBytes);while(start<bytes.Length&&(bytes[start]&0xc0)==0x80)start++;return Encoding.UTF8.GetString(bytes,start,bytes.Length-start);}}
  static string Quote(string value){if(String.IsNullOrEmpty(value)||value.IndexOf('"')>=0||value.IndexOf('\r')>=0||value.IndexOf('\n')>=0)throw new Exception("FIXTURE_PATH");return "\""+value+"\"";}
  public static int Main(string[] args){Process child=null;string work=null,stage="arguments",errorType=null;int? nativeExit=null,errorHResult=null,nodePid=null;var stdout=new Tail();var stderr=new Tail();Task outDrain=null,errDrain=null;try{
    // The approved restricted launcher deliberately strips GH environment.
    // The outer PowerShell entry enforces hosted-only identity; this child
    // binds its exact canonical runtime, fresh nonce work path and config.
    if(args.Length!=4||args[0]!="-d"||args[2]!="-f")return 2;
    string root=WinGuard.Full(args[1]);if(!WinGuard.SamePath(root,Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"Autopilot")))return 2;
    var data=new JavaScriptSerializer().Deserialize<Dictionary<string,string>>(File.ReadAllText(args[3]));if(data.Count!=4||!data.ContainsKey("node")||!data.ContainsKey("runtime")||!data.ContainsKey("work")||!data.ContainsKey("mode")||(data["mode"]!="restricted-medium"&&data["mode"]!="elevated"))return 2;
    string runtime=WinGuard.Full(data["runtime"]),workspace=Path.GetFullPath(Path.Combine(Path.GetDirectoryName(runtime),"../.."));work=WinGuard.Full(data["work"]);
    // runtime lives in the root-reviewed canonical account-free fixture.
    if(!runtime.EndsWith("\\scripts\\protection-staging-acceptance\\runtime.cjs",StringComparison.Ordinal))return 2;
    if(!Regex.IsMatch(Path.GetFileName(work),"^autopilot-protection-hosted-[a-f0-9]{32}$")||!WinGuard.SamePath(WinGuard.Full(args[3]),Path.Combine(work,"parent.json")))return 2;
    stage="child-spawn";WinGuard.BindBrokerLifetime();var start=new ProcessStartInfo{FileName=WinGuard.Full(data["node"]),Arguments=Quote(runtime)+" "+Quote(work)+" "+Quote(data["mode"])+" "+Quote(workspace),WorkingDirectory=workspace,UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true};
    foreach(string key in new[]{"GH_TOKEN","GITHUB_TOKEN","HTTP_PROXY","HTTPS_PROXY","ALL_PROXY"})start.EnvironmentVariables.Remove(key);
    start.EnvironmentVariables["PSModulePath"]=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),"WindowsPowerShell","v1.0","Modules");
    start.EnvironmentVariables["GITHUB_ACTIONS"]="true";start.EnvironmentVariables["RUNNER_ENVIRONMENT"]="github-hosted";start.EnvironmentVariables["GITHUB_REPOSITORY"]="gohrayson/autopilot-android";start.EnvironmentVariables["RUNNER_TEMP"]=Path.GetDirectoryName(work);
    child=Process.Start(start);if(child==null)return 3;nodePid=child.Id;outDrain=stdout.Drain(child.StandardOutput);errDrain=stderr.Drain(child.StandardError);stage="child-running";if(!child.WaitForExit(600000)){child.Kill();child.WaitForExit(10000);stage="child-timeout";return 4;}nativeExit=child.ExitCode;stage="child-exited";return child.ExitCode;
  }catch(Exception error){errorType=error.GetType().Name;errorHResult=error.HResult;return 1;}finally{if(child!=null){try{if(child.HasExited){if(!nativeExit.HasValue)nativeExit=child.ExitCode;var drains=new[]{outDrain,errDrain};if(outDrain!=null&&errDrain!=null)try{Task.WaitAll(drains,2000);}catch{}}}catch{};child.Dispose();}if(work!=null&&Regex.IsMatch(Path.GetFileName(work),"^autopilot-protection-hosted-[a-f0-9]{32}$"))try{File.WriteAllText(Path.Combine(work,"parent-diagnostic.json"),new JavaScriptSerializer().Serialize(new{stage=stage,nodePid=nodePid,nodeExitCode=nativeExit,errorType=errorType,errorHResult=errorHResult,stdoutTail=stdout.Safe(),stderrTail=stderr.Safe(),maximumTailBytes=Tail.MaximumTailBytes,privateRingChars=Tail.CapacityChars,redacted=true}));}catch{}}}
}
