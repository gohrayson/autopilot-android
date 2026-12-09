// Fixed Windows primitives used by the TUN broker and its installed client.
// No command execution, arbitrary network mutation, or provider configuration.
using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace Autopilot.Tun {
  public sealed class FilePin : IDisposable {
    public readonly string Path, Identity;
    public readonly bool Directory;
    internal SafeFileHandle Handle;
    internal FilePin(string path, bool directory, SafeFileHandle handle, string identity) { Path=path;Directory=directory;Handle=handle;Identity=identity; }
    public void Dispose() { if(Handle!=null){Handle.Dispose();Handle=null;} }
  }
  public sealed class ProcessPin : IDisposable {
    public readonly Process Process;
    public readonly int Pid;
    public readonly long Ticks;
    public readonly string Image, Sid;
    internal ProcessPin(Process process,string image,string sid) { Process=process;Pid=process.Id;Ticks=process.StartTime.ToUniversalTime().Ticks;Image=image;Sid=sid;var retained=process.Handle; }
    public bool Alive { get {try{return !Process.HasExited&&Process.StartTime.ToUniversalTime().Ticks==Ticks;}catch{return false;}} }
    public void Dispose(){Process.Dispose();}
  }
  public sealed class CaptureChild : IDisposable {
    internal IntPtr Job;
    public ProcessPin Process;
    public void Dispose(){if(Job!=IntPtr.Zero){WinGuard.CloseKernelHandle(Job);Job=IntPtr.Zero;}if(Process!=null){Process.Dispose();Process=null;}}
  }
  public sealed class TcpOwner { public string Address; public int Port,Pid; }
  public sealed class RouteObservation { public int Family,Index,PrefixLength; public ulong Luid; public uint Metric,InterfaceMetric;public bool InterfaceMetricVerified,InterfaceConnected,DefaultRoutesDisabled;public string Destination,NextHop,Key; }
  public sealed class AdapterObservation { public string Id,Name;public int[] Indices;public ulong[] Luids;public bool Up,UnsupportedTunnel; }
  public sealed class UnderlayObservation {public string InterfaceName,InterfaceGuid;public int InterfaceIndex,Family;public ulong Luid,TotalMetric;}
  public sealed class NetworkObservation {
    public string[] DefaultRoutes;
    public Dictionary<string,string[]> Dns;
    public List<RouteObservation> Routes;
    public List<AdapterObservation> Adapters;
    public Dictionary<string,object> Baseline() { return new Dictionary<string,object>{{"defaultRoutes",DefaultRoutes},{"dns",Dns}}; }
  }
  public static class WinGuard {
    // Deliberately retained until OS process teardown. Child creation inherits
    // this outer job atomically; a broker crash cannot orphan even a child that
    // has not yet reached the per-lease job assignment/journal step.
    static IntPtr brokerLifetimeJob=IntPtr.Zero;
    public const string Admins="S-1-5-32-544",SystemSid="S-1-5-18",Installer="S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464";
    [StructLayout(LayoutKind.Sequential)] struct FileInformation {public uint Attr,C1,C2,A1,A2,W1,W2,Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow;}
    [StructLayout(LayoutKind.Sequential)] struct BasicProcess {public IntPtr ExitStatus,Peb,Affinity,Priority,Id,Parent;}
    [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle file,out FileInformation info);
    [DllImport("kernel32.dll",SetLastError=true)] public static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe,out uint pid);
    [DllImport("kernel32.dll",SetLastError=true)] public static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe,out uint pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr security,string name);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetInformationJobObject(IntPtr job,int kind,IntPtr info,uint length);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);
    [DllImport("kernel32.dll",SetLastError=true)] static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool TerminateProcess(IntPtr process,uint code);
    [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] struct StartupInfo {public int cb;public string reserved,desktop,title;public uint x,y,xSize,ySize,xCount,yCount,fill,flags;public ushort show,reservedCount;public IntPtr reservedBytes,input,output,error;}
    [StructLayout(LayoutKind.Sequential)] struct ProcessInformation {public IntPtr process,thread;public uint pid,tid;}
    [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool CreateProcess(string app,StringBuilder command,IntPtr processSecurity,IntPtr threadSecurity,bool inherit,uint flags,IntPtr environment,string directory,ref StartupInfo startup,out ProcessInformation information);
    [DllImport("kernel32.dll",EntryPoint="QueryFullProcessImageNameW",ExactSpelling=true,SetLastError=true,CharSet=CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr process,uint flags,StringBuilder image,ref uint characters);
    [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr process,int kind,out BasicProcess info,int size,out int length);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool GetTokenInformation(IntPtr token,int kind,IntPtr data,int size,out int needed);
    [DllImport("advapi32.dll")] static extern uint GetSecurityInfo(SafeFileHandle handle,int kind,uint information,out IntPtr owner,out IntPtr group,out IntPtr dacl,out IntPtr sacl,out IntPtr descriptor);
    [DllImport("advapi32.dll")] static extern uint GetSecurityDescriptorLength(IntPtr descriptor);
    [DllImport("advapi32.dll")] static extern uint SetSecurityInfo(SafeFileHandle handle,int kind,uint information,IntPtr owner,IntPtr group,IntPtr dacl,IntPtr sacl);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr memory);
    [DllImport("iphlpapi.dll",SetLastError=true)] static extern uint GetExtendedTcpTable(IntPtr table,ref uint size,bool order,uint family,int kind,uint reserved);
    [DllImport("iphlpapi.dll")] static extern uint GetIpForwardTable2(ushort family,out IntPtr table);
    [DllImport("iphlpapi.dll")] static extern void FreeMibTable(IntPtr table);
    [DllImport("iphlpapi.dll")] static extern uint ConvertInterfaceIndexToLuid(uint index,out ulong luid);
    // x64 MIB_IPINTERFACE_ROW from netioapi.h. GetIpInterfaceEntry only reads
    // OS state; Metric is added to MIB_IPFORWARD_ROW2.Metric for preference.
    [StructLayout(LayoutKind.Explicit,Size=168)] struct IpInterfaceRow {
      [FieldOffset(0)] public ushort Family;[FieldOffset(8)] public ulong Luid;[FieldOffset(16)] public uint Index;
      [FieldOffset(148)] public uint Metric;[FieldOffset(156)] public byte Connected;[FieldOffset(166)] public byte DisableDefaultRoutes;
    }
    [DllImport("iphlpapi.dll")] static extern uint GetIpInterfaceEntry(ref IpInterfaceRow row);
    public static string Full(string path) {if(String.IsNullOrEmpty(path)||path.Length>2048||path.IndexOf('\0')>=0||path.StartsWith("\\\\",StringComparison.Ordinal)||path.IndexOf(':')!=1)throw new IOException("NONCANONICAL_PATH");var full=System.IO.Path.GetFullPath(path);if(!String.Equals(path,full,StringComparison.OrdinalIgnoreCase))throw new IOException("NONCANONICAL_PATH");return full.TrimEnd('\\');}
    public static bool SamePath(string a,string b){return String.Equals(a,b,StringComparison.OrdinalIgnoreCase);}
    // PowerShell converts $null to string.Empty for a string parameter. Keep
    // no-expected-identity calls distinct so only C# supplies the null sentinel.
    public static FilePin Pin(string path,bool directory){return Pin(path,directory,null);}
    public static FilePin Pin(string path,bool directory,string expected) {return PinAccess(path,directory,expected,0x80000000u);}
    static FilePin PinAccess(string path,bool directory,string expected,uint access) {
      path=Full(path);var handle=CreateFile(path,access,directory?3u:1u,IntPtr.Zero,3,directory?0x02200000u:0x00200000u,IntPtr.Zero);
      if(handle.IsInvalid)throw new IOException("PATH_OPEN_FAILED");FileInformation info;
      if(!GetFileInformationByHandle(handle,out info)||(info.Attr&0x400)!=0||((info.Attr&0x10)!=0)!=directory||(!directory&&info.Links!=1)){handle.Dispose();throw new IOException("UNSAFE_PATH");}
      var id=info.Volume+":"+info.IndexHigh+":"+info.IndexLow;
      if(expected!=null&&id!=expected){handle.Dispose();throw new IOException("FILE_IDENTITY_CHANGED");}
      return new FilePin(path,directory,handle,id);
    }
    static byte[] HandleSecurity(FilePin pin){
      IntPtr owner,group,dacl,sacl,descriptor;uint status=GetSecurityInfo(pin.Handle,1,5,out owner,out group,out dacl,out sacl,out descriptor);
      if(status!=0)throw new IOException("SETUP_SECURITY_READ",new System.ComponentModel.Win32Exception((int)status));
      try{uint length=GetSecurityDescriptorLength(descriptor);if(length<20||length>65536)throw new IOException("SETUP_SECURITY_SIZE");var bytes=new byte[(int)length];Marshal.Copy(descriptor,bytes,0,bytes.Length);return bytes;}finally{if(descriptor!=IntPtr.Zero)LocalFree(descriptor);}
    }
    // Only the already-authenticated client uses these fixed staging helpers.
    // Input may have the elevated token's Administrators default owner. Output
    // must always have the real User SID and exactly three non-inheriting ACEs.
    internal static byte[] UserStageDescriptor(string sid){
      var user=new SecurityIdentifier(sid);if(user.IsWellKnown(WellKnownSidType.LocalSystemSid)||user.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid)||user.IsWellKnown(WellKnownSidType.AnonymousSid))throw new IOException("SETUP_STAGE_USER");
      var acl=new RawAcl(GenericAcl.AclRevision,3);foreach(string value in new[]{sid,SystemSid,Admins})acl.InsertAce(acl.Count,new CommonAce(AceFlags.None,AceQualifier.AccessAllowed,(int)FileSystemRights.FullControl,new SecurityIdentifier(value),false,null));
      var descriptor=new RawSecurityDescriptor(ControlFlags.SelfRelative|ControlFlags.DiscretionaryAclPresent|ControlFlags.DiscretionaryAclProtected,user,null,null,acl);var bytes=new byte[descriptor.BinaryLength];descriptor.GetBinaryForm(bytes,0);return bytes;
    }
    internal static void ValidateUserStageSecurity(byte[] bytes,string sid,bool final){
      var descriptor=new RawSecurityDescriptor(bytes,0);string owner=descriptor.Owner==null?null:descriptor.Owner.Value;
      if(owner!=sid&&(final||owner!=Admins))throw new IOException("SETUP_STAGE_OWNER");
      if(!final)return;
      var acl=descriptor.DiscretionaryAcl;if((descriptor.ControlFlags&ControlFlags.DiscretionaryAclProtected)==0||acl==null||acl.Count!=3)throw new IOException("SETUP_STAGE_ACL");var expected=new HashSet<string>(new[]{sid,SystemSid,Admins},StringComparer.Ordinal);
      foreach(GenericAce raw in acl){var ace=raw as CommonAce;if(ace==null||ace.AceFlags!=AceFlags.None||ace.AceQualifier!=AceQualifier.AccessAllowed||ace.IsCallback||ace.AccessMask!=(int)FileSystemRights.FullControl||!expected.Remove(ace.SecurityIdentifier.Value))throw new IOException("SETUP_STAGE_ACL");}
      if(expected.Count!=0)throw new IOException("SETUP_STAGE_ACL");
    }
    static void ClaimUserStage(FilePin pin,string sid){
      ValidateUserStageSecurity(HandleSecurity(pin),sid,false);var descriptor=new RawSecurityDescriptor(UserStageDescriptor(sid),0);var owner=new byte[descriptor.Owner.BinaryLength];descriptor.Owner.GetBinaryForm(owner,0);var acl=new byte[descriptor.DiscretionaryAcl.BinaryLength];descriptor.DiscretionaryAcl.GetBinaryForm(acl,0);IntPtr ownerMemory=IntPtr.Zero,aclMemory=IntPtr.Zero;
      try{ownerMemory=Marshal.AllocHGlobal(owner.Length);aclMemory=Marshal.AllocHGlobal(acl.Length);Marshal.Copy(owner,0,ownerMemory,owner.Length);Marshal.Copy(acl,0,aclMemory,acl.Length);uint status=SetSecurityInfo(pin.Handle,1,0x80000005u,ownerMemory,IntPtr.Zero,aclMemory,IntPtr.Zero);if(status!=0)throw new IOException("SETUP_SECURITY_WRITE",new System.ComponentModel.Win32Exception((int)status));}finally{if(ownerMemory!=IntPtr.Zero)Marshal.FreeHGlobal(ownerMemory);if(aclMemory!=IntPtr.Zero)Marshal.FreeHGlobal(aclMemory);}
      ValidateUserStageSecurity(HandleSecurity(pin),sid,true);
    }
    internal static void ValidateSetupStagePath(string directory,string knownRoot){
      directory=Full(directory);knownRoot=Full(knownRoot);string container=System.IO.Path.GetDirectoryName(directory);
      if(!SamePath(System.IO.Path.GetDirectoryName(container),knownRoot)||!SamePath(container,System.IO.Path.Combine(knownRoot,"tun"))||!System.Text.RegularExpressions.Regex.IsMatch(System.IO.Path.GetFileName(directory),"^service-setup-[A-Za-z0-9]+$",System.Text.RegularExpressions.RegexOptions.CultureInvariant))throw new IOException("SETUP_STAGE_PATH");
    }
    static void EmptySetupStage(string directory,string receipt){var entries=Directory.EnumerateFileSystemEntries(directory).Take(2).ToArray();if(entries.Length!=1||!SamePath(entries[0],receipt)||new FileInfo(receipt).Length!=0)throw new IOException("SETUP_STAGE_NOT_EMPTY");}
    internal static string PrepareUserStage(string directory,string knownRoot,string sid){
      ValidateSetupStagePath(directory,knownRoot);string container=System.IO.Path.Combine(knownRoot,"tun"),receipt=System.IO.Path.Combine(directory,"setup-state.json");var ancestors=Ancestors(knownRoot);
      try{
        // SetSecurityInfo does not propagate ACEs to existing children when
        // the handle was opened with MAXIMUM_ALLOWED (documented API rule).
        // Keep no-delete sharing and mutate only these three retained handles.
        using(var root=PinAccess(knownRoot,true,null,0x80020000u))using(var tun=PinAccess(container,true,null,0x02000000u))using(var stage=PinAccess(directory,true,null,0x02000000u))using(var file=PinAccess(receipt,false,null,0x02000000u)){
          var rootSecurity=new RawSecurityDescriptor(HandleSecurity(root),0);if(rootSecurity.Owner==null||rootSecurity.Owner.Value!=sid)throw new IOException("SETUP_STAGE_OWNER");
          // Validate every object and the exact fresh shape before the first
          // mutation. Retained no-delete pins prevent path substitution; the
          // empty receipt pin also denies concurrent writes and extra links.
          foreach(var pin in new[]{tun,stage,file})ValidateUserStageSecurity(HandleSecurity(pin),sid,false);EmptySetupStage(directory,receipt);
          foreach(var pin in new[]{tun,stage,file})ClaimUserStage(pin,sid);
          EmptySetupStage(directory,receipt);foreach(var pin in new[]{tun,stage,file}){FileInformation info;if(!GetFileInformationByHandle(pin.Handle,out info)||(info.Attr&0x400)!=0||((info.Attr&0x10)!=0)!=pin.Directory||(!pin.Directory&&(info.Links!=1||info.SizeHigh!=0||info.SizeLow!=0))||info.Volume+":"+info.IndexHigh+":"+info.IndexLow!=pin.Identity)throw new IOException("SETUP_STAGE_IDENTITY_CHANGED");ValidateUserStageSecurity(HandleSecurity(pin),sid,true);}
          return file.Identity;
        }
      }finally{Dispose(ancestors);}
    }
    public static List<IDisposable> Ancestors(string path) {
      string full=Full(path),cursor=System.IO.Path.GetPathRoot(full);var pins=new List<IDisposable>();
      try{foreach(var piece in full.Substring(cursor.Length).Split('\\')){if(piece.Length==0)continue;cursor=System.IO.Path.Combine(cursor,piece);pins.Add(Pin(cursor,true,null));}return pins;}catch{Dispose(pins);throw;}
    }
    public static void Dispose(IEnumerable<IDisposable> values){foreach(var value in values)try{value.Dispose();}catch{}}
    public static string Hash(string path){using(var p=Pin(path,false,null))using(var stream=new FileStream(p.Handle,FileAccess.Read))using(var hash=SHA256.Create())return Hex(hash.ComputeHash(stream));}
    public static string HashBytes(byte[] bytes){using(var hash=SHA256.Create())return Hex(hash.ComputeHash(bytes));}
    public static string Hex(byte[] bytes){return BitConverter.ToString(bytes).Replace("-","").ToLowerInvariant();}
    public static string SidHash(string sid){return HashBytes(Encoding.UTF8.GetBytes(sid)).Substring(0,16);}
    public static string RandomHex(int bytes){var b=new byte[bytes];using(var random=RandomNumberGenerator.Create())random.GetBytes(b);return Hex(b);}
    internal static void CloseKernelHandle(IntPtr handle){if(handle!=IntPtr.Zero)CloseHandle(handle);}
    static IOException NativeFailure(string code){int native=Marshal.GetLastWin32Error();return new IOException(code,new System.ComponentModel.Win32Exception(native));}
    internal static SortedDictionary<string,string> CaptureEnvironment(System.Collections.IDictionary source){
      var values=new SortedDictionary<string,string>(StringComparer.OrdinalIgnoreCase);foreach(System.Collections.DictionaryEntry entry in source){string key=entry.Key as string,value=entry.Value as string;if(key!=null&&value!=null&&!new[]{"HTTP_PROXY","HTTPS_PROXY","ALL_PROXY","SKIP_SYSTEM_IPV6_CHECK"}.Contains(key,StringComparer.OrdinalIgnoreCase))values[key]=value;}
      // Our fixed profile requires IPv6 capture even on an IPv4-only underlay.
      // The pinned parser otherwise removes the explicit TUN IPv6 address.
      // This is a child-only constant; ambient values and OS settings are unused.
      values["SKIP_SYSTEM_IPV6_CHECK"]="1";return values;
    }
    static IntPtr NewKillOnCloseJob(){IntPtr job=CreateJobObject(IntPtr.Zero,null);if(job==IntPtr.Zero)throw NativeFailure("CAPTURE_JOB_CREATE");IntPtr limits=Marshal.AllocHGlobal(144);try{for(int i=0;i<144;i++)Marshal.WriteByte(limits,i,0);Marshal.WriteInt32(limits,16,0x2000);if(!SetInformationJobObject(job,9,limits,144))throw NativeFailure("CAPTURE_JOB_LIMITS");return job;}catch{CloseHandle(job);throw;}finally{Marshal.FreeHGlobal(limits);}}
    public static void BindBrokerLifetime(){if(brokerLifetimeJob!=IntPtr.Zero)return;var job=NewKillOnCloseJob();using(var self=System.Diagnostics.Process.GetCurrentProcess()){if(!AssignProcessToJobObject(job,self.Handle)){CloseHandle(job);throw new IOException("BROKER_LIFETIME_JOB_ASSIGN");}}brokerLifetimeJob=job;}
    public static CaptureChild StartCapture(string image,string directory,string profile,Action<ProcessPin> beforeResume){
      image=Full(image);directory=Full(directory);profile=Full(profile);if(!SamePath(System.IO.Path.GetDirectoryName(profile),directory)||new[]{image,directory,profile}.Any(s=>s.IndexOf('"')>=0))throw new IOException("CAPTURE_FIXED_PATH");
      var result=new CaptureChild();IntPtr environment=IntPtr.Zero;ProcessInformation created=new ProcessInformation();bool resumed=false;
      try{
        if(brokerLifetimeJob==IntPtr.Zero)throw new IOException("BROKER_LIFETIME_NOT_BOUND");result.Job=NewKillOnCloseJob();
        var values=CaptureEnvironment(Environment.GetEnvironmentVariables());
        environment=Marshal.StringToHGlobalUni(String.Join("\0",values.Select(pair=>pair.Key+"="+pair.Value))+"\0\0");var startup=new StartupInfo{cb=Marshal.SizeOf(typeof(StartupInfo))};
        string command="\""+image+"\" -d \""+directory+"\" -f \""+profile+"\"";
        if(!CreateProcess(image,new StringBuilder(command),IntPtr.Zero,IntPtr.Zero,false,0x08000404u,environment,directory,ref startup,out created))throw NativeFailure("CAPTURE_CREATE_SUSPENDED");
        if(!AssignProcessToJobObject(result.Job,created.process))throw NativeFailure("CAPTURE_JOB_ASSIGN");
        result.Process=Process((int)created.pid);if(!SamePath(result.Process.Image,image)||ParentPid(result.Process.Process)!=System.Diagnostics.Process.GetCurrentProcess().Id)throw new IOException("CAPTURE_PROCESS_IDENTITY");
        beforeResume(result.Process);if(ResumeThread(created.thread)==UInt32.MaxValue)throw NativeFailure("CAPTURE_RESUME_FAILED");resumed=true;return result;
      }catch{if(created.process!=IntPtr.Zero&&!resumed)TerminateProcess(created.process,1);result.Dispose();throw;}
      finally{if(environment!=IntPtr.Zero)Marshal.FreeHGlobal(environment);if(created.thread!=IntPtr.Zero)CloseHandle(created.thread);if(created.process!=IntPtr.Zero)CloseHandle(created.process);}
    }
    public static void AdminOnly(string path,bool directory) {
      FileSystemSecurity security=directory?(FileSystemSecurity)new DirectoryInfo(path).GetAccessControl():(FileSystemSecurity)new FileInfo(path).GetAccessControl();
      var owner=security.GetOwner(typeof(SecurityIdentifier)).Value;
      if((owner!=Admins&&owner!=SystemSid)||!security.AreAccessRulesProtected)throw new IOException("UNTRUSTED_ADMIN_OWNER");
      foreach(FileSystemAccessRule rule in security.GetAccessRules(true,true,typeof(SecurityIdentifier)))if(rule.AccessControlType==AccessControlType.Allow&&rule.IdentityReference.Value!=Admins&&rule.IdentityReference.Value!=SystemSid)throw new IOException("UNTRUSTED_ADMIN_ACL");
    }
    public static void TrustedInstalled(string path,bool directory) {
      using(var pin=Pin(path,directory,null)){}
      FileSystemSecurity security=directory?(FileSystemSecurity)new DirectoryInfo(path).GetAccessControl():(FileSystemSecurity)new FileInfo(path).GetAccessControl();
      string owner=security.GetOwner(typeof(SecurityIdentifier)).Value;
      if(owner!=Admins&&owner!=SystemSid&&owner!=Installer)throw new IOException("INSTALLED_OWNER_UNTRUSTED");
      const FileSystemRights writes=FileSystemRights.Write|FileSystemRights.Delete|FileSystemRights.DeleteSubdirectoriesAndFiles|FileSystemRights.ChangePermissions|FileSystemRights.TakeOwnership;
      foreach(FileSystemAccessRule rule in security.GetAccessRules(true,true,typeof(SecurityIdentifier))) {
        if(rule.AccessControlType!=AccessControlType.Allow||(rule.PropagationFlags&PropagationFlags.InheritOnly)!=0)continue;
        string sid=rule.IdentityReference.Value;
        if(sid!=Admins&&sid!=SystemSid&&sid!=Installer&&(rule.FileSystemRights&writes)!=0)throw new IOException("INSTALLED_WRITABLE_BY_USER");
      }
    }
    public static void MakeAdminDirectory(string path) {
      path=Full(path);if(!Directory.Exists(path)){
        var security=new DirectorySecurity();security.SetOwner(new SecurityIdentifier(Admins));security.SetAccessRuleProtection(true,false);
        foreach(var sid in new[]{Admins,SystemSid})security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(sid),FileSystemRights.FullControl,InheritanceFlags.ContainerInherit|InheritanceFlags.ObjectInherit,PropagationFlags.None,AccessControlType.Allow));
        Directory.CreateDirectory(path,security);
      }
      using(var p=Pin(path,true,null)){}AdminOnly(path,true);
    }
    public static void WriteAdmin(string path,byte[] bytes,bool replace) {
      string parent=System.IO.Path.GetDirectoryName(Full(path));AdminOnly(parent,true);
      string temp=System.IO.Path.Combine(parent,RandomHex(16)+".tmp");
      var security=new FileSecurity();security.SetOwner(new SecurityIdentifier(Admins));security.SetAccessRuleProtection(true,false);
      foreach(var sid in new[]{Admins,SystemSid})security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(sid),FileSystemRights.FullControl,AccessControlType.Allow));
      using(var file=new FileStream(temp,FileMode.CreateNew,FileSystemRights.FullControl,FileShare.None,4096,FileOptions.None,security)){file.Write(bytes,0,bytes.Length);file.Flush(true);}
      if(File.Exists(path)){if(!replace)throw new IOException("OWNED_FILE_EXISTS");using(var pin=Pin(path,false,null)){}AdminOnly(path,false);File.Replace(temp,path,null);}else File.Move(temp,path);
      AdminOnly(path,false);
    }
    public static string ProcessSid(Process process) {
      IntPtr token;if(!OpenProcessToken(process.Handle,8,out token))throw new IOException("PROCESS_OWNER_UNAVAILABLE");
      try{int size;GetTokenInformation(token,1,IntPtr.Zero,0,out size);if(size<8||size>65536)throw new IOException("PROCESS_OWNER_UNAVAILABLE");var data=Marshal.AllocHGlobal(size);try{if(!GetTokenInformation(token,1,data,size,out size))throw new IOException("PROCESS_OWNER_UNAVAILABLE");return new SecurityIdentifier(Marshal.ReadIntPtr(data)).Value;}finally{Marshal.FreeHGlobal(data);}}finally{CloseHandle(token);}
    }
    public static ProcessPin Process(int pid) {
      if(pid<1)throw new IOException("PROCESS_ID");Process process=null;
      try{process=System.Diagnostics.Process.GetProcessById(pid);if(process.HasExited)throw new IOException("PROCESS_EXITED");return new ProcessPin(process,ProcessImage(process),ProcessSid(process));}catch{if(process!=null)process.Dispose();throw;}
    }
    // A CREATE_SUSPENDED child's loader module list is not initialized yet.
    // Query the image through its retained kernel handle, never MainModule/PEB.
    static string ProcessImage(Process process){var image=new StringBuilder(2049);uint characters=2049;if(!QueryFullProcessImageName(process.Handle,0,image,ref characters))throw NativeFailure("PROCESS_IMAGE_UNAVAILABLE");return ValidateProcessImage(image.ToString(),characters);}
    internal static string ValidateProcessImage(string image,uint characters){if(image==null||characters<3||characters>2048||image.Length!=characters)throw new IOException("PROCESS_IMAGE_INVALID");return Full(image);}
    public static int ParentPid(Process process) {BasicProcess info;int length;if(NtQueryInformationProcess(process.Handle,0,out info,Marshal.SizeOf(typeof(BasicProcess)),out length)!=0)throw new IOException("PARENT_QUERY_FAILED");long value=info.Parent.ToInt64();if(value<1||value>Int32.MaxValue)throw new IOException("PARENT_QUERY_FAILED");return (int)value;}
    public static void MatchProcess(ProcessPin process,int pid,string ticks,string image,string sid) {long birth;if(!Int64.TryParse(ticks,NumberStyles.None,CultureInfo.InvariantCulture,out birth)||!process.Alive||process.Pid!=pid||process.Ticks!=birth||!SamePath(process.Image,image)||process.Sid!=sid)throw new IOException("PROCESS_IDENTITY_CHANGED");}
    public static List<TcpOwner> Listeners() {
      var rows=new List<TcpOwner>();foreach(uint family in new uint[]{2,23}){
        uint bytes=0;uint error=GetExtendedTcpTable(IntPtr.Zero,ref bytes,false,family,3,0);
        if(error!=122||bytes<4||bytes>16*1024*1024)throw new IOException("TCP_OWNER_QUERY_FAILED");var buffer=Marshal.AllocHGlobal((int)bytes);
        try{if(GetExtendedTcpTable(buffer,ref bytes,false,family,3,0)!=0)throw new IOException("TCP_OWNER_QUERY_FAILED");int count=Marshal.ReadInt32(buffer),stride=family==2?24:56;if(count<0||4L+(long)count*stride>bytes)throw new IOException("TCP_OWNER_TABLE_INVALID");
          for(int i=0;i<count;i++){int at=4+i*stride;var row=new byte[stride];Marshal.Copy(IntPtr.Add(buffer,at),row,0,stride);int portAt=family==2?8:20,pidAt=family==2?20:52;var address=new byte[family==2?4:16];Buffer.BlockCopy(row,family==2?4:0,address,0,address.Length);rows.Add(new TcpOwner{Address=new IPAddress(address).ToString(),Port=(row[portAt]<<8)|row[portAt+1],Pid=BitConverter.ToInt32(row,pidAt)});}
        }finally{Marshal.FreeHGlobal(buffer);}
      }return rows;
    }
    public static void LoopbackOwner(int port,int pid) {var rows=Listeners().Where(r=>r.Port==port).ToArray();if(rows.Length==0||rows.Any(r=>r.Pid!=pid||(r.Address!="127.0.0.1"&&r.Address!="::1")))throw new IOException("BACKEND_PORT_OWNER_OR_SCOPE");}
    static string SockAddress(byte[] row,int start){ushort family=BitConverter.ToUInt16(row,start);int offset=family==2?4:family==23?8:-1;if(offset<0)throw new IOException("ROUTE_ADDRESS_FAMILY");var bytes=new byte[family==2?4:16];Buffer.BlockCopy(row,start+offset,bytes,0,bytes.Length);return new IPAddress(bytes).ToString();}
    public static NetworkObservation ObserveNetwork() {
      var routes=new List<RouteObservation>();IntPtr table;uint status=GetIpForwardTable2(0,out table);if(status!=0||table==IntPtr.Zero)throw new IOException("ROUTE_OBSERVATION_UNAVAILABLE");
      try{int count=Marshal.ReadInt32(table);if(count<0||count>100000)throw new IOException("ROUTE_OBSERVATION_BOUND");for(int i=0;i<count;i++){var row=new byte[104];Marshal.Copy(IntPtr.Add(table,8+i*104),row,0,row.Length);int family=BitConverter.ToUInt16(row,12),index=BitConverter.ToInt32(row,8),prefix=row[40];if((family!=2&&family!=23)||prefix>(family==2?32:128)||index<1)throw new IOException("ROUTE_OBSERVATION_SCHEMA");ulong luid=BitConverter.ToUInt64(row,0);uint metric=BitConverter.ToUInt32(row,84);string destination=SockAddress(row,12),hop=SockAddress(row,44);string key=family+"|"+index+"|"+luid.ToString("x16")+"|"+destination+"/"+prefix+"|"+hop+"|"+metric+"|"+BitConverter.ToUInt32(row,88);routes.Add(new RouteObservation{Family=family,Index=index,Luid=luid,Metric=metric,PrefixLength=prefix,Destination=destination,NextHop=hop,Key=key});}}finally{FreeMibTable(table);}
      var dns=new Dictionary<string,string[]>(StringComparer.OrdinalIgnoreCase);var adapters=new List<AdapterObservation>();
      foreach(var item in NetworkInterface.GetAllNetworkInterfaces()){
        var properties=item.GetIPProperties();var indices=new List<int>();try{var v4=properties.GetIPv4Properties();if(v4!=null)indices.Add(v4.Index);}catch(NetworkInformationException){}try{var v6=properties.GetIPv6Properties();if(v6!=null)indices.Add(v6.Index);}catch(NetworkInformationException){}
        dns.Add(item.Id,properties.DnsAddresses.Select(v=>v.ToString()).OrderBy(v=>v,StringComparer.Ordinal).ToArray());
        var luids=new List<ulong>();foreach(int index in indices.Distinct()){ulong luid;if(index>0&&ConvertInterfaceIndexToLuid((uint)index,out luid)==0)luids.Add(luid);}
        adapters.Add(new AdapterObservation{Id=item.Id,Name=item.Name,Indices=indices.Distinct().ToArray(),Luids=luids.Distinct().ToArray(),Up=item.OperationalStatus==OperationalStatus.Up,UnsupportedTunnel=item.NetworkInterfaceType==NetworkInterfaceType.Loopback||item.NetworkInterfaceType==NetworkInterfaceType.Tunnel});
      }
      return new NetworkObservation{DefaultRoutes=routes.Where(r=>r.PrefixLength==0).Select(r=>r.Key).OrderBy(v=>v,StringComparer.Ordinal).ToArray(),Dns=dns,Routes=routes,Adapters=adapters};
    }
    public static UnderlayObservation ObserveUnderlay(){var observation=ObserveNetwork();foreach(var route in observation.Routes.Where(r=>r.PrefixLength==0)){var row=new IpInterfaceRow{Family=(ushort)route.Family,Luid=route.Luid,Index=(uint)route.Index};if(GetIpInterfaceEntry(ref row)==0&&row.Family==route.Family&&row.Luid==route.Luid&&row.Index==route.Index){route.InterfaceMetric=row.Metric;route.InterfaceMetricVerified=true;route.InterfaceConnected=row.Connected!=0;route.DefaultRoutesDisabled=row.DisableDefaultRoutes!=0;}}return SelectUnderlay(observation,new string[0],new ulong[0]);}
    public static UnderlayObservation SelectUnderlay(NetworkObservation observation,IEnumerable<string> ownedGuids,IEnumerable<ulong> ownedLuids){
      var excludedGuids=new HashSet<string>(ownedGuids??new string[0],StringComparer.OrdinalIgnoreCase);var excludedLuids=new HashSet<ulong>(ownedLuids??new ulong[0]);
      foreach(var adapter in observation.Adapters.Where(a=>a.Name!=null&&System.Text.RegularExpressions.Regex.IsMatch(a.Name,"^AP-TUN-[a-f0-9]{12}$",System.Text.RegularExpressions.RegexOptions.CultureInvariant))){excludedGuids.Add(adapter.Id);foreach(ulong luid in adapter.Luids)excludedLuids.Add(luid);}
      var choices=new List<UnderlayObservation>();foreach(var route in observation.Routes){if(route.PrefixLength!=0||!(route.Family==2&&route.Destination=="0.0.0.0"||route.Family==23&&route.Destination=="::")||route.Luid==0||!route.InterfaceMetricVerified||!route.InterfaceConnected||route.DefaultRoutesDisabled||excludedLuids.Contains(route.Luid))continue;
        var matches=observation.Adapters.Where(a=>a.Up&&!a.UnsupportedTunnel&&!excludedGuids.Contains(a.Id)&&a.Indices.Contains(route.Index)&&a.Luids.Contains(route.Luid)).ToArray();if(matches.Length!=1)continue;var adapter=matches[0];Guid id;if(!Guid.TryParse(adapter.Id,out id)||String.IsNullOrEmpty(adapter.Name)||adapter.Name.Length>256||adapter.Name.Any(c=>Char.IsControl(c)))continue;
        choices.Add(new UnderlayObservation{InterfaceName=adapter.Name,InterfaceGuid=id.ToString("D"),InterfaceIndex=route.Index,Family=route.Family,Luid=route.Luid,TotalMetric=(ulong)route.Metric+route.InterfaceMetric});
      }
      // A single native interface-name binds both families. Prefer the best
      // usable IPv4 default when present; IPv6-only hosts use their IPv6 default.
      var v4=choices.Where(c=>c.Family==2).ToArray();var ordered=(v4.Length>0?v4:choices.ToArray()).OrderBy(c=>c.TotalMetric).ThenBy(c=>c.InterfaceIndex).ThenBy(c=>c.Luid).ToArray();if(ordered.Length==0)throw new IOException("UNDERLAY_DEFAULT_NOT_VERIFIED");return ordered[0];
    }
    public static bool SameBaseline(NetworkObservation current,Dictionary<string,object> baseline){
      object routesRaw,dnsRaw;if(baseline==null||!baseline.TryGetValue("defaultRoutes",out routesRaw)||!baseline.TryGetValue("dns",out dnsRaw))throw new IOException("BASELINE_SCHEMA");
      var oldRoutes=routesRaw as object[];var oldDns=dnsRaw as Dictionary<string,object>;if(oldRoutes==null||oldDns==null)throw new IOException("BASELINE_SCHEMA");
      if(!current.DefaultRoutes.SequenceEqual(oldRoutes.Select(v=>v as string).OrderBy(v=>v,StringComparer.Ordinal)))return false;
      if(current.Dns.Count!=oldDns.Count)return false;
      foreach(var entry in current.Dns){object previous;if(!oldDns.TryGetValue(entry.Key,out previous))return false;var addresses=previous as object[];if(addresses==null||!entry.Value.SequenceEqual(addresses.Select(v=>v as string).OrderBy(v=>v,StringComparer.Ordinal)))return false;}
      return true;
    }
  }
}
