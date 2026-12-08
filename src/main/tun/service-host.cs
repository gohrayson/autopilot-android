// Closed privileged TUN capture broker. Provider configurations remain outside
// this service. Its only outbound is a verified owned loopback SOCKS5 endpoint.
using System;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Linq;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Threading;

namespace Autopilot.Tun {
  public sealed class TunConfiguration : IDisposable {
    public const int Protocol=1;
    public const string Version="1.0.0",NativeSha="b5c5fe6acefc43e5fdd057ad7a3640e746c638ea0f659ca014b4c9996067ebbf";
    public const long NativeSize=60469248;
    public string Root,UserSid,UserDataRoot,ServiceName,PipeName,AppPath,AsarPath,ClientPath,NativePath,GeoPath,GeoHash,ManifestSha256;
    public string ServiceHash,ClientHash,AppHash,AsarHash,AppIdentity,AsarIdentity,ClientIdentity;
    public byte[] ContractBytes,ProductBytes;
    public readonly List<IDisposable> Pins=new List<IDisposable>();
    public static string InstallRoot {get{return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Autopilot");}}
    public static string InstalledAssetRoot {get{return Path.Combine(InstallRoot,"resources","tun");}}
    public static TunConfiguration Load(string filename) {
      var c=new TunConfiguration();try{
        filename=WinGuard.Full(filename);c.Root=Path.GetDirectoryName(filename);c.Pins.AddRange(WinGuard.Ancestors(c.Root));c.Pins.Add(WinGuard.Pin(filename,false,null));WinGuard.AdminOnly(c.Root,true);WinGuard.AdminOnly(filename,false);
        if(new FileInfo(filename).Length>16384)throw new IOException("CONFIG_SIZE");var d=SafeJson.Decode(File.ReadAllText(filename));
        PolicyGuard.Exact(d,new[]{"protocolVersion","serviceVersion","serviceName","pipeName","userSid","userDataRoot","serviceHash","clientHash","nativeHash","nativeSize","geoipHash","contractHash","productContractHash","appExeHash","appAsarHash","appExeIdentity","appAsarIdentity","clientIdentity","manifestSha256"});
        if(PolicyGuard.Number(d,"protocolVersion")!=Protocol||PolicyGuard.Text(d,"serviceVersion",16)!=Version||PolicyGuard.Text(d,"nativeHash",64)!=NativeSha||Convert.ToInt64(d["nativeSize"])!=NativeSize)throw new IOException("CONFIG_VERSION_OR_NATIVE_PIN");
        c.UserSid=PolicyGuard.Text(d,"userSid",184);var sid=new SecurityIdentifier(c.UserSid);if(sid.IsWellKnown(WellKnownSidType.LocalSystemSid)||sid.IsWellKnown(WellKnownSidType.AnonymousSid))throw new IOException("CONFIG_SID");
        c.ServiceName="AutopilotTun_"+WinGuard.SidHash(c.UserSid);c.PipeName=c.ServiceName;
        if(PolicyGuard.Text(d,"serviceName",80)!=c.ServiceName||PolicyGuard.Text(d,"pipeName",80)!=c.PipeName||!WinGuard.SamePath(c.Root,Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"Autopilot","TunService",WinGuard.SidHash(c.UserSid))))throw new IOException("CONFIG_ROOT_OR_NAME");
        c.UserDataRoot=WinGuard.Full(PolicyGuard.Text(d,"userDataRoot",2048));
        c.AppPath=Path.Combine(InstallRoot,"Autopilot.exe");c.AsarPath=Path.Combine(InstallRoot,"resources","app.asar");c.ClientPath=Path.Combine(InstalledAssetRoot,"AutopilotTunClient.exe");
        c.ServiceHash=Digest(d,"serviceHash");c.ClientHash=Digest(d,"clientHash");c.AppHash=Digest(d,"appExeHash");c.AsarHash=Digest(d,"appAsarHash");c.ManifestSha256=Digest(d,"manifestSha256");
        c.AppIdentity=FileIdentity(d,"appExeIdentity");c.AsarIdentity=FileIdentity(d,"appAsarIdentity");c.ClientIdentity=FileIdentity(d,"clientIdentity");
        c.NativePath=Path.Combine(c.Root,"mihomo.exe");c.GeoPath=Path.Combine(c.Root,"geoip.metadb");c.GeoHash=Digest(d,"geoipHash");
        foreach(var entry in new[]{new[]{"AutopilotTunService.exe",c.ServiceHash},new[]{"mihomo.exe",NativeSha},new[]{"geoip.metadb",c.GeoHash},new[]{"windows-tun-contract.json",Digest(d,"contractHash")},new[]{"product-contract.json",Digest(d,"productContractHash")},new[]{"service-manifest.json",c.ManifestSha256}}){string file=Path.Combine(c.Root,entry[0]);c.Pins.Add(WinGuard.Pin(file,false,null));WinGuard.AdminOnly(file,false);if(WinGuard.Hash(file)!=entry[1])throw new IOException("PROTECTED_PAYLOAD_HASH");}
        if(!WinGuard.SamePath(Process.GetCurrentProcess().MainModule.FileName,Path.Combine(c.Root,"AutopilotTunService.exe"))||new FileInfo(c.NativePath).Length!=NativeSize)throw new IOException("SERVICE_IMAGE_OR_NATIVE_SIZE");
        c.ContractBytes=File.ReadAllBytes(Path.Combine(c.Root,"windows-tun-contract.json"));c.ProductBytes=File.ReadAllBytes(Path.Combine(c.Root,"product-contract.json"));ValidateRpcContract(c.ContractBytes);
        WinGuard.MakeAdminDirectory(Path.Combine(c.Root,"runtime"));return c;
      }catch{c.Dispose();throw;}
    }
    static string Digest(Dictionary<string,object> d,string key){string value=PolicyGuard.Text(d,key,64);if(!System.Text.RegularExpressions.Regex.IsMatch(value,"^[a-f0-9]{64}$"))throw new IOException("CONFIG_HASH");return value;}
    static string FileIdentity(Dictionary<string,object> d,string key){string value=PolicyGuard.Text(d,key,100);if(!System.Text.RegularExpressions.Regex.IsMatch(value,"^[0-9]+:[0-9]+:[0-9]+$"))throw new IOException("CONFIG_FILE_IDENTITY");return value;}
    public static void ValidateRpcContract(byte[] bytes){var root=SafeJson.Decode(Encoding.UTF8.GetString(bytes));object o;if(!root.TryGetValue("rpc",out o))throw new IOException("RPC_CONTRACT_MISSING");var rpc=o as Dictionary<string,object>;if(rpc==null)throw new IOException("RPC_CONTRACT_INVALID");
      if(PolicyGuard.Number(rpc,"protocolVersion")!=Protocol||PolicyGuard.Text(rpc,"serviceVersion",16)!=Version||PolicyGuard.Number(rpc,"maxRequestBytes")!=524288||PolicyGuard.Number(rpc,"maxResponseBytes")!=16384)throw new IOException("RPC_CONTRACT_VERSION");
      foreach(var pair in new[]{new[]{"actions","status","start","update","stop","inspect"},new[]{"clientActions","identity","query","request","prepare","backend","underlay"},new[]{"phases","stopped","starting","running","paused","error","cleanup-pending"}}){object value;if(!rpc.TryGetValue(pair[0],out value)||!(value is object[])||!((object[])value).Cast<object>().Select(v=>v as string).SequenceEqual(pair.Skip(1)))throw new IOException("RPC_IMPLEMENTATION_CATALOG_MISMATCH");}
    }
    public void Dispose(){WinGuard.Dispose(Pins);Pins.Clear();}
  }
  public static class TunFrames {
    static void ReadExact(Stream stream,byte[] bytes,DateTime deadline){int at=0;while(at<bytes.Length){int remaining=(int)Math.Ceiling((deadline-DateTime.UtcNow).TotalMilliseconds);if(remaining<=0)throw new IOException("PIPE_TIMEOUT");var pending=stream.BeginRead(bytes,at,bytes.Length-at,null,null);if(!pending.AsyncWaitHandle.WaitOne(remaining))throw new IOException("PIPE_TIMEOUT");int n=stream.EndRead(pending);pending.AsyncWaitHandle.Close();if(n==0)throw new IOException("PIPE_EOF");at+=n;}}
    public static string Read(Stream stream,int maximum,int timeoutMs=8000){if(timeoutMs<1||timeoutMs>45000)throw new IOException("PIPE_TIMEOUT_BOUND");var end=DateTime.UtcNow.AddMilliseconds(timeoutMs);var length=new byte[4];ReadExact(stream,length,end);int count=BitConverter.ToInt32(length,0);if(count<1||count>maximum)throw new IOException("PIPE_FRAME_SIZE");var bytes=new byte[count];ReadExact(stream,bytes,end);return new UTF8Encoding(false,true).GetString(bytes);}
    public static void Write(Stream stream,object value,int maximum){var bytes=SafeJson.Encode(value,maximum);var frame=new byte[bytes.Length+4];Buffer.BlockCopy(BitConverter.GetBytes(bytes.Length),0,frame,0,4);Buffer.BlockCopy(bytes,0,frame,4,bytes.Length);var pending=stream.BeginWrite(frame,0,frame.Length,null,null);if(!pending.AsyncWaitHandle.WaitOne(8000))throw new IOException("PIPE_TIMEOUT");stream.EndWrite(pending);pending.AsyncWaitHandle.Close();stream.Flush();}
  }
  sealed class AuthorizedRequest : IDisposable {
    public ProcessPin Parent,Client,Backend;public readonly List<IDisposable> Pins=new List<IDisposable>();
    public void Dispose(){if(Parent!=null)Parent.Dispose();if(Client!=null)Client.Dispose();if(Backend!=null)Backend.Dispose();WinGuard.Dispose(Pins);}
  }
  sealed class ApprovedAppSession : IDisposable {public ProcessPin Parent;public readonly List<IDisposable> Pins=new List<IDisposable>();public void Dispose(){if(Parent!=null)Parent.Dispose();WinGuard.Dispose(Pins);}}
  sealed class CaptureLease : IDisposable {
    public string Id,Device,Directory,Secret,ProfilePath,OwnedGuid,PolicyFingerprint;public int ControlPort,BackendPort,BackendPid;public long BackendTicks;public bool PolicyConnectionsPending,PolicyConnectionsClosed;
    public int[] OwnedIndices=new int[0];public ulong[] OwnedLuids=new ulong[0];public ProcessPin Parent,Backend,Capture;public CaptureChild Child;public Dictionary<string,object> Policy,Baseline,ReadinessEvidence;public readonly List<IDisposable> Pins=new List<IDisposable>();
    public void Dispose(){if(Parent!=null)Parent.Dispose();if(Backend!=null)Backend.Dispose();if(Child!=null){Child.Dispose();Child=null;Capture=null;}else if(Capture!=null)Capture.Dispose();WinGuard.Dispose(Pins);}
  }
  // This is a message-free formatter, not a new privileged query surface. The
  // fixed private file is overwritten in place and never contains config,
  // controller paths/secrets, exception messages, stacks or arbitrary labels.
  public static class TunFailureDiagnostic {
    static readonly string[] Stages={"capture-authorize","capture-baseline","capture-identity","capture-policy","capture-directory","capture-profile","capture-geo","capture-authority","capture-journal","capture-spawn","capture-ready","capture-enable","capture-watch","capture-commit"};
    public static bool IsValidStage(string stage){return Stages.Contains(stage,StringComparer.Ordinal);}
    public static Dictionary<string,object> Build(string stage,Exception error,long recordedAtMs,int? captureExitCode){
      if(!IsValidStage(stage)||error==null||recordedAtMs<1||recordedAtMs>9007199254740991L)throw new IOException("FAILURE_DIAGNOSTIC_INPUT");
      var frames=new List<object>();string code="TUN_SERVICE_OPERATION_FAILED";int depth=0;
      for(;error!=null&&depth<6;depth++,error=error.InnerException){
        string type=error.GetType().FullName;if(type==null||!System.Text.RegularExpressions.Regex.IsMatch(type,"^[A-Za-z][A-Za-z0-9_.+`]{0,159}$"))type="System.Exception";
        var frame=new Dictionary<string,object>{{"depth",depth},{"type",type},{"hResult",error.HResult},{"hResultHex","0x"+unchecked((uint)error.HResult).ToString("x8",CultureInfo.InvariantCulture)}};
        if(System.Text.RegularExpressions.Regex.IsMatch(error.Message??"","^[A-Z][A-Z0-9_]{1,70}$")){code=error.Message;frame["code"]=code;}
        var native=error as System.ComponentModel.Win32Exception;if(native!=null)frame["nativeErrorCode"]=native.NativeErrorCode;
        var socket=error as SocketException;if(socket!=null)frame["socketErrorCode"]=socket.SocketErrorCode.ToString();
        var web=error as WebException;if(web!=null){frame["webStatus"]=web.Status.ToString();var response=web.Response as HttpWebResponse;if(response!=null)frame["httpStatusCode"]=(int)response.StatusCode;}
        frames.Add(frame);
      }
      var result=new Dictionary<string,object>{{"schemaVersion",1},{"stage",stage},{"code",code},{"recordedAtMs",recordedAtMs},{"exceptionChain",frames.ToArray()},{"innerDepthLimitReached",error!=null},{"messagesIncluded",false}};
      if(captureExitCode.HasValue)result["captureExitCode"]=captureExitCode.Value;
      // Enforce the persisted bound with the same strict serializer used by the
      // broker, without exposing diagnostics through the caller's RPC response.
      SafeJson.Encode(result,16384);return result;
    }
  }
  public sealed class TunBroker : IDisposable {
    readonly TunConfiguration cfg;readonly object gate=new object();readonly ManualResetEvent started=new ManualResetEvent(false);readonly HashSet<string> finished=new HashSet<string>(StringComparer.Ordinal);
    Thread pipeThread,monitorThread;NamedPipeServerStream waiting;volatile bool running=true;Exception startError;CaptureLease lease;ApprovedAppSession approvedApp;string phase="stopped",cleanupOutcome="none";bool cleanupPending=false,restorationVerified=false;string failureCode=null;
    string Journal {get{return Path.Combine(cfg.Root,"lease.json");}}
    // Only one capture may exist and fresh starts require observed cleanup.
    // Session identities stay unique; the protected data/cache slot is reused.
    string CaptureRuntimeDirectory {get{return Path.Combine(cfg.Root,"runtime","capture");}}
    void RememberCaptureFailure(string stage,Exception error,CaptureLease value){try{
      int? exitCode=null;try{if(value!=null&&value.Capture!=null&&!value.Capture.Alive)exitCode=value.Capture.Process.ExitCode;}catch{}
      string file=Path.Combine(cfg.Root,"runtime","failure.json");var diagnostic=TunFailureDiagnostic.Build(stage,error,NowMs(),exitCode);if(value!=null&&value.ReadinessEvidence!=null)diagnostic["readiness"]=value.ReadinessEvidence;WinGuard.WriteAdmin(file,SafeJson.Encode(diagnostic,16384),File.Exists(file));
    }catch{/* A diagnostic write must not replace the original failure/cleanup. */}}
    public TunBroker(TunConfiguration configuration){cfg=configuration;}
    public void Start(){WinGuard.BindBrokerLifetime();lock(gate){Recover();}pipeThread=new Thread(PipeLoop){IsBackground=true};monitorThread=new Thread(Monitor){IsBackground=true};pipeThread.Start();monitorThread.Start();if(!started.WaitOne(4000)||startError!=null)throw new IOException("PIPE_START_FAILED");}
    NamedPipeServerStream NewPipe(){var security=new PipeSecurity();security.SetOwner(new SecurityIdentifier(WinGuard.SystemSid));security.SetAccessRuleProtection(true,false);security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier("S-1-5-2"),PipeAccessRights.FullControl,AccessControlType.Deny));foreach(string sid in new[]{WinGuard.SystemSid,WinGuard.Admins})security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(sid),PipeAccessRights.FullControl,AccessControlType.Allow));security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(cfg.UserSid),PipeAccessRights.ReadWrite,AccessControlType.Allow));return new NamedPipeServerStream(cfg.PipeName,PipeDirection.InOut,1,PipeTransmissionMode.Byte,PipeOptions.Asynchronous,524292,16388,security);}
    void PipeLoop(){while(running){try{using(var pipe=NewPipe()){waiting=pipe;var connect=pipe.BeginWaitForConnection(null,null);started.Set();while(running&&!connect.AsyncWaitHandle.WaitOne(200)){}if(!running){connect.AsyncWaitHandle.Close();break;}pipe.EndWaitForConnection(connect);connect.AsyncWaitHandle.Close();uint clientPid;if(!WinGuard.GetNamedPipeClientProcessId(pipe.SafePipeHandle,out clientPid)||clientPid<1||clientPid>Int32.MaxValue)throw new IOException("CLIENT_IDENTITY");object response;try{response=Handle((int)clientPid,SafeJson.Decode(TunFrames.Read(pipe,524288),524288));}catch(Exception error){response=new{protocolVersion=1,ok=false,code=Code(error)};}TunFrames.Write(pipe,response,16384);}}catch(Exception error){if(!started.WaitOne(0)){startError=error;running=false;started.Set();}else if(running)Thread.Sleep(100);}finally{waiting=null;}}}
    static string Code(Exception error){return System.Text.RegularExpressions.Regex.IsMatch(error.Message??"","^[A-Z][A-Z0-9_]{1,70}$")?error.Message:"TUN_SERVICE_OPERATION_FAILED";}
    void ApproveApp(ProcessPin parent){
      if(approvedApp!=null&&!approvedApp.Parent.Alive){approvedApp.Dispose();approvedApp=null;}
      if(approvedApp!=null){if(approvedApp.Parent.Pid!=parent.Pid||approvedApp.Parent.Ticks!=parent.Ticks)throw new IOException("APP_SESSION_ALREADY_BOUND");return;}
      var approved=new ApprovedAppSession();try{approved.Parent=WinGuard.Process(parent.Pid);approved.Pins.AddRange(WinGuard.Ancestors(TunConfiguration.InstallRoot));
        foreach(var entry in new[]{new[]{cfg.AppPath,cfg.AppIdentity,cfg.AppHash},new[]{cfg.AsarPath,cfg.AsarIdentity,cfg.AsarHash}}){approved.Pins.Add(WinGuard.Pin(entry[0],false,entry[1]));WinGuard.TrustedInstalled(entry[0],false);if(WinGuard.Hash(entry[0])!=entry[2])throw new IOException("APP_PAYLOAD_CHANGED");}
        WinGuard.MatchProcess(approved.Parent,parent.Pid,parent.Ticks.ToString(CultureInfo.InvariantCulture),cfg.AppPath,cfg.UserSid);approvedApp=approved;
      }catch{approved.Dispose();throw;}
    }
    AuthorizedRequest Authorize(int clientPid,Dictionary<string,object> config,bool backend){
      var result=new AuthorizedRequest();try{
        int parentPid=PolicyGuard.Number(config,"parentPid");string ticks=PolicyGuard.Text(config,"parentTicks",20);
        result.Client=WinGuard.Process(clientPid);if(result.Client.Sid!=cfg.UserSid||!WinGuard.SamePath(result.Client.Image,cfg.ClientPath)||WinGuard.ParentPid(result.Client.Process)!=parentPid)throw new IOException("CLIENT_PARENT_IDENTITY");
        result.Pins.Add(WinGuard.Pin(cfg.ClientPath,false,cfg.ClientIdentity));WinGuard.TrustedInstalled(cfg.ClientPath,false);if(WinGuard.Hash(cfg.ClientPath)!=cfg.ClientHash)throw new IOException("CLIENT_PAYLOAD_CHANGED");
        result.Parent=WinGuard.Process(parentPid);WinGuard.MatchProcess(result.Parent,parentPid,ticks,cfg.AppPath,cfg.UserSid);
        ApproveApp(result.Parent);
        if(backend){int pid=PolicyGuard.Number(config,"backendPid"),port=PolicyGuard.Number(config,"backendPort");if(port<1024||port>65535)throw new IOException("BACKEND_PORT");string image=Path.Combine(cfg.UserDataRoot,"runtime","mihomo",TunConfiguration.NativeSha,"mihomo.exe");
          result.Pins.AddRange(WinGuard.Ancestors(Path.GetDirectoryName(image)));result.Pins.Add(WinGuard.Pin(image,false,null));if(new FileInfo(image).Length!=TunConfiguration.NativeSize||WinGuard.Hash(image)!=TunConfiguration.NativeSha)throw new IOException("BACKEND_NATIVE_HASH");result.Backend=WinGuard.Process(pid);WinGuard.MatchProcess(result.Backend,pid,PolicyGuard.Text(config,"backendTicks",20),image,cfg.UserSid);if(WinGuard.ParentPid(result.Backend.Process)!=parentPid)throw new IOException("BACKEND_PARENT_IDENTITY");WinGuard.LoopbackOwner(port,pid);
        }return result;
      }catch{result.Dispose();throw;}
    }
    object Handle(int clientPid,Dictionary<string,object> request){
      bool has=request.ContainsKey("config");PolicyGuard.Exact(request,has?new[]{"protocolVersion","requestId","action","config"}:new[]{"protocolVersion","requestId","action"});if(PolicyGuard.Number(request,"protocolVersion")!=1||!System.Text.RegularExpressions.Regex.IsMatch(PolicyGuard.Text(request,"requestId",24),"^[a-f0-9]{24}$"))throw new IOException("REQUEST_PROTOCOL");string action=PolicyGuard.Text(request,"action",16);
      lock(gate){
        if(action=="status"&&!has){using(var client=WinGuard.Process(clientPid)){int parentId=WinGuard.ParentPid(client.Process);using(var parent=WinGuard.Process(parentId))using(var authorized=Authorize(clientPid,new Dictionary<string,object>{{"parentPid",parentId},{"parentTicks",parent.Ticks.ToString(CultureInfo.InvariantCulture)}},false)){Refresh();return Status();}}}
        if(!has)throw new IOException("REQUEST_FIELDS");var input=request["config"] as Dictionary<string,object>;if(input==null)throw new IOException("REQUEST_CONFIG");
        if(action=="stop"){PolicyGuard.Exact(input,new[]{"sessionId","parentPid","parentTicks"});using(var authorized=Authorize(clientPid,input,false)){string id=Session(input);if(lease!=null){if(lease.Id!=id||lease.Parent.Pid!=authorized.Parent.Pid||lease.Parent.Ticks!=authorized.Parent.Ticks)throw new IOException("SESSION_OWNER");StopCapture("requested");}else if(cleanupPending)throw new IOException("CLEANUP_PENDING");else{phase="stopped";failureCode=null;}return Status();}}
        if(action=="inspect"){PolicyGuard.Exact(input,new[]{"sessionId","parentPid","parentTicks","domain","sourcePort"});using(var authorized=Authorize(clientPid,input,false)){
          if(lease==null||lease.Id!=Session(input)||lease.Parent==null||lease.Parent.Pid!=authorized.Parent.Pid||lease.Parent.Ticks!=authorized.Parent.Ticks)throw new IOException("SESSION_OWNER");
          string domain=InspectDomain(lease.Policy,PolicyGuard.Text(input,"domain",253));int sourcePort=PolicyGuard.Number(input,"sourcePort");if(sourcePort<1024||sourcePort>65535)throw new IOException("INSPECT_SOURCE_PORT");
          string actual=InspectRoute(Api(lease,"GET","/connections",null,false),domain,sourcePort);return new{protocolVersion=1,ok=true,domain=domain,actual=actual,checkedAtMs=NowMs()};
        }}
        if(action!="start"&&action!="update")throw new IOException("UNSUPPORTED_ACTION");PolicyGuard.Exact(input,new[]{"sessionId","parentPid","parentTicks","backendPid","backendTicks","backendPort","policy"});var policy=input["policy"] as Dictionary<string,object>;if(policy==null)throw new IOException("POLICY_OBJECT");
        AuthorizedRequest captureAuthorized;try{captureAuthorized=Authorize(clientPid,input,true);}catch(Exception error){RememberCaptureFailure("capture-authorize",error,null);throw;}
        using(var authorized=captureAuthorized){
          string id=Session(input);if(cleanupPending)throw new IOException("CLEANUP_PENDING");if(lease==null){if(action!="start"||finished.Contains(id))throw new IOException("SESSION_NOT_STARTABLE");StartCapture(id,input,policy,authorized);}else{
            if(lease.Id!=id||lease.Parent.Pid!=authorized.Parent.Pid||lease.Parent.Ticks!=authorized.Parent.Ticks)throw new IOException("SESSION_OWNER");UpdateCapture(input,policy,authorized);
          }Refresh();return Status();
        }
      }
    }
    static string Session(Dictionary<string,object> input){string id=PolicyGuard.Text(input,"sessionId",32);if(!System.Text.RegularExpressions.Regex.IsMatch(id,"^[a-f0-9]{32}$"))throw new IOException("SESSION_ID");return id;}
    static long NowMs(){return (long)(DateTime.UtcNow-new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalMilliseconds;}
    // Validate with the closed compiler first. Sets within each routing tier
    // have the same target, so their ordering/case/duplicates are immaterial.
    public static string NormalizePolicy(Dictionary<string,object> policy,TrustedProfileContext context){Profile.Build(policy,context);var normalized=new object[]{policy["globalMode"],policy["splitMode"],NormalizedSet(policy,"bypassApps"),NormalizedSet(policy,"onlyApps"),NormalizedSet(policy,"directDomains"),NormalizedSet(policy,"proxyDomains")};return Encoding.UTF8.GetString(SafeJson.Encode(normalized,524288));}
    static string[] NormalizedSet(Dictionary<string,object> policy,string field){return ((object[])policy[field]).Cast<string>().Select(v=>v.ToLowerInvariant()).Distinct(StringComparer.Ordinal).OrderBy(v=>v,StringComparer.Ordinal).ToArray();}
    public static string InspectDomain(Dictionary<string,object> policy,string domain){if(domain==null||domain.Length>253)throw new IOException("INSPECT_DOMAIN");domain=domain.Trim().TrimEnd('.').ToLowerInvariant();if(policy==null||!new[]{"directDomains","proxyDomains"}.Any(field=>policy.ContainsKey(field)&&policy[field] is object[]&&((object[])policy[field]).Any(v=>Object.Equals(v,domain))))throw new IOException("INSPECT_DOMAIN_NOT_CONFIGURED");return domain;}
    public static string InspectRoute(Dictionary<string,object> snapshot,string domain,int sourcePort){object rows;if(sourcePort<1024||sourcePort>65535||!snapshot.TryGetValue("connections",out rows)||!(rows is object[]))throw new IOException("INSPECT_CONNECTIONS_SCHEMA");string found=null;foreach(var row in (object[])rows){var connection=row as Dictionary<string,object>;object raw;if(connection==null||!connection.TryGetValue("metadata",out raw))continue;var metadata=raw as Dictionary<string,object>;object host,network,port;if(metadata==null||!metadata.TryGetValue("host",out host)||!(host is string)||!String.Equals(((string)host).TrimEnd('.'),domain,StringComparison.OrdinalIgnoreCase)||!metadata.TryGetValue("network",out network)||!String.Equals(network as string,"tcp",StringComparison.OrdinalIgnoreCase)||!metadata.TryGetValue("sourcePort",out port))continue;int numericPort;if(!Int32.TryParse(Convert.ToString(port,CultureInfo.InvariantCulture),NumberStyles.None,CultureInfo.InvariantCulture,out numericPort)||numericPort!=sourcePort)continue;if(!connection.TryGetValue("chains",out raw)||!(raw is object[]))throw new IOException("INSPECT_ROUTE_UNKNOWN");var chains=(object[])raw;bool direct=chains.Any(v=>Object.Equals(v,"DIRECT")),vpn=chains.Any(v=>Object.Equals(v,Profile.BackendName));if(direct==vpn)throw new IOException("INSPECT_ROUTE_UNKNOWN");string actual=direct?"DIRECT":"VPN";if(found!=null&&found!=actual)throw new IOException("INSPECT_ROUTE_AMBIGUOUS");found=actual;}if(found==null)throw new IOException("INSPECT_FLOW_NOT_FOUND");return found;}
    TrustedProfileContext Context(CaptureLease value){return new TrustedProfileContext{ContractBytes=cfg.ContractBytes,ProductContractBytes=cfg.ProductBytes,DeviceName=value.Device,ControllerPort=value.ControlPort,ControllerSecret=value.Secret,BackendPort=value.BackendPort,BackendImagePath=Path.Combine(cfg.UserDataRoot,"runtime","mihomo",TunConfiguration.NativeSha,"mihomo.exe"),GeoAvailable=true};}
    static int FreePort(){var listener=new TcpListener(IPAddress.Loopback,0);listener.Start();try{int port=((IPEndPoint)listener.LocalEndpoint).Port;if(port<1024)throw new IOException("CONTROL_PORT_INVALID");return port;}finally{listener.Stop();}}
    void WriteProfile(CaptureLease value,Dictionary<string,object> policy){string json=Profile.BuildJson(policy,Context(value));WinGuard.WriteAdmin(value.ProfilePath,Encoding.UTF8.GetBytes(json),File.Exists(value.ProfilePath));}
    void EnsureRuntimeGeo(CaptureLease value){string file=Path.Combine(value.Directory,"geoip.metadb");bool exists=File.Exists(file);if(exists){using(var pin=WinGuard.Pin(file,false,null)){WinGuard.AdminOnly(file,false);if(WinGuard.Hash(file)==cfg.GeoHash)return;}}WinGuard.WriteAdmin(file,File.ReadAllBytes(cfg.GeoPath),exists);}
    void StartCapture(string id,Dictionary<string,object> input,Dictionary<string,object> policy,AuthorizedRequest authorized){
      CaptureLease value=null;string stage="capture-baseline";try{
        var baseline=WinGuard.ObserveNetwork();stage="capture-identity";string device="AP-TUN-"+WinGuard.RandomHex(6);if(baseline.Adapters.Any(a=>a.Name==device))throw new IOException("CAPTURE_DEVICE_COLLISION");
        value=new CaptureLease{Id=id,Device=device,Directory=CaptureRuntimeDirectory,Secret=WinGuard.RandomHex(32),ControlPort=FreePort(),BackendPort=PolicyGuard.Number(input,"backendPort"),BackendPid=authorized.Backend.Pid,BackendTicks=authorized.Backend.Ticks,Policy=policy,Baseline=SafeJson.Decode(Encoding.UTF8.GetString(SafeJson.Encode(baseline.Baseline(),524288)),524288)};
        stage="capture-policy";value.PolicyFingerprint=NormalizePolicy(policy,Context(value));
        stage="capture-directory";WinGuard.MakeAdminDirectory(value.Directory);value.ProfilePath=Path.Combine(value.Directory,"profile.json");
        lease=value;phase="starting";failureCode=null;restorationVerified=false;cleanupOutcome="none";
        stage="capture-profile";WriteProfile(value,policy);stage="capture-geo";EnsureRuntimeGeo(value);
        stage="capture-authority";value.Parent=authorized.Parent;authorized.Parent=null;value.Backend=authorized.Backend;authorized.Backend=null;
        foreach(var pin in authorized.Pins)value.Pins.Add(pin);authorized.Pins.Clear();
        stage="capture-journal";SaveLease();stage="capture-spawn";value.Child=WinGuard.StartCapture(cfg.NativePath,value.Directory,value.ProfilePath,delegate(ProcessPin child){value.Capture=child;SaveLease();});
        stage="capture-ready";Exception lastReadyError=null;DateTime end=DateTime.UtcNow.AddSeconds(30);bool ready=false;while(DateTime.UtcNow<end&&value.Capture.Alive){if(value.Parent==null||!value.Parent.Alive)throw new IOException("PARENT_EXITED_DURING_START");if(value.Backend==null||!value.Backend.Alive)throw new IOException("BACKEND_EXITED_DURING_START");try{Ready(value);ready=true;break;}catch(Exception error){lastReadyError=error;Thread.Sleep(200);}}
        if(!ready)throw new IOException("CAPTURE_NOT_READY",lastReadyError);if(value.Parent==null||!value.Parent.Alive)throw new IOException("PARENT_EXITED_DURING_START");if(value.Backend==null||!value.Backend.Alive)throw new IOException("BACKEND_EXITED_DURING_START");stage="capture-enable";EnableBackend(value);stage="capture-watch";WatchBackend(value,value.Backend);phase="running";stage="capture-commit";SaveLease();
      }catch(Exception error){RememberCaptureFailure(stage,error,value);if(value!=null&&lease==value){failureCode=Code(error);StopCapture("start-failed");if(!cleanupPending)phase="error";}throw;}
    }
    void UpdateCapture(Dictionary<string,object> input,Dictionary<string,object> policy,AuthorizedRequest authorized){
      if(lease.Capture==null||!lease.Capture.Alive)throw new IOException("CAPTURE_EXITED");string nextPolicy=NormalizePolicy(policy,Context(lease));bool policyChanged=!String.Equals(lease.PolicyFingerprint,nextPolicy,StringComparison.Ordinal);var previousPort=lease.BackendPort;var previousPolicy=lease.Policy;var oldBackend=lease.Backend;bool committed=false;lease.PolicyConnectionsClosed=false;
      PauseBackend(lease,"BACKEND_UPDATE_PENDING");lease.BackendPort=PolicyGuard.Number(input,"backendPort");
      try{WriteProfile(lease,policy);Api(lease,"PUT","/configs?force=true",new Dictionary<string,object>{{"path",lease.ProfilePath}},true);
        lease.Backend=authorized.Backend;authorized.Backend=null;lease.BackendPid=lease.Backend.Pid;lease.BackendTicks=lease.Backend.Ticks;lease.Policy=policy;lease.PolicyFingerprint=nextPolicy;lease.PolicyConnectionsPending=lease.PolicyConnectionsPending||policyChanged;committed=true;if(oldBackend!=null)oldBackend.Dispose();SaveLease();Ready(lease);EnableBackend(lease);WatchBackend(lease,lease.Backend);
        if(lease.PolicyConnectionsPending){Api(lease,"DELETE","/connections",null,true);lease.PolicyConnectionsPending=false;lease.PolicyConnectionsClosed=true;}
        phase="running";failureCode=null;SaveLease();
      }catch{if(!committed){lease.BackendPort=previousPort;lease.Policy=previousPolicy;}try{PauseBackend(lease,"CAPTURE_UPDATE_UNVERIFIED");}catch{phase="error";failureCode="CAPTURE_UPDATE_UNVERIFIED";}throw;}
    }
    void SetBackendSelection(CaptureLease value,string selection){Api(value,"PUT","/proxies/AP-BACKEND",new Dictionary<string,object>{{"name",selection}},true);var selected=Api(value,"GET","/proxies/AP-BACKEND",null,false);object current;if(!selected.TryGetValue("now",out current)||!Object.Equals(current,selection))throw new IOException("BACKEND_SELECTION_UNVERIFIED");}
    bool BackendSelected(CaptureLease value){var selected=Api(value,"GET","/proxies/AP-BACKEND",null,false);object current;return selected.TryGetValue("now",out current)&&Object.Equals(current,"AP-BACKEND-SOCKET");}
    void EnableBackend(CaptureLease value){if(value.Backend==null||!value.Backend.Alive)throw new IOException("BACKEND_UNAVAILABLE");WinGuard.LoopbackOwner(value.BackendPort,value.BackendPid);SetBackendSelection(value,"AP-BACKEND-SOCKET");if(!value.Backend.Alive){SetBackendSelection(value,"REJECT");throw new IOException("BACKEND_EXITED_DURING_ENABLE");}WinGuard.LoopbackOwner(value.BackendPort,value.BackendPid);}
    void PauseBackend(CaptureLease value,string code){SetBackendSelection(value,"REJECT");phase="paused";failureCode=code;}
    void WatchBackend(CaptureLease value,ProcessPin backend){backend.Process.EnableRaisingEvents=true;backend.Process.Exited+=delegate{lock(gate){if(lease!=value||value.Backend!=backend)return;try{PauseBackend(value,"BACKEND_UNAVAILABLE");}catch(Exception error){phase="error";failureCode=Code(error);}}};if(!backend.Alive)PauseBackend(value,"BACKEND_UNAVAILABLE");}
    Dictionary<string,object> Api(CaptureLease value,string method,string path,object body,bool emptyAllowed){
      if(value.Capture==null||!value.Capture.Alive)throw new IOException("CAPTURE_EXITED");WinGuard.LoopbackOwner(value.ControlPort,value.Capture.Pid);
      var request=(HttpWebRequest)WebRequest.Create("http://127.0.0.1:"+value.ControlPort+path);request.Method=method;request.Proxy=null;request.Timeout=3000;request.ReadWriteTimeout=3000;request.AllowAutoRedirect=false;request.KeepAlive=false;request.Headers[HttpRequestHeader.Authorization]="Bearer "+value.Secret;
      if(body!=null){var bytes=SafeJson.Encode(body,524288);request.ContentType="application/json";request.ContentLength=bytes.Length;using(var output=request.GetRequestStream())output.Write(bytes,0,bytes.Length);}
      using(var response=(HttpWebResponse)request.GetResponse()){if((int)response.StatusCode<200||(int)response.StatusCode>=300)throw new IOException("CAPTURE_CONTROL_STATUS");using(var stream=response.GetResponseStream())using(var memory=new MemoryStream()){var buffer=new byte[8192];int count;while((count=stream.Read(buffer,0,buffer.Length))>0){if(memory.Length+count>SafeJson.NativeResponseMaximumBytes)throw new IOException("CAPTURE_CONTROL_BODY_BOUND");memory.Write(buffer,0,count);}if(memory.Length==0){if(!emptyAllowed)throw new IOException("CAPTURE_CONTROL_EMPTY");return new Dictionary<string,object>();}return SafeJson.DecodeNativeResponse(new UTF8Encoding(false,true).GetString(memory.ToArray()));}}
    }
    public static Dictionary<string,object> FamilyRouteEvidence(IEnumerable<RouteObservation> routes,int family){string zero=family==2?"0.0.0.0":family==23?"::":null,upper=family==2?"128.0.0.0":"8000::";if(zero==null)throw new IOException("ROUTE_FAMILY");var list=routes.Where(r=>r.Family==family).ToArray();bool whole=list.Any(r=>r.PrefixLength==0&&r.Destination==zero),lower=list.Any(r=>r.PrefixLength==1&&r.Destination==zero),higher=list.Any(r=>r.PrefixLength==1&&r.Destination==upper);return new Dictionary<string,object>{{"family",family},{"ownedRouteCount",list.Length},{"defaultObserved",whole},{"lowerHalfObserved",lower},{"upperHalfObserved",higher},{"wholeFamilyObserved",whole||(lower&&higher)}};}
    public static bool HasWholeFamilyRoutes(IEnumerable<RouteObservation> routes,int family){return (bool)FamilyRouteEvidence(routes,family)["wholeFamilyObserved"];}
    public static Dictionary<string,object> RouteReadinessEvidence(AdapterObservation adapter,IEnumerable<RouteObservation> routes){
      Guid guid;if(adapter==null||!Guid.TryParse(adapter.Id,out guid)||adapter.Indices==null||adapter.Indices.Length<1||adapter.Indices.Length>4||adapter.Indices.Any(v=>v<1)||adapter.Luids==null||adapter.Luids.Length<1||adapter.Luids.Length>4||adapter.Luids.Any(v=>v==0))throw new IOException("READINESS_ADAPTER_SCHEMA");
      var owned=routes.Where(r=>adapter.Luids.Contains(r.Luid)).ToArray();if(owned.Length>100000)throw new IOException("READINESS_ROUTES_BOUND");
      return new Dictionary<string,object>{{"schemaVersion",1},{"controllerTunEnabled",true},{"controllerDeviceMatched",true},{"ownedAdapterGuid",guid.ToString("D")},{"ownedAdapterUp",adapter.Up},{"ownedInterfaceIndices",adapter.Indices.Distinct().ToArray()},{"ownedInterfaceLuids",adapter.Luids.Distinct().Select(v=>v.ToString("x16",CultureInfo.InvariantCulture)).ToArray()},{"ipv4",FamilyRouteEvidence(owned,2)},{"ipv6",FamilyRouteEvidence(owned,23)},{"nonOwnedRoutesExcluded",true}};
    }
    void Ready(CaptureLease value){var current=Api(value,"GET","/configs",null,false);object raw;if(!current.TryGetValue("tun",out raw)||!(raw is Dictionary<string,object>)||!((Dictionary<string,object>)raw).ContainsKey("enable")||!Object.Equals(((Dictionary<string,object>)raw)["enable"],true))throw new IOException("CAPTURE_TUN_DISABLED");object device;if(!((Dictionary<string,object>)raw).TryGetValue("device",out device)||!Object.Equals(device,value.Device))throw new IOException("CAPTURE_TUN_DEVICE_CHANGED");
      var observation=WinGuard.ObserveNetwork();var matches=observation.Adapters.Where(a=>a.Name==value.Device).ToArray();if(matches.Length!=1||!matches[0].Up)throw new IOException("OWNED_ADAPTER_NOT_READY");var adapter=matches[0];if(value.OwnedGuid!=null&&!String.Equals(value.OwnedGuid,adapter.Id,StringComparison.OrdinalIgnoreCase))throw new IOException("OWNED_ADAPTER_IDENTITY_CHANGED");
      if(adapter.Luids.Length==0)throw new IOException("OWNED_ADAPTER_LUID_UNAVAILABLE");bool newlyObserved=value.OwnedGuid==null;value.OwnedGuid=adapter.Id;value.OwnedIndices=adapter.Indices;value.OwnedLuids=adapter.Luids;if(newlyObserved)SaveLease();
      value.ReadinessEvidence=RouteReadinessEvidence(adapter,observation.Routes);if(!(bool)((Dictionary<string,object>)value.ReadinessEvidence["ipv4"])["wholeFamilyObserved"]||!(bool)((Dictionary<string,object>)value.ReadinessEvidence["ipv6"])["wholeFamilyObserved"])throw new IOException("WHOLE_DEVICE_ROUTES_NOT_OBSERVED");
    }
    void Refresh(){if(lease==null)return;if(lease.Parent==null||!lease.Parent.Alive){StopCapture("parent-exited");return;}if(lease.Capture==null||!lease.Capture.Alive){failureCode="CAPTURE_EXITED";StopCapture("capture-exited");if(!cleanupPending)phase="error";return;}if(lease.Backend==null||!lease.Backend.Alive){try{PauseBackend(lease,"BACKEND_UNAVAILABLE");}catch(Exception error){phase="error";failureCode=Code(error);}return;}if(lease.PolicyConnectionsPending){try{PauseBackend(lease,"POLICY_CONNECTIONS_PENDING");}catch(Exception error){phase="error";failureCode=Code(error);}return;}try{WinGuard.LoopbackOwner(lease.BackendPort,lease.BackendPid);Ready(lease);if(phase!="running"||!BackendSelected(lease))EnableBackend(lease);phase="running";failureCode=null;}catch(Exception error){try{PauseBackend(lease,Code(error));}catch{phase="error";failureCode=Code(error);}}}
    object Status(){var result=new Dictionary<string,object>{{"protocolVersion",1},{"ok",true},{"serviceVersion",TunConfiguration.Version},{"pid",Process.GetCurrentProcess().Id},{"manifestSha256",cfg.ManifestSha256},{"phase",cleanupPending?"cleanup-pending":phase},{"sessionId",lease==null?null:lease.Id},{"capturePid",lease==null||lease.Capture==null?0:lease.Capture.Pid},{"backendPid",lease==null?0:lease.BackendPid},{"backendPort",lease==null?0:lease.BackendPort},{"cleanupPending",cleanupPending},{"restorationVerified",restorationVerified},{"cleanupOutcome",cleanupOutcome},{"policyConnectionsClosed",lease!=null&&lease.PolicyConnectionsClosed}};if(failureCode!=null)result["code"]=failureCode;
      if(lease!=null&&phase=="running")try{var raw=Api(lease,"GET","/connections",null,false);object down,up;long downloaded,uploaded;if(raw.TryGetValue("downloadTotal",out down)&&raw.TryGetValue("uploadTotal",out up)&&Int64.TryParse(Convert.ToString(down,CultureInfo.InvariantCulture),out downloaded)&&Int64.TryParse(Convert.ToString(up,CultureInfo.InvariantCulture),out uploaded)&&downloaded>=0&&uploaded>=0)result["traffic"]=new{downloadTotal=downloaded,uploadTotal=uploaded,sampledAtMs=(long)(DateTime.UtcNow-new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalMilliseconds};}catch{}
      return result;
    }
    void SaveLease(){if(lease==null)return;var d=new Dictionary<string,object>{{"schemaVersion",1},{"sessionId",lease.Id},{"device",lease.Device},{"secret",lease.Secret},{"controlPort",lease.ControlPort},{"backendPort",lease.BackendPort},{"backendPid",lease.BackendPid},{"backendTicks",lease.BackendTicks.ToString(CultureInfo.InvariantCulture)},{"parentPid",lease.Parent==null?0:lease.Parent.Pid},{"parentTicks",lease.Parent==null?"0":lease.Parent.Ticks.ToString(CultureInfo.InvariantCulture)},{"capturePid",lease.Capture==null?0:lease.Capture.Pid},{"captureTicks",lease.Capture==null?"0":lease.Capture.Ticks.ToString(CultureInfo.InvariantCulture)},{"ownedGuid",lease.OwnedGuid},{"ownedIndices",lease.OwnedIndices},{"ownedLuids",lease.OwnedLuids.Select(v=>v.ToString("x16")).ToArray()},{"baseline",lease.Baseline},{"nativeHash",TunConfiguration.NativeSha}};WinGuard.WriteAdmin(Journal,SafeJson.Encode(d,524288),File.Exists(Journal));}
    bool ObserveCleanup(CaptureLease value){var current=WinGuard.ObserveNetwork();bool adapter=current.Adapters.Any(a=>a.Name==value.Device||(value.OwnedGuid!=null&&String.Equals(a.Id,value.OwnedGuid,StringComparison.OrdinalIgnoreCase)));bool routes=value.OwnedLuids.Length>0?current.Routes.Any(r=>value.OwnedLuids.Contains(r.Luid)):value.OwnedIndices.Any(index=>current.Routes.Any(r=>r.Index==index));if(value.Capture!=null&&value.Capture.Alive||adapter||routes){cleanupPending=true;restorationVerified=false;cleanupOutcome="owned-resources-remain";return false;}
      restorationVerified=WinGuard.SameBaseline(current,value.Baseline);cleanupOutcome=restorationVerified?"owned-resources-removed-baseline-restored":"owned-resources-removed-network-changed";cleanupPending=false;return true;
    }
    void StopCapture(string reason){if(lease==null)return;var value=lease;SaveLease();try{if(value.Capture!=null&&value.Capture.Alive){try{Api(value,"PATCH","/configs",new Dictionary<string,object>{{"tun",new Dictionary<string,object>{{"enable",false}}}},true);}catch{}if(value.Capture.Alive){try{value.Capture.Process.Kill();value.Capture.Process.WaitForExit(5000);}catch{}}}
        DateTime end=DateTime.UtcNow.AddSeconds(10);bool absent=false;do{if(ObserveCleanup(value)){absent=true;break;}Thread.Sleep(200);}while(DateTime.UtcNow<end);
        if(!absent){phase="cleanup-pending";failureCode="OWNED_CLEANUP_UNVERIFIED";SaveLease();return;}
        finished.Add(value.Id);if(finished.Count>256)finished.Clear();using(var pin=WinGuard.Pin(Journal,false,null)){}WinGuard.AdminOnly(Journal,false);File.Delete(Journal);lease=null;value.Dispose();phase="stopped";
      }catch(Exception error){cleanupPending=true;phase="cleanup-pending";failureCode=Code(error);SaveLease();}
    }
    void Recover(){if(!File.Exists(Journal))return;try{
      using(var pin=WinGuard.Pin(Journal,false,null)){}WinGuard.AdminOnly(Journal,false);if(new FileInfo(Journal).Length>524288)throw new IOException("RECOVERY_JOURNAL_SIZE");var d=SafeJson.Decode(File.ReadAllText(Journal),524288);
      PolicyGuard.Exact(d,new[]{"schemaVersion","sessionId","device","secret","controlPort","backendPort","backendPid","backendTicks","parentPid","parentTicks","capturePid","captureTicks","ownedGuid","ownedIndices","ownedLuids","baseline","nativeHash"});
      if(PolicyGuard.Number(d,"schemaVersion")!=1||PolicyGuard.Text(d,"nativeHash",64)!=TunConfiguration.NativeSha)throw new IOException("RECOVERY_JOURNAL_VERSION");string id=PolicyGuard.Text(d,"sessionId",32);if(!System.Text.RegularExpressions.Regex.IsMatch(id,"^[a-f0-9]{32}$"))throw new IOException("RECOVERY_SESSION");
      var value=new CaptureLease{Id=id,Device=PolicyGuard.Text(d,"device",64),Secret=PolicyGuard.Text(d,"secret",128),ControlPort=PolicyGuard.Number(d,"controlPort"),BackendPort=PolicyGuard.Number(d,"backendPort"),BackendPid=PolicyGuard.Number(d,"backendPid"),Directory=CaptureRuntimeDirectory,Baseline=d["baseline"] as Dictionary<string,object>,OwnedGuid=d["ownedGuid"] as string};
      if(!System.Text.RegularExpressions.Regex.IsMatch(value.Device,"^AP-TUN-[a-f0-9]{12}$")||value.ControlPort<1024||value.ControlPort>65535||value.Baseline==null||!(d["ownedIndices"] is object[])||!(d["ownedLuids"] is object[]))throw new IOException("RECOVERY_JOURNAL_IDENTITY");value.OwnedIndices=((object[])d["ownedIndices"]).Select(v=>Convert.ToInt32(v)).ToArray();if(value.OwnedIndices.Any(v=>v<1))throw new IOException("RECOVERY_INTERFACE_INDEX");value.OwnedLuids=((object[])d["ownedLuids"]).Select(v=>{string text=v as string;ulong luid;if(text==null||!System.Text.RegularExpressions.Regex.IsMatch(text,"^[a-f0-9]{16}$")||!UInt64.TryParse(text,NumberStyles.HexNumber,CultureInfo.InvariantCulture,out luid))throw new IOException("RECOVERY_INTERFACE_LUID");return luid;}).ToArray();
      int pid=Convert.ToInt32(d["capturePid"]);if(pid>0){try{var process=WinGuard.Process(pid);if(process.Ticks.ToString(CultureInfo.InvariantCulture)==PolicyGuard.Text(d,"captureTicks",20)&&WinGuard.SamePath(process.Image,cfg.NativePath)){value.Capture=process;}else process.Dispose();}catch(ArgumentException){}catch(InvalidOperationException){}}
      lease=value;StopCapture("service-recovery");
    }catch(Exception error){phase="cleanup-pending";cleanupPending=true;restorationVerified=false;cleanupOutcome="ownership-ambiguous";failureCode=Code(error);}}
    void Monitor(){while(running){Thread.Sleep(1000);if(!running)break;lock(gate){try{Refresh();if(approvedApp!=null&&!approvedApp.Parent.Alive){approvedApp.Dispose();approvedApp=null;}}catch(Exception error){phase="error";failureCode=Code(error);}}}}
    public void Dispose(){running=false;try{if(waiting!=null)waiting.Dispose();}catch{}if(pipeThread!=null)pipeThread.Join(9000);if(monitorThread!=null)monitorThread.Join(2000);lock(gate){if(lease!=null)StopCapture("service-stop");if(approvedApp!=null){approvedApp.Dispose();approvedApp=null;}}started.Dispose();cfg.Dispose();}
  }
  sealed class TunWindowsService : ServiceBase {
    readonly string file;TunBroker broker;public TunWindowsService(string config){file=config;CanStop=true;CanShutdown=true;AutoLog=false;}
    protected override void OnStart(string[] args){var cfg=TunConfiguration.Load(file);broker=new TunBroker(cfg);broker.Start();}
    protected override void OnStop(){if(broker!=null){RequestAdditionalTime(30000);broker.Dispose();broker=null;}}
    protected override void OnShutdown(){OnStop();}
  }
  public static class Program {
    public static int Main(string[] args){try{if(args.Length!=1)return 2;string config=WinGuard.Full(args[0]);string folder=Path.GetDirectoryName(config);var raw=SafeJson.Decode(File.ReadAllText(config));string sid=PolicyGuard.Text(raw,"userSid",184);string name="AutopilotTun_"+WinGuard.SidHash(sid);if(!WinGuard.SamePath(folder,Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"Autopilot","TunService",WinGuard.SidHash(sid))))return 2;using(var service=new TunWindowsService(config)){service.ServiceName=name;ServiceBase.Run(service);}return 0;}catch{return 1;}}
  }
}
