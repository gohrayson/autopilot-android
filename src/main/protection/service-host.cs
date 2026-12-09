// Privileged broker. Production builds have no fixture/test entry point.
using System;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.RegularExpressions;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.ServiceProcess;
using System.Threading;
using System.Web.Script.Serialization;
using Microsoft.Win32.SafeHandles;
[assembly:System.Reflection.AssemblyVersion("1.0.0.0")]
[assembly:System.Reflection.AssemblyFileVersion("1.0.0.0")]

namespace Autopilot.Protection {
  public static class Native {
    [StructLayout(LayoutKind.Sequential)] struct FileInfo { public uint Attr,C1,C2,A1,A2,W1,W2,Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow; }
    [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle file,out FileInfo info);
    [DllImport("kernel32.dll",SetLastError=true)] public static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe,out uint pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr value);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool GetTokenInformation(IntPtr token,int kind,IntPtr info,int size,out int needed);
    public static string ProcessSid(Process process) {
      IntPtr token; if(!OpenProcessToken(process.Handle,8,out token)) throw new IOException("OWNER_QUERY_FAILED");
      try { int needed; GetTokenInformation(token,1,IntPtr.Zero,0,out needed); if(needed<8||needed>65536)throw new IOException("OWNER_QUERY_FAILED");
        IntPtr b=Marshal.AllocHGlobal(needed); try {if(!GetTokenInformation(token,1,b,needed,out needed))throw new IOException("OWNER_QUERY_FAILED");return new SecurityIdentifier(Marshal.ReadIntPtr(b)).Value;} finally{Marshal.FreeHGlobal(b);} }
      finally{CloseHandle(token);}
    }
    public static SafeFileHandle Pin(string path,bool directory,string expected) {
      var h=CreateFile(path,0x80000000u,3,IntPtr.Zero,3,directory?0x02200000u:0x00200000u,IntPtr.Zero);
      if(h.IsInvalid)throw new IOException("PATH_OPEN_FAILED");
      FileInfo f; if(!GetFileInformationByHandle(h,out f)||(f.Attr&0x400)!=0||((f.Attr&0x10)!=0)!=directory||(!directory&&f.Links!=1)) {h.Dispose();throw new IOException("UNSAFE_PATH");}
      string id=f.Volume+":"+f.IndexHigh+":"+f.IndexLow;
      if(expected!=null&&id!=expected){h.Dispose();throw new IOException("FILE_IDENTITY_CHANGED");}
      return h;
    }
    public static string Identity(string path) { using(var h=Pin(path,false,null)){FileInfo f;if(!GetFileInformationByHandle(h,out f))throw new IOException("FILE_IDENTITY_FAILED");return f.Volume+":"+f.IndexHigh+":"+f.IndexLow;} }
  }

  public static class Guard {
    public static readonly string Admins="S-1-5-32-544", System="S-1-5-18";
    public static string Full(string path) {if(String.IsNullOrEmpty(path)||path.Length>2048||path.IndexOf('\0')>=0||path.StartsWith("\\\\")||path.IndexOf(':')!=1)throw new IOException("INVALID_PATH");var p=Path.GetFullPath(path);if(!String.Equals(path,p,StringComparison.OrdinalIgnoreCase))throw new IOException("NONCANONICAL_PATH");return p.TrimEnd('\\');}
    public static void Owner(string path,bool directory,string sid,bool admin) {
      FileSystemSecurity a=directory?(FileSystemSecurity)new DirectoryInfo(path).GetAccessControl():(FileSystemSecurity)new FileInfo(path).GetAccessControl();
      string owner=a.GetOwner(typeof(SecurityIdentifier)).Value;
      if(admin) {
        if(owner!=Admins&&owner!=System)throw new IOException("UNTRUSTED_OWNER");
        if(directory&&!a.AreAccessRulesProtected)throw new IOException("INHERITED_ADMIN_ACL");
        foreach(FileSystemAccessRule r in a.GetAccessRules(true,true,typeof(SecurityIdentifier))) if(r.AccessControlType==AccessControlType.Allow&&r.IdentityReference.Value!=Admins&&r.IdentityReference.Value!=System)throw new IOException("UNTRUSTED_ADMIN_ACL");
      } else if(owner!=sid)throw new IOException("UNTRUSTED_USER_OWNER");
    }
    public static List<IDisposable> Ancestors(string path) {
      string full=Full(path), current=Path.GetPathRoot(full);var pins=new List<IDisposable>();
      try {foreach(string part in full.Substring(current.Length).Split('\\')){if(part.Length==0)continue;current=Path.Combine(current,part);pins.Add(Native.Pin(current,true,null));}return pins;}
      catch{Dispose(pins);throw;}
    }
    public static void Dispose(IEnumerable<IDisposable> values){foreach(var v in values)try{v.Dispose();}catch{}}
    public static string Hash(string path) {using(var s=File.OpenRead(path))using(var h=SHA256.Create())return BitConverter.ToString(h.ComputeHash(s)).Replace("-","").ToLowerInvariant();}
    public static string SidHash(string sid){using(var h=SHA256.Create())return BitConverter.ToString(h.ComputeHash(Encoding.UTF8.GetBytes(sid))).Replace("-","").ToLowerInvariant().Substring(0,16);}
    public static void Exact(Dictionary<string,object> value,string[] keys) {if(value==null||value.Count!=keys.Length)throw new IOException("INVALID_FIELDS");foreach(string k in keys)if(!value.ContainsKey(k))throw new IOException("INVALID_FIELDS");}
    public static string Text(Dictionary<string,object> v,string k,int max){object o; if(!v.TryGetValue(k,out o)||!(o is string)||((string)o).Length==0||((string)o).Length>max||Regex.IsMatch((string)o,"[\\x00-\\x1f\\x7f]"))throw new IOException("INVALID_FIELD");return (string)o;}
    public static int Number(Dictionary<string,object> v,string k){object o;if(!v.TryGetValue(k,out o)||(!(o is int)&&!(o is long)))throw new IOException("INVALID_FIELD");long n=Convert.ToInt64(o);if(n<1||n>Int32.MaxValue)throw new IOException("INVALID_FIELD");return (int)n;}
  }

  public sealed class Configuration {
    public const int Protocol=1;
    public const string Version="1.0.0";
    public string ServiceName,PipeName,UserSid,UserDataRoot,CollectorPath,CollectorHash,ServiceHash,Root;
    public List<IDisposable> Pins=new List<IDisposable>();
    public static Configuration Load(string file,bool fixture) {
      var c=new Configuration(); string cfg=Guard.Full(file);c.Root=Path.GetDirectoryName(cfg);
      c.Pins.AddRange(Guard.Ancestors(c.Root)); c.Pins.Add(Native.Pin(cfg,false,null));
      if(!fixture){Guard.Owner(c.Root,true,null,true);Guard.Owner(cfg,false,null,true);}
      if(new FileInfo(cfg).Length>8192)throw new IOException("CONFIG_SIZE");
      var d=Json.Decode(File.ReadAllText(cfg));
      Guard.Exact(d,new[]{"protocolVersion","serviceVersion","serviceName","pipeName","userSid","userDataRoot","collectorHash","serviceHash"});
      if(Guard.Number(d,"protocolVersion")!=Protocol||Guard.Text(d,"serviceVersion",16)!=Version)throw new IOException("CONFIG_VERSION");
      c.UserSid=Guard.Text(d,"userSid",184);var sid=new SecurityIdentifier(c.UserSid);if(sid.IsWellKnown(WellKnownSidType.LocalSystemSid)||sid.IsWellKnown(WellKnownSidType.AnonymousSid))throw new IOException("CONFIG_SID");
      c.ServiceName="AutopilotProtection_"+Guard.SidHash(c.UserSid);c.PipeName=c.ServiceName;
      if(Guard.Text(d,"serviceName",80)!=c.ServiceName||Guard.Text(d,"pipeName",80)!=c.PipeName)throw new IOException("CONFIG_NAME");
      c.UserDataRoot=Guard.Full(Guard.Text(d,"userDataRoot",2048));
      c.CollectorHash=Guard.Text(d,"collectorHash",64);c.ServiceHash=Guard.Text(d,"serviceHash",64);
      if(!Regex.IsMatch(c.CollectorHash,"^[a-f0-9]{64}$")||!Regex.IsMatch(c.ServiceHash,"^[a-f0-9]{64}$"))throw new IOException("CONFIG_HASH");
      c.CollectorPath=Path.Combine(c.Root,"collector.ps1");c.Pins.Add(Native.Pin(c.CollectorPath,false,null));
      if(!fixture) {
        var expected=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"Autopilot","ProtectionService",Guard.SidHash(c.UserSid));
        if(!String.Equals(c.Root,expected,StringComparison.OrdinalIgnoreCase))throw new IOException("CONFIG_ROOT");
        Guard.Owner(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"Autopilot"),true,null,true);
        Guard.Owner(Path.GetDirectoryName(c.Root),true,null,true);Guard.Owner(c.CollectorPath,false,null,true);
        if(Guard.Hash(Process.GetCurrentProcess().MainModule.FileName)!=c.ServiceHash)throw new IOException("SERVICE_HASH");
      }
      if(Guard.Hash(c.CollectorPath)!=c.CollectorHash)throw new IOException("COLLECTOR_HASH");return c;
    }
  }

  public static class Json {
    // Parse only JSON data. No serializer type resolver, __type metadata,
    // duplicate keys, floating point coercions, or object construction hooks.
    sealed class Parser {
      readonly string text;int at;
      public Parser(string value){text=value;}
      void Space(){while(at<text.Length&&(text[at]==' '||text[at]=='\r'||text[at]=='\n'||text[at]=='\t'))at++;}
      char Next(){if(at>=text.Length)throw new IOException("JSON_SYNTAX");return text[at++];}
      string String(){if(Next()!='"')throw new IOException("JSON_SYNTAX");var b=new StringBuilder();while(at<text.Length){char c=Next();if(c=='"')return b.ToString();if(c<' ')throw new IOException("JSON_SYNTAX");if(c=='\\'){char escape=Next();switch(escape){case '"':case '\\':case '/':c=escape;break;case 'b':c='\b';break;case 'f':c='\f';break;case 'n':c='\n';break;case 'r':c='\r';break;case 't':c='\t';break;case 'u':int code=0;for(int i=0;i<4;i++){char h=Next();int n=h>='0'&&h<='9'?h-'0':h>='a'&&h<='f'?h-'a'+10:h>='A'&&h<='F'?h-'A'+10:-1;if(n<0)throw new IOException("JSON_SYNTAX");code=code*16+n;}c=(char)code;break;default:throw new IOException("JSON_SYNTAX");}}b.Append(c);}throw new IOException("JSON_SYNTAX");}
      object Value(int depth){if(depth>16)throw new IOException("JSON_DEPTH");Space();if(at>=text.Length)throw new IOException("JSON_SYNTAX");char c=text[at];if(c=='"')return String();if(c=='{'){at++;var d=new Dictionary<string,object>(StringComparer.Ordinal);Space();if(at<text.Length&&text[at]=='}'){at++;return d;}while(true){Space();string key=String();if(key=="__type")throw new IOException("JSON_TYPE_METADATA");if(d.ContainsKey(key))throw new IOException("JSON_DUPLICATE_KEY");Space();if(Next()!=':')throw new IOException("JSON_SYNTAX");d.Add(key,Value(depth+1));Space();char end=Next();if(end=='}')return d;if(end!=',')throw new IOException("JSON_SYNTAX");}}
        if(c=='['){at++;var a=new List<object>();Space();if(at<text.Length&&text[at]==']'){at++;return a.ToArray();}while(true){a.Add(Value(depth+1));Space();char end=Next();if(end==']')return a.ToArray();if(end!=',')throw new IOException("JSON_SYNTAX");}}
        foreach(string literal in new[]{"true","false","null"})if(at+literal.Length<=text.Length&&text.Substring(at,literal.Length)==literal){at+=literal.Length;return literal=="null"?null:(object)(literal=="true");}
        int start=at;if(c=='-')at++;if(at>=text.Length||text[at]<'0'||text[at]>'9')throw new IOException("JSON_SYNTAX");if(text[at]=='0')at++;else while(at<text.Length&&text[at]>='0'&&text[at]<='9')at++;long number;if(!Int64.TryParse(text.Substring(start,at-start),NumberStyles.AllowLeadingSign,CultureInfo.InvariantCulture,out number))throw new IOException("JSON_NUMBER");return number;}
      public object Parse(){object value=Value(0);Space();if(at!=text.Length)throw new IOException("JSON_SYNTAX");return value;}
    }
    public static Dictionary<string,object> Decode(string value){if(value==null||Encoding.UTF8.GetByteCount(value)>16384)throw new IOException("REQUEST_SIZE");var d=new Parser(value).Parse() as Dictionary<string,object>;if(d==null)throw new IOException("REQUEST_OBJECT");return d;}
    public static byte[] Encode(object value){var b=Encoding.UTF8.GetBytes(new JavaScriptSerializer{MaxJsonLength=16384,RecursionLimit=16}.Serialize(value));if(b.Length>16384)throw new IOException("RESPONSE_SIZE");return b;}
    static void ReadExact(Stream stream,byte[] bytes,DateTime deadline){int at=0;while(at<bytes.Length){int remain=(int)Math.Ceiling((deadline-DateTime.UtcNow).TotalMilliseconds);if(remain<=0)throw new IOException("PIPE_TIMEOUT");var work=stream.BeginRead(bytes,at,bytes.Length-at,null,null);if(!work.AsyncWaitHandle.WaitOne(remain))throw new IOException("PIPE_TIMEOUT");int n=stream.EndRead(work);work.AsyncWaitHandle.Close();if(n==0)throw new IOException("PIPE_EOF");at+=n;}}
    public static string ReadFrame(Stream stream){DateTime end=DateTime.UtcNow.AddSeconds(5);byte[] length=new byte[4];ReadExact(stream,length,end);int n=BitConverter.ToInt32(length,0);if(n<1||n>16384)throw new IOException("REQUEST_SIZE");byte[] data=new byte[n];ReadExact(stream,data,end);return new UTF8Encoding(false,true).GetString(data);}
    public static void WriteFrame(Stream stream,object value){byte[] b=Encode(value),n=BitConverter.GetBytes(b.Length),all=new byte[b.Length+4];Buffer.BlockCopy(n,0,all,0,4);Buffer.BlockCopy(b,0,all,4,b.Length);var work=stream.BeginWrite(all,0,all.Length,null,null);if(!work.AsyncWaitHandle.WaitOne(5000))throw new IOException("PIPE_TIMEOUT");stream.EndWrite(work);work.AsyncWaitHandle.Close();stream.Flush();}
  }

  sealed class Launch : IDisposable {
    public Process Process;public string Fingerprint;public EventWaitHandle StopEvent;public List<IDisposable> Pins;public DateTime CreatedAt;
    public void Dispose(){if(Pins!=null){Guard.Dispose(Pins);Pins=null;}if(StopEvent!=null){StopEvent.Dispose();StopEvent=null;}if(Process!=null){Process.Dispose();Process=null;}}
  }
  public sealed class Broker : IDisposable {
    readonly Configuration cfg;readonly bool fixture;readonly object gate=new object();readonly Dictionary<string,Launch> launches=new Dictionary<string,Launch>();
    volatile bool running=true;NamedPipeServerStream waiting;Thread worker;readonly ManualResetEvent started=new ManualResetEvent(false);Exception startError;
    public Broker(Configuration config,bool test){cfg=config;fixture=test;}
    public void Start(){worker=new Thread(Loop);worker.IsBackground=true;worker.Start();if(!started.WaitOne(3000))throw new IOException("PIPE_START_TIMEOUT");if(startError!=null)throw new IOException("PIPE_START_FAILED",startError);}
    public bool Alive {get{return worker!=null&&worker.IsAlive;}}
    NamedPipeServerStream Pipe(){var security=new PipeSecurity();security.SetAccessRuleProtection(true,false);security.SetOwner(new SecurityIdentifier(fixture?cfg.UserSid:Guard.System));security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier("S-1-5-2"),PipeAccessRights.FullControl,AccessControlType.Deny));foreach(var sid in new[]{Guard.System,Guard.Admins})security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(sid),PipeAccessRights.FullControl,AccessControlType.Allow));security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(cfg.UserSid),PipeAccessRights.ReadWrite,AccessControlType.Allow));return new NamedPipeServerStream(cfg.PipeName,PipeDirection.InOut,1,PipeTransmissionMode.Byte,PipeOptions.Asynchronous,16388,16388,security);}
    void Loop(){while(running){try{using(var pipe=Pipe()){waiting=pipe;var connection=pipe.BeginWaitForConnection(null,null);started.Set();while(running&&!connection.AsyncWaitHandle.WaitOne(250)){}if(!running){connection.AsyncWaitHandle.Close();break;}pipe.EndWaitForConnection(connection);connection.AsyncWaitHandle.Close();uint pid;if(!Native.GetNamedPipeClientProcessId(pipe.SafePipeHandle,out pid))throw new IOException("CLIENT_IDENTITY");using(var p=Process.GetProcessById((int)pid))if(Native.ProcessSid(p)!=cfg.UserSid)throw new IOException("CLIENT_IDENTITY");object result;try{result=Handle(Json.Decode(Json.ReadFrame(pipe)));}catch(Exception e){result=new{protocolVersion=1,ok=false,code=SafeCode(e)};}Json.WriteFrame(pipe,result);}}catch(Exception e){if(!started.WaitOne(0)){startError=e;running=false;started.Set();}else if(running)Thread.Sleep(100);}finally{waiting=null;}}}
    public static string SafeCode(Exception error){string m=error.Message;return Regex.IsMatch(m??"","^[A-Z][A-Z0-9_]{1,70}$")?m:"SERVICE_OPERATION_FAILED";}
    object Handle(Dictionary<string,object> request){
      Guard.Exact(request,request.ContainsKey("config")?new[]{"protocolVersion","requestId","action","config"}:new[]{"protocolVersion","requestId","action"});
      if(Guard.Number(request,"protocolVersion")!=1)throw new IOException("PROTOCOL_VERSION");string id=Guard.Text(request,"requestId",24);if(!Regex.IsMatch(id,"^[a-f0-9]{24}$"))throw new IOException("REQUEST_ID");string action=Guard.Text(request,"action",16);
      if(action=="status"&&!request.ContainsKey("config"))return new{protocolVersion=1,ok=true,state="ready",serviceVersion=Configuration.Version,pid=Process.GetCurrentProcess().Id,collectorHash=cfg.CollectorHash,serviceHash=cfg.ServiceHash};
      if(action!="launch"||!request.ContainsKey("config"))throw new IOException("UNSUPPORTED_ACTION");return LaunchCollector(request["config"] as Dictionary<string,object>);
    }
    object LaunchCollector(Dictionary<string,object> input){
      Guard.Exact(input,new[]{"mode","nonce","directory","shieldScope","parentPid","parentTicks","outputIdentity","controlIdentity","protectedAddresses"});
      string mode=Guard.Text(input,"mode",10),nonce=Guard.Text(input,"nonce",32),scope=Guard.Text(input,"shieldScope",10);
      if((mode!="monitor"&&mode!="recover")||!Regex.IsMatch(nonce,"^[a-f0-9]{32}$")||(scope!="all"&&scope!="public"&&scope!="none"))throw new IOException("INVALID_LAUNCH");
      int pid=Guard.Number(input,"parentPid");string ticks=Guard.Text(input,"parentTicks",20);if(!Regex.IsMatch(ticks,"^[0-9]{10,20}$"))throw new IOException("PARENT_IDENTITY");
      using(var parent=Process.GetProcessById(pid)){if(Native.ProcessSid(parent)!=cfg.UserSid||parent.StartTime.ToUniversalTime().Ticks.ToString(CultureInfo.InvariantCulture)!=ticks)throw new IOException("PARENT_IDENTITY");}
      string directory=Guard.Full(Guard.Text(input,"directory",2048)),root=Path.Combine(cfg.UserDataRoot,"protection");
      if(!String.Equals(Path.GetDirectoryName(directory),root,StringComparison.OrdinalIgnoreCase)||!Regex.IsMatch(Path.GetFileName(directory),"^protection-[A-Za-z0-9]+$"))throw new IOException("SESSION_PATH");
      string output=Guard.Text(input,"outputIdentity",100),control=Guard.Text(input,"controlIdentity",100);if(!Regex.IsMatch(output,"^[0-9]+:[0-9]+:[0-9]+$")||!Regex.IsMatch(control,"^[0-9]+:[0-9]+:[0-9]+$"))throw new IOException("FILE_IDENTITY");
      object[] ips=input["protectedAddresses"] as object[];if(ips==null||ips.Length>32)throw new IOException("PROTECTED_ADDRESSES");foreach(object value in ips){IPAddress ip;string s=value as string;if(s==null||s.Length>45||s.IndexOf('%')>=0||!IPAddress.TryParse(s,out ip)||!String.Equals(ip.ToString(),s,StringComparison.OrdinalIgnoreCase))throw new IOException("PROTECTED_ADDRESSES");}
      string fingerprint=Convert.ToBase64String(Json.Encode(input));
      lock(gate){Launch prior;if(launches.TryGetValue(nonce,out prior)){if(prior.Fingerprint!=fingerprint)throw new IOException("REQUEST_REPLAY_MISMATCH");if(prior.Process!=null&&!prior.Process.HasExited)return new{protocolVersion=1,ok=true,launched=true,pid=prior.Process.Id};throw new IOException("REQUEST_ALREADY_FINISHED");}
        var expired=new List<string>();foreach(var pair in launches)if(pair.Value.Process!=null&&pair.Value.Process.HasExited&&DateTime.UtcNow-pair.Value.CreatedAt>TimeSpan.FromMinutes(1))expired.Add(pair.Key);foreach(string key in expired){launches[key].Dispose();launches.Remove(key);}
        foreach(var l in launches.Values)if(l.Process!=null&&!l.Process.HasExited)throw new IOException("COLLECTOR_BUSY");if(launches.Count>=64)throw new IOException("SESSION_LIMIT");
        var pins=Guard.Ancestors(directory);EventWaitHandle stop=null;Process child=null;
        try {
          Guard.Owner(cfg.UserDataRoot,true,cfg.UserSid,false);Guard.Owner(root,true,cfg.UserSid,false);Guard.Owner(directory,true,cfg.UserSid,false);
          foreach(var file in new[]{"state.json","control.json"}){string full=Path.Combine(directory,file);pins.Add(Native.Pin(full,false,file=="state.json"?output:control));Guard.Owner(full,false,cfg.UserSid,false);}
          if(Guard.Hash(cfg.CollectorPath)!=cfg.CollectorHash)throw new IOException("COLLECTOR_HASH");
          string eventName="Global\\AutopilotProtectionStop_"+Guard.SidHash(cfg.UserSid)+"_"+nonce;var sec=new EventWaitHandleSecurity();sec.SetAccessRuleProtection(true,false);foreach(string sid in new[]{Guard.System,Guard.Admins})sec.AddAccessRule(new EventWaitHandleAccessRule(new SecurityIdentifier(sid),EventWaitHandleRights.FullControl,AccessControlType.Allow));
          if(fixture)sec.AddAccessRule(new EventWaitHandleAccessRule(new SecurityIdentifier(cfg.UserSid),EventWaitHandleRights.FullControl,AccessControlType.Allow));
          bool created;stop=new EventWaitHandle(false,EventResetMode.ManualReset,eventName,out created,sec);if(!created)throw new IOException("STOP_EVENT_EXISTS");
          var launch=new Dictionary<string,object>(input);launch["brokerPid"]=Process.GetCurrentProcess().Id;launch["brokerTicks"]=Process.GetCurrentProcess().StartTime.ToUniversalTime().Ticks.ToString(CultureInfo.InvariantCulture);launch["brokerStopEvent"]=eventName;
          string ps=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),"WindowsPowerShell\\v1.0\\powershell.exe");
          string encoded=Convert.ToBase64String(Json.Encode(launch));var info=new ProcessStartInfo(ps,"-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \""+cfg.CollectorPath+"\" -ConfigBase64 "+encoded){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=cfg.Root};
          child=Process.Start(info);if(child==null)throw new IOException("COLLECTOR_START_FAILED");
          var record=new Launch{Process=child,StopEvent=stop,Pins=pins,Fingerprint=fingerprint,CreatedAt=DateTime.UtcNow};launches.Add(nonce,record);return new{protocolVersion=1,ok=true,launched=true,pid=child.Id};
        } catch{if(child==null){Guard.Dispose(pins);if(stop!=null)stop.Dispose();}else{try{stop.Set();}catch{};}throw;}
      }
    }
    public void Dispose(){running=false;try{if(waiting!=null)waiting.Dispose();}catch{};if(worker!=null)worker.Join(6000);lock(gate){foreach(var l in launches.Values)try{if(l.StopEvent!=null)l.StopEvent.Set();}catch{};DateTime end=DateTime.UtcNow.AddSeconds(15);foreach(var l in launches.Values)try{if(l.Process!=null&&!l.Process.HasExited){int remain=(int)(end-DateTime.UtcNow).TotalMilliseconds;if(remain>0)l.Process.WaitForExit(remain);}}catch{};foreach(var l in launches.Values)l.Dispose();launches.Clear();}Guard.Dispose(cfg.Pins);started.Dispose();}
  }
  sealed class ProtectionService : ServiceBase {
    readonly string configuration;Broker broker;
    public ProtectionService(string path){configuration=path;CanStop=true;CanShutdown=true;AutoLog=false;}
    protected override void OnStart(string[] args){var c=Configuration.Load(configuration,false);broker=new Broker(c,false);broker.Start();}
    protected override void OnStop(){if(broker!=null){RequestAdditionalTime(25000);broker.Dispose();broker=null;}}
    protected override void OnShutdown(){OnStop();}
  }
  public static class Program {
    public static int Main(string[] args){try{
#if TEST_HOST
      if(args.Length==2&&args[0]=="--fixture"){using(var b=new Broker(Configuration.Load(args[1],true),true)){b.Start();Console.WriteLine("FIXTURE_READY "+Process.GetCurrentProcess().Id);Console.Out.Flush();Console.ReadLine();}return 0;}
#endif
      if(args.Length!=1)return 2;var c=Configuration.Load(args[0],false);string name=c.ServiceName;Guard.Dispose(c.Pins);using(var service=new ProtectionService(args[0])){service.ServiceName=name;ServiceBase.Run(service);}return 0;
    }catch{return 1;}}
  }
}
