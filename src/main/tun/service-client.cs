// Fixed unprivileged console client. Only this installed binary is accepted by
// the service; its actual OS parent is bound to the approved Autopilot process.
using System;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace Autopilot.Tun {
  public static class AutopilotTunClient {
    [StructLayout(LayoutKind.Sequential)] struct ServiceStatus {public uint Type,State,Controls,Exit,SpecificExit,Checkpoint,Wait,Pid,Flags;}
    [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenSCManager(string machine,string database,uint access);
    [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenService(IntPtr manager,string name,uint access);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool QueryServiceStatusEx(IntPtr service,int kind,out ServiceStatus status,int size,out int needed);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool StartService(IntPtr service,uint count,IntPtr args);
    [DllImport("advapi32.dll")] static extern bool CloseServiceHandle(IntPtr value);
    public static string Identity(string file){using(var pin=WinGuard.Pin(file,false,null))return pin.Identity;}
    public static Dictionary<string,object> ParentIdentity(int parentPid){
      using(var self=WinGuard.Process(Process.GetCurrentProcess().Id))using(var parent=WinGuard.Process(parentPid)){
        if(WinGuard.ParentPid(self.Process)!=parentPid||self.Sid!=parent.Sid||!WinGuard.SamePath(parent.Image,Path.Combine(TunConfiguration.InstallRoot,"Autopilot.exe"))||!WinGuard.SamePath(self.Image,Path.Combine(TunConfiguration.InstalledAssetRoot,"AutopilotTunClient.exe")))throw new IOException("CLIENT_DIRECT_PARENT_REQUIRED");
        WinGuard.TrustedInstalled(parent.Image,false);WinGuard.TrustedInstalled(self.Image,false);
        string manifest=Path.Combine(TunConfiguration.InstalledAssetRoot,"service-manifest.json");WinGuard.TrustedInstalled(manifest,false);if(new FileInfo(manifest).Length>16384)throw new IOException("CLIENT_MANIFEST_SIZE");var value=SafeJson.Decode(File.ReadAllText(manifest));
        if(PolicyGuard.Number(value,"protocolVersion")!=1||PolicyGuard.Text(value,"serviceVersion",16)!=TunConfiguration.Version||PolicyGuard.Text(value,"clientHash",64)!=WinGuard.Hash(self.Image))throw new IOException("CLIENT_MANIFEST_IDENTITY");
        string contract=Path.Combine(TunConfiguration.InstalledAssetRoot,"windows-tun-contract.json");WinGuard.TrustedInstalled(contract,false);using(var pin=WinGuard.Pin(contract,false,null)){if(WinGuard.Hash(contract)!=PolicyGuard.Text(value,"contractHash",64))throw new IOException("CLIENT_CONTRACT_HASH");TunConfiguration.ValidateRpcContract(File.ReadAllBytes(contract));}
        string hash=WinGuard.SidHash(self.Sid),name="AutopilotTun_"+hash;
        return new Dictionary<string,object>{{"protocolVersion",1},{"ok",true},{"userSid",self.Sid},{"sidHash",hash},{"serviceName",name},{"pipeName",name},{"parentPid",parent.Pid},{"parentTicks",parent.Ticks.ToString(CultureInfo.InvariantCulture)}};
      }
    }
    public static int[] Query(string name,bool wake){
      IntPtr manager=OpenSCManager(null,null,1);if(manager==IntPtr.Zero)throw new IOException("SERVICE_QUERY_DENIED");
      try{IntPtr service=OpenService(manager,name,wake?0x14u:4u);if(service==IntPtr.Zero){if(Marshal.GetLastWin32Error()==1060)return new[]{0,0,0};throw new IOException("SERVICE_QUERY_DENIED");}
        try{ServiceStatus status;int needed;if(!QueryServiceStatusEx(service,0,out status,Marshal.SizeOf(typeof(ServiceStatus)),out needed))throw new IOException("SERVICE_QUERY_FAILED");if(wake&&status.State==1&&!StartService(service,0,IntPtr.Zero)&&Marshal.GetLastWin32Error()!=1056)throw new IOException("SERVICE_START_FAILED");return new[]{1,(int)status.State,(int)status.Pid};}finally{CloseServiceHandle(service);}
      }finally{CloseServiceHandle(manager);}
    }
    public static Dictionary<string,object> Request(string name,string pipeName,Dictionary<string,object> request){
      var before=Query(name,false);if(before[0]!=1||before[1]!=4||before[2]<1)throw new IOException("SERVICE_NOT_RUNNING");
      using(var pipe=new NamedPipeClientStream(".",pipeName,PipeDirection.InOut,PipeOptions.Asynchronous,TokenImpersonationLevel.Identification)){
        pipe.Connect(3000);uint actual;if(!WinGuard.GetNamedPipeServerProcessId(pipe.SafePipeHandle,out actual)||actual!=(uint)before[2])throw new IOException("SERVICE_SERVER_IDENTITY");var fresh=Query(name,false);if(fresh[1]!=4||fresh[2]!=before[2])throw new IOException("SERVICE_SERVER_CHANGED");
        TunFrames.Write(pipe,request,524288);return SafeJson.Decode(TunFrames.Read(pipe,16384,45000),16384);
      }
    }
    static object Call(Dictionary<string,object> data){
      string action=PolicyGuard.Text(data,"action",16);int parentPid=PolicyGuard.Number(data,"parentPid");var identity=ParentIdentity(parentPid);string name=(string)identity["serviceName"];
      if(action=="identity"){PolicyGuard.Exact(data,new[]{"action","parentPid"});return identity;}
      if(action=="query"){PolicyGuard.Exact(data,new[]{"action","parentPid","wake"});var q=Query(name,PolicyGuard.Boolean(data,"wake"));return new{protocolVersion=1,ok=true,installed=q[0]==1,serviceState=q[1],pid=q[2]};}
      if(action=="underlay"){PolicyGuard.Exact(data,new[]{"action","parentPid"});var value=WinGuard.ObserveUnderlay();string luid=value.Luid.ToString(CultureInfo.InvariantCulture);return new{protocolVersion=1,ok=true,interfaceName=value.InterfaceName,interfaceIndex=value.InterfaceIndex,luid=luid,key=value.InterfaceIndex.ToString(CultureInfo.InvariantCulture)+":"+luid+":"+value.InterfaceName};}
      if(action=="backend"){
        PolicyGuard.Exact(data,new[]{"action","parentPid","backendPid","backendPort"});int pid=PolicyGuard.Number(data,"backendPid"),port=PolicyGuard.Number(data,"backendPort");if(port<1024||port>65535)throw new IOException("BACKEND_PORT");
        string image=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"Autopilot","runtime","mihomo",TunConfiguration.NativeSha,"mihomo.exe");
        using(var pin=WinGuard.Pin(image,false,null))using(var process=WinGuard.Process(pid)){
          if(!WinGuard.SamePath(process.Image,image)||process.Sid!=(string)identity["userSid"]||WinGuard.ParentPid(process.Process)!=parentPid||new FileInfo(image).Length!=TunConfiguration.NativeSize||WinGuard.Hash(image)!=TunConfiguration.NativeSha)throw new IOException("BACKEND_IDENTITY");WinGuard.LoopbackOwner(port,pid);return new{protocolVersion=1,ok=true,pid=pid,ticks=process.Ticks.ToString(CultureInfo.InvariantCulture),port=port};
        }
      }
      if(action=="prepare"){
        PolicyGuard.Exact(data,new[]{"action","parentPid","directory"});string directory=WinGuard.Full(PolicyGuard.Text(data,"directory",2048));string container=Path.GetDirectoryName(directory),root=Path.GetDirectoryName(container);
        if(Path.GetFileName(container)!="tun"||Path.GetFileName(root)!="Autopilot"||!System.Text.RegularExpressions.Regex.IsMatch(Path.GetFileName(directory),"^service-setup-[A-Za-z0-9]+$"))throw new IOException("SETUP_STAGE_PATH");var pins=WinGuard.Ancestors(directory);
        try{foreach(string folder in new[]{root,container,directory}){var info=new DirectoryInfo(folder);if(info.GetAccessControl().GetOwner(typeof(SecurityIdentifier)).Value!=(string)identity["userSid"])throw new IOException("SETUP_STAGE_OWNER");}string file=Path.Combine(directory,"setup-state.json");using(var pin=WinGuard.Pin(file,false,null)){if(new FileInfo(file).Length!=0||new FileInfo(file).GetAccessControl().GetOwner(typeof(SecurityIdentifier)).Value!=(string)identity["userSid"])throw new IOException("SETUP_RECEIPT_IDENTITY");return new{protocolVersion=1,ok=true,receiptIdentity=pin.Identity};}}finally{WinGuard.Dispose(pins);}
      }
      if(action=="request"){
        PolicyGuard.Exact(data,new[]{"action","parentPid","request"});var request=data["request"] as Dictionary<string,object>;if(request==null)throw new IOException("REQUEST_OBJECT");object raw;if(request.TryGetValue("config",out raw)){var config=raw as Dictionary<string,object>;if(config==null||PolicyGuard.Number(config,"parentPid")!=parentPid||PolicyGuard.Text(config,"parentTicks",20)!=(string)identity["parentTicks"])throw new IOException("REQUEST_PARENT_MISMATCH");}return Request(name,name,request);
      }
      throw new IOException("CLIENT_UNSUPPORTED_ACTION");
    }
    public static int Run(string[] args){
      Console.OutputEncoding=new UTF8Encoding(false);try{
        if(args.Length!=1||args[0]!="--call")throw new IOException("CLIENT_ARGUMENTS");
        using(var input=Console.OpenStandardInput())using(var memory=new MemoryStream()){var buffer=new byte[8192];int read;while((read=input.Read(buffer,0,buffer.Length))>0){if(memory.Length+read>524288)throw new IOException("CLIENT_STDIN_SIZE");memory.Write(buffer,0,read);}if(memory.Length==0)throw new IOException("CLIENT_STDIN_EMPTY");var request=SafeJson.Decode(new UTF8Encoding(false,true).GetString(memory.ToArray()),524288);var response=Call(request);Console.Out.WriteLine(Encoding.UTF8.GetString(SafeJson.Encode(response,16384)));return 0;}
      }catch(Exception error){string code=System.Text.RegularExpressions.Regex.IsMatch(error.Message??"","^[A-Z][A-Z0-9_]{1,70}$")?error.Message:"TUN_CLIENT_OPERATION_FAILED";Console.Out.WriteLine(Encoding.UTF8.GetString(SafeJson.Encode(new{protocolVersion=1,ok=false,code},16384)));return 1;}
    }
  }
  public static class ClientProgram {public static int Main(string[] args){return AutopilotTunClient.Run(args);}}
}
