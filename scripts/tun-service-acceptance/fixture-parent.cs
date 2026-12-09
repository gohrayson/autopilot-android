// Disposable hosted acceptance parent, never shipped in Autopilot. Compiled as
// ProgramFiles\Autopilot\Autopilot.exe so the REAL installed helper and broker
// enforce their ordinary app identity boundary. No provider accounts are used.
using System;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Diagnostics;
using System.Globalization;
using System.Collections.Generic;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Threading.Tasks;
using System.Text.RegularExpressions;
using System.Runtime.InteropServices;
using Autopilot.Tun;

// Raw native output stays in fixed-size PRIVATE memory. Only sanitized tails
// from known fixture tags may cross the fixture control pipe.
public sealed class FixtureLogBuffer {
  public const int CapacityChars=32768;
  readonly object gate=new object();readonly char[] data=new char[CapacityChars];int first,count;bool truncated;
  public void Append(char[] value,int length){lock(gate){for(int i=0;i<length;i++){if(count<CapacityChars){data[(first+count)%CapacityChars]=value[i];count++;}else{data[first]=value[i];first=(first+1)%CapacityChars;truncated=true;}}}}
  public string Snapshot(out bool wasTruncated){lock(gate){var copy=new char[count];for(int i=0;i<count;i++)copy[i]=data[(first+i)%CapacityChars];wasTruncated=truncated;return new string(copy);}}
}
public static class FixtureLogSanitizer {
  public const int MaximumTailBytes=2048;
  public static string Tail(string raw,bool truncated,IEnumerable<string> privateValues){
    if(raw==null)raw="";
    // A retained ring can begin halfway through a private value. Remove a
    // whole maximum-path-sized prefix before any redaction or tail selection.
    if(truncated)raw=raw.Substring(Math.Min(raw.Length,4096));
    foreach(string value in (privateValues??new string[0]).Where(v=>!String.IsNullOrEmpty(v)).Distinct(StringComparer.OrdinalIgnoreCase).OrderByDescending(v=>v.Length)){
      raw=Regex.Replace(raw,Regex.Escape(value),"<private>",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant);
      if(value.IndexOf('\\')>=0)raw=Regex.Replace(raw,Regex.Escape(value.Replace('\\','/')),"<private>",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant);
    }
    raw=Regex.Replace(raw,"\u001b\\[[0-?]*[ -/]*[@-~]","");
    raw=Regex.Replace(raw,"(?i)\\bBearer\\s+[A-Za-z0-9._~+/=-]+","Bearer <redacted>");
    raw=Regex.Replace(raw,"(?i)\\b(?:https?|socks5?|trojan|vless|vmess|ss|hysteria2?|tuic)://[^\\s\"'<>]+","<url>");
    raw=Regex.Replace(raw,"(?i)(\\b(?:secret|password|pass|token|authorization|uuid|api[-_]?key)\\b[\"']?\\s*[:=]\\s*[\"']?)[^\\r\\n\\s,;\"']+","$1<redacted>");
    raw=Regex.Replace(raw,"(?i)(?<![A-Za-z0-9])[A-Z]:[\\\\/][^\\r\\n\"'<>|]*","<path>");
    raw=Regex.Replace(raw,"\\\\\\\\[^\\r\\n\"'<>]+","<path>");
    raw=Regex.Replace(raw,"(?<![A-Za-z0-9_<])/(?:[^\\s\"'<>]+)","<path>");
    raw=Regex.Replace(raw,"(?i)\\b[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}\\b","<opaque-id>");
    raw=Regex.Replace(raw,"(?i)\\b[a-f0-9]{24,}\\b","<opaque-id>");
    raw=Regex.Replace(raw,"[\\x00-\\x08\\x0b\\x0c\\x0e-\\x1f\\x7f]","?");
    byte[] bytes=Encoding.UTF8.GetBytes(raw);int start=Math.Max(0,bytes.Length-MaximumTailBytes);while(start<bytes.Length&&(bytes[start]&0xC0)==0x80)start++;
    return Encoding.UTF8.GetString(bytes,start,bytes.Length-start);
  }
}
public static class TunServiceFixtureParent {
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetProcessTimes(IntPtr process,out long created,out long exited,out long kernel,out long user);
  static string root,marker,pipeName,launchMode;static int relayPort;static bool running=true;
  sealed class Backend : IDisposable {
    readonly object gate=new object();public ProcessPin Process;public Process Child;public int Port,Pid;public string Tag,Directory,ProfilePath,ControllerSecret;
    public string Stage="created",FailureCode,FailureType,LastClientCode,ExitStage,BirthTicks;public int? ExitCode,FailureHResult;public bool BirthRecorded;
    readonly FixtureLogBuffer stdout=new FixtureLogBuffer(),stderr=new FixtureLogBuffer();Task stdoutDrain,stderrDrain;string stdoutFailure,stderrFailure;bool disposed;
    public void SetStage(string stage){lock(gate)Stage=stage;}
    public void Fail(Exception error){lock(gate){FailureCode=Regex.IsMatch(error.Message??"","^[A-Z][A-Z0-9_]{1,70}$")?error.Message:"FIXTURE_BACKEND_OPERATION_FAILED";FailureType=error.GetType().Name;FailureHResult=error.HResult;}}
    public void Attach(Process child){Child=child;Pid=child.Id;var retained=child.Handle;stdoutDrain=Drain(child.StandardOutput,stdout,true);stderrDrain=Drain(child.StandardError,stderr,false);child.EnableRaisingEvents=true;child.Exited+=delegate{ObserveExit();};long created,exited,kernel,user;if(!GetProcessTimes(retained,out created,out exited,out kernel,out user)||created<=0)throw new IOException("FIXTURE_CHILD_BIRTH_UNAVAILABLE");BirthTicks=DateTime.FromFileTimeUtc(created).Ticks.ToString(CultureInfo.InvariantCulture);BirthRecorded=true;ObserveExit();}
    async Task Drain(StreamReader reader,FixtureLogBuffer destination,bool output){try{var buffer=new char[1024];int count;while((count=await reader.ReadAsync(buffer,0,buffer.Length).ConfigureAwait(false))>0)destination.Append(buffer,count);}catch(Exception error){lock(gate){if(output)stdoutFailure=error.GetType().Name;else stderrFailure=error.GetType().Name;}}}
    void ObserveExit(){try{if(Child!=null&&Child.HasExited){lock(gate){if(!ExitCode.HasValue){ExitCode=Child.ExitCode;ExitStage=Stage;}}}}catch{}}
    void DrainExited(){ObserveExit();if(ExitCode.HasValue){var tasks=new[]{stdoutDrain,stderrDrain}.Where(t=>t!=null).ToArray();if(tasks.Length>0)try{Task.WaitAll(tasks,2000);}catch{}}}
    public object Logs(){DrainExited();bool outTruncated,errTruncated;string outText=stdout.Snapshot(out outTruncated),errText=stderr.Snapshot(out errTruncated);var values=new[]{ControllerSecret,marker,root,Directory,ProfilePath,Native,TunConfiguration.InstallRoot,Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData)};
      string cleanOut=FixtureLogSanitizer.Tail(outText,outTruncated,values),cleanErr=FixtureLogSanitizer.Tail(errText,errTruncated,values);
      lock(gate)return new{protocolVersion=1,ok=true,tag=Tag,stage=Stage,code=FailureCode,errorType=FailureType,errorHResult=FailureHResult,lastClientCode=LastClientCode,pid=Pid,ticks=BirthTicks,birthRecorded=BirthRecorded,identityPinned=Process!=null,exitCode=ExitCode,exitStage=ExitStage,childStarted=Child!=null,stdoutTail=cleanOut,stderrTail=cleanErr,stdoutTruncated=outTruncated,stderrTruncated=errTruncated,stdoutDrainComplete=stdoutDrain!=null&&stdoutDrain.IsCompleted,stderrDrainComplete=stderrDrain!=null&&stderrDrain.IsCompleted,stdoutDrainError=stdoutFailure,stderrDrainError=stderrFailure,redacted=true,privateBufferBytesPerStream=FixtureLogBuffer.CapacityChars*2,maximumTailBytesPerStream=FixtureLogSanitizer.MaximumTailBytes};
    }
    public void Dispose(){if(disposed)return;disposed=true;if(Child!=null){try{if(!Child.HasExited){SetStage("stopping");Child.Kill();Child.WaitForExit(5000);}}finally{DrainExited();Child.Dispose();}}if(Process!=null){Process.Dispose();Process=null;}if(ExitCode.HasValue)SetStage("stopped");}
  }
  static readonly Dictionary<string,Backend> backends=new Dictionary<string,Backend>(StringComparer.Ordinal);
  static string Native {get{return Path.Combine(root,"runtime","mihomo",TunConfiguration.NativeSha,"mihomo.exe");}}
  static int ParentPid {get{return Process.GetCurrentProcess().Id;}}
  static void UserDirectory(string path){var sid=WindowsIdentity.GetCurrent().User;var security=new DirectorySecurity();security.SetOwner(sid);security.SetAccessRuleProtection(true,false);foreach(var owner in new[]{sid,new SecurityIdentifier(WinGuard.Admins),new SecurityIdentifier(WinGuard.SystemSid)})security.AddAccessRule(new FileSystemAccessRule(owner,FileSystemRights.FullControl,InheritanceFlags.ContainerInherit|InheritanceFlags.ObjectInherit,PropagationFlags.None,AccessControlType.Allow));Directory.CreateDirectory(path,security);}
  static Dictionary<string,object> Client(Dictionary<string,object> call){call["parentPid"]=ParentPid;var psi=new ProcessStartInfo{FileName=Path.Combine(TunConfiguration.InstalledAssetRoot,"AutopilotTunClient.exe"),Arguments="--call",WorkingDirectory=TunConfiguration.InstalledAssetRoot,UseShellExecute=false,CreateNoWindow=true,RedirectStandardInput=true,RedirectStandardOutput=true,RedirectStandardError=true};
    foreach(string key in new[]{"GH_TOKEN","GITHUB_TOKEN","HTTP_PROXY","HTTPS_PROXY","ALL_PROXY"})psi.EnvironmentVariables.Remove(key);
    using(var process=Process.Start(psi)){process.StandardInput.Write(Encoding.UTF8.GetString(SafeJson.Encode(call,524288)));process.StandardInput.Close();var output=process.StandardOutput.ReadToEndAsync();var error=process.StandardError.ReadToEndAsync();if(!process.WaitForExit(50000)){process.Kill();throw new IOException("FIXTURE_CLIENT_TIMEOUT");}if(!output.Wait(2000)||!error.Wait(2000)||Encoding.UTF8.GetByteCount(output.Result)>16384||error.Result.Length>32768)throw new IOException("FIXTURE_CLIENT_OUTPUT_BOUND");var response=SafeJson.Decode(output.Result.Trim(),16384);return response;}
  }
  static int FreePort(){var socket=new TcpListener(IPAddress.Loopback,0);socket.Start();try{return ((IPEndPoint)socket.LocalEndpoint).Port;}finally{socket.Stop();}}
  static string SecurityHash(string path,bool directory){var security=directory?(FileSystemSecurity)Directory.GetAccessControl(path):(FileSystemSecurity)File.GetAccessControl(path);return WinGuard.HashBytes(security.GetSecurityDescriptorBinaryForm());}
  static string Owner(string path,bool directory){var security=directory?(FileSystemSecurity)Directory.GetAccessControl(path):(FileSystemSecurity)File.GetAccessControl(path);return security.GetOwner(typeof(SecurityIdentifier)).Value;}
  static object Prepare(){
    string sid=WindowsIdentity.GetCurrent().User.Value,container=Path.Combine(root,"tun");string rootSecurity=SecurityHash(root,true);Directory.CreateDirectory(container);
    // Match Electron mkdir/mkdtemp/open: inherit the actual launch token's
    // default owner. Do not hide the production defect with UserDirectory.
    string oldDirectory=Path.Combine(container,"fixture-existing-"+WinGuard.RandomHex(12));Directory.CreateDirectory(oldDirectory);string oldFile=Path.Combine(oldDirectory,"keep.txt");File.WriteAllText(oldFile,"OWNED FIXTURE SENTINEL");string oldDirectorySecurity=SecurityHash(oldDirectory,true),oldFileSecurity=SecurityHash(oldFile,false),oldBytes=WinGuard.Hash(oldFile);
    string directory=Path.Combine(container,"service-setup-"+WinGuard.RandomHex(12));Directory.CreateDirectory(directory);string receipt=Path.Combine(directory,"setup-state.json");
    var creator=new FileStream(receipt,FileMode.CreateNew,FileAccess.ReadWrite,FileShare.ReadWrite|FileShare.Delete);var creatorHandle=creator.SafeFileHandle;string[] beforeOwners;
    try{
      creator.Flush(true);beforeOwners=new[]{Owner(container,true),Owner(directory,true),Owner(receipt,false)};string expectedOwner=launchMode=="elevated"?WinGuard.Admins:sid;if(beforeOwners.Any(value=>value!=expectedOwner))throw new IOException("FIXTURE_DEFAULT_OWNER_NOT_REPRODUCED");
      var beforeSecurity=new[]{SecurityHash(container,true),SecurityHash(directory,true),SecurityHash(receipt,false)};
      var held=Client(new Dictionary<string,object>{{"action","prepare"},{"directory",directory}});object code;if(!Object.Equals(held["ok"],false)||!held.TryGetValue("code",out code)||!Object.Equals(code,"PATH_OPEN_FAILED"))throw new IOException("FIXTURE_HELD_WRITABLE_RECEIPT_ACCEPTED");
      if(!beforeSecurity.SequenceEqual(new[]{SecurityHash(container,true),SecurityHash(directory,true),SecurityHash(receipt,false)}))throw new IOException("FIXTURE_HELD_RECEIPT_CHANGED_ACL");
    }finally{creator.Dispose();}
    if(!creatorHandle.IsClosed)throw new IOException("FIXTURE_RECEIPT_CREATOR_NOT_CLOSED");
    var response=Client(new Dictionary<string,object>{{"action","prepare"},{"directory",directory}});if(!Object.Equals(response["ok"],true))return response;
    foreach(string folder in new[]{container,directory})WinGuard.ValidateUserStageSecurity(Directory.GetAccessControl(folder).GetSecurityDescriptorBinaryForm(),sid,true);WinGuard.ValidateUserStageSecurity(File.GetAccessControl(receipt).GetSecurityDescriptorBinaryForm(),sid,true);
    bool rootUnchanged=SecurityHash(root,true)==rootSecurity,oldUnchanged=SecurityHash(oldDirectory,true)==oldDirectorySecurity&&SecurityHash(oldFile,false)==oldFileSecurity&&WinGuard.Hash(oldFile)==oldBytes;
    if(!rootUnchanged||!oldUnchanged)throw new IOException("FIXTURE_PREPARE_CHANGED_UNRELATED_ACL");
    using(var pin=WinGuard.Pin(receipt,false,PolicyGuard.Text(response,"receiptIdentity",100)))if(new FileInfo(receipt).Length!=0)throw new IOException("FIXTURE_PREPARE_RECEIPT_NOT_EMPTY");
    response["directory"]=directory;response["preparationProof"]=new{launchMode=launchMode,defaultOwnerWasAdministrators=beforeOwners.All(value=>value==WinGuard.Admins),defaultOwnerWasUser=beforeOwners.All(value=>value==sid),threeFinalOwnersAreUser=true,threeProtectedExactNonInheritingAcls=true,receiptIdentityPreserved=true,receiptCreatorClosedBeforePrepare=true,heldWritableReceiptRejected=true,heldWritableReceiptAclUnchanged=true,rootAclUnchanged=rootUnchanged,oldChildAclAndBytesUnchanged=oldUnchanged};return response;
  }
  static string EnsureNative(){
    string source=Path.Combine(TunConfiguration.InstallRoot,"resources","mihomo","mihomo.exe");using(var pin=WinGuard.Pin(source,false,null)){WinGuard.TrustedInstalled(source,false);if(new FileInfo(source).Length!=TunConfiguration.NativeSize||WinGuard.Hash(source)!=TunConfiguration.NativeSha)throw new IOException("FIXTURE_INSTALLED_NATIVE_HASH");Directory.CreateDirectory(Path.GetDirectoryName(Native));if(!File.Exists(Native))File.Copy(source,Native,false);}
    using(var pin=WinGuard.Pin(Native,false,null)){if(new FileInfo(Native).Length!=TunConfiguration.NativeSize||WinGuard.Hash(Native)!=TunConfiguration.NativeSha)throw new IOException("FIXTURE_EXTRACTED_NATIVE_HASH");return Owner(Native,false);}
  }
  static object StartBackend(Dictionary<string,object> input){PolicyGuard.Exact(input,new[]{"action","tag","port"});string tag=PolicyGuard.Text(input,"tag",40);int port=PolicyGuard.Number(input,"port");if(!System.Text.RegularExpressions.Regex.IsMatch(tag,"^[a-z0-9-]{1,40}$")||port<1024||port>65535||backends.ContainsKey(tag)||backends.Count>=16)throw new IOException("FIXTURE_BACKEND_FIELDS");
    var value=new Backend{Port=port,Tag=tag};backends.Add(tag,value);
    try{value.SetStage("native-extraction");string nativeOwner=EnsureNative();string expectedNativeOwner=launchMode=="elevated"?WinGuard.Admins:WindowsIdentity.GetCurrent().User.Value;if(nativeOwner!=expectedNativeOwner)throw new IOException("FIXTURE_NATIVE_DEFAULT_OWNER_NOT_REPRODUCED");value.SetStage("underlay");var underlay=Client(new Dictionary<string,object>{{"action","underlay"}});if(!Object.Equals(underlay["ok"],true)){value.LastClientCode=PolicyGuard.Text(underlay,"code",70);throw new IOException("FIXTURE_UNDERLAY_NOT_READY");}string alias=PolicyGuard.Text(underlay,"interfaceName",256);
    value.SetStage("profile");string directory=Path.Combine(root,"fixture-backend-"+tag);value.Directory=directory;if(Directory.Exists(directory))throw new IOException("FIXTURE_DIRECTORY_EXISTS");Directory.CreateDirectory(directory);string file=Path.Combine(directory,"config.json");value.ProfilePath=file;value.ControllerSecret=WinGuard.RandomHex(32);int controller=FreePort();if(controller==port)controller=FreePort();if(controller==port)throw new IOException("FIXTURE_PORT_COLLISION");
    // The pinned native bindControl deliberately skips non-global-unicast
    // destinations. Keep the real global binding setting with the loopback
    // fixture; external physical egress still requires its independent gate.
    var profile=new Dictionary<string,object>{{"mixed-port",port},{"port",0},{"socks-port",0},{"redir-port",0},{"tproxy-port",0},{"allow-lan",false},{"bind-address","127.0.0.1"},{"mode","rule"},{"ipv6",true},{"interface-name",alias},{"log-level","warning"},{"find-process-mode","off"},{"geo-auto-update",false},{"external-controller","127.0.0.1:"+controller},{"secret",value.ControllerSecret},{"dns",new Dictionary<string,object>{{"enable",false}}},{"profile",new Dictionary<string,object>{{"store-selected",false},{"store-fake-ip",false}}},{"proxies",new object[]{new Dictionary<string,object>{{"name","FIXTURE"},{"type","socks5"},{"server","127.0.0.1"},{"port",relayPort},{"username","fixture-"+tag},{"password",marker},{"udp",true}}}},{"rules",new object[]{"MATCH,FIXTURE"}}};File.WriteAllBytes(file,SafeJson.Encode(profile,524288));
    var psi=new ProcessStartInfo{FileName=Native,Arguments="-d \""+directory+"\" -f \""+file+"\"",WorkingDirectory=directory,UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true};foreach(string key in new[]{"GH_TOKEN","GITHUB_TOKEN","HTTP_PROXY","HTTPS_PROXY","ALL_PROXY","SKIP_SYSTEM_IPV6_CHECK"})psi.EnvironmentVariables.Remove(key);
    value.SetStage("spawn");var process=Process.Start(psi);value.Attach(process);value.SetStage("identity");value.Process=WinGuard.Process(process.Id);
    value.SetStage("client-readiness");DateTime deadline=DateTime.UtcNow.AddSeconds(15);Dictionary<string,object> identity=null;while(DateTime.UtcNow<deadline&&value.Process.Alive){identity=Client(new Dictionary<string,object>{{"action","backend"},{"backendPid",value.Process.Pid},{"backendPort",port}});if(Object.Equals(identity["ok"],true))break;object code;if(identity.TryGetValue("code",out code)&&code is string&&Regex.IsMatch((string)code,"^[A-Z][A-Z0-9_]{1,70}$"))value.LastClientCode=(string)code;Thread.Sleep(150);}if(identity==null||!Object.Equals(identity["ok"],true))throw new IOException("FIXTURE_BACKEND_NOT_READY");value.SetStage("ready");return new{protocolVersion=1,ok=true,tag=tag,pid=value.Process.Pid,ticks=value.Process.Ticks.ToString(CultureInfo.InvariantCulture),port=port,underlay=underlay,nativeExtractedByActualParent=true,nativeFileOwnerWasAdministrators=nativeOwner==WinGuard.Admins,nativeFileOwnerWasUser=nativeOwner==WindowsIdentity.GetCurrent().User.Value};
    }catch(Exception error){value.Fail(error);throw;}
  }
  static object Call(Dictionary<string,object> input){string action=PolicyGuard.Text(input,"action",16);
    if(action=="identity"){PolicyGuard.Exact(input,new[]{"action"});return Client(new Dictionary<string,object>{{"action","identity"}});}
    if(action=="prepare"){PolicyGuard.Exact(input,new[]{"action"});return Prepare();}
    if(action=="backend")return StartBackend(input);
    if(action=="stopBackend"){PolicyGuard.Exact(input,new[]{"action","tag"});string tag=PolicyGuard.Text(input,"tag",40);Backend value;if(!backends.TryGetValue(tag,out value))throw new IOException("FIXTURE_BACKEND_UNKNOWN");value.Dispose();return new{protocolVersion=1,ok=true};}
    if(action=="backendLogs"){PolicyGuard.Exact(input,new[]{"action","tag"});string tag=PolicyGuard.Text(input,"tag",40);Backend value;if(!backends.TryGetValue(tag,out value))throw new IOException("FIXTURE_BACKEND_UNKNOWN");return value.Logs();}
    if(action=="rpc"){PolicyGuard.Exact(input,new[]{"action","request"});var request=input["request"] as Dictionary<string,object>;if(request==null)throw new IOException("FIXTURE_REQUEST_OBJECT");return Client(new Dictionary<string,object>{{"action","request"},{"request",request}});}
    if(action=="rawStatus"){PolicyGuard.Exact(input,new[]{"action"});string name="AutopilotTun_"+WinGuard.SidHash(WindowsIdentity.GetCurrent().User.Value);return AutopilotTunClient.Request(name,name,new Dictionary<string,object>{{"protocolVersion",1},{"requestId",WinGuard.RandomHex(12)},{"action","status"}});}
    if(action=="quit"){PolicyGuard.Exact(input,new[]{"action"});running=false;return new{protocolVersion=1,ok=true};}
    throw new IOException("FIXTURE_ACTION");
  }
  public static int Main(string[] args){try{
    if(args.Length!=4||args[0]!="-d"||args[2]!="-f")return 2;root=WinGuard.Full(args[1]);if(!WinGuard.SamePath(root,Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"Autopilot")))return 2;var cfg=SafeJson.Decode(File.ReadAllText(WinGuard.Full(args[3])));PolicyGuard.Exact(cfg,new[]{"pipe","marker","relayPort","launchMode"});pipeName=PolicyGuard.Text(cfg,"pipe",100);marker=PolicyGuard.Text(cfg,"marker",100);relayPort=PolicyGuard.Number(cfg,"relayPort");launchMode=PolicyGuard.Text(cfg,"launchMode",20);if(!System.Text.RegularExpressions.Regex.IsMatch(pipeName,"^AutopilotTunServiceLab_[a-f0-9]{32}$")||relayPort<1024||relayPort>65535||(launchMode!="restricted-medium"&&launchMode!="elevated"))return 2;
    if(new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator)!=(launchMode=="elevated"))return 3;WinGuard.BindBrokerLifetime();DateTime end=DateTime.UtcNow.AddMinutes(12);var security=new PipeSecurity();security.SetAccessRuleProtection(true,false);foreach(string sid in new[]{WindowsIdentity.GetCurrent().User.Value,WinGuard.Admins,WinGuard.SystemSid})security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(sid),PipeAccessRights.FullControl,AccessControlType.Allow));security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier("S-1-5-2"),PipeAccessRights.FullControl,AccessControlType.Deny));
    while(running&&DateTime.UtcNow<end){using(var pipe=new NamedPipeServerStream(pipeName,PipeDirection.InOut,1,PipeTransmissionMode.Byte,PipeOptions.Asynchronous,524292,16388,security)){var pending=pipe.BeginWaitForConnection(null,null);if(!pending.AsyncWaitHandle.WaitOne(60000))throw new IOException("FIXTURE_IDLE_TIMEOUT");pipe.EndWaitForConnection(pending);pending.AsyncWaitHandle.Close();object response;try{response=Call(SafeJson.Decode(TunFrames.Read(pipe,524288),524288));}catch(Exception error){response=new{protocolVersion=1,ok=false,code=System.Text.RegularExpressions.Regex.IsMatch(error.Message??"","^[A-Z][A-Z0-9_]{1,70}$")?error.Message:"FIXTURE_FAILED"};}TunFrames.Write(pipe,response,16384);}}
    return 0;
  }catch{return 1;}finally{foreach(var value in backends.Values)try{value.Dispose();}catch{}}}
}
