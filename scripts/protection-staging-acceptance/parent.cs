// Account-free disposable launcher. No new token or desktop implementation.
using System;
using System.IO;
using System.Diagnostics;
using System.Collections.Generic;
using System.Web.Script.Serialization;
using Autopilot.Tun;
public static class ProtectionHostedParent {
  static string Quote(string value){if(String.IsNullOrEmpty(value)||value.IndexOf('"')>=0||value.IndexOf('\r')>=0||value.IndexOf('\n')>=0)throw new Exception("FIXTURE_PATH");return "\""+value+"\"";}
  public static int Main(string[] args){Process child=null;try{
    if(args.Length!=4||args[0]!="-d"||args[2]!="-f"||Environment.GetEnvironmentVariable("GITHUB_ACTIONS")!="true")return 2;
    string root=WinGuard.Full(args[1]);if(!WinGuard.SamePath(root,Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"Autopilot")))return 2;
    var data=new JavaScriptSerializer().Deserialize<Dictionary<string,string>>(File.ReadAllText(args[3]));if(data.Count!=4||!data.ContainsKey("node")||!data.ContainsKey("runtime")||!data.ContainsKey("work")||!data.ContainsKey("mode")||(data["mode"]!="restricted-medium"&&data["mode"]!="elevated"))return 2;
    string runtime=WinGuard.Full(data["runtime"]),workspace=Path.GetFullPath(Path.Combine(Path.GetDirectoryName(runtime),"../.."));
    // runtime lives in the root-reviewed canonical account-free fixture.
    if(!runtime.EndsWith("\\scripts\\protection-staging-acceptance\\runtime.cjs",StringComparison.Ordinal))return 2;
    WinGuard.BindBrokerLifetime();var start=new ProcessStartInfo{FileName=WinGuard.Full(data["node"]),Arguments=Quote(runtime)+" "+Quote(WinGuard.Full(data["work"]))+" "+Quote(data["mode"])+" "+Quote(workspace),WorkingDirectory=workspace,UseShellExecute=false,CreateNoWindow=true};
    foreach(string key in new[]{"GH_TOKEN","GITHUB_TOKEN","HTTP_PROXY","HTTPS_PROXY","ALL_PROXY"})start.EnvironmentVariables.Remove(key);
    start.EnvironmentVariables["PSModulePath"]=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),"WindowsPowerShell","v1.0","Modules");
    child=Process.Start(start);if(child==null)return 3;if(!child.WaitForExit(600000)){child.Kill();child.WaitForExit(10000);return 4;}return child.ExitCode;
  }catch{return 1;}finally{if(child!=null)child.Dispose();}}
}
