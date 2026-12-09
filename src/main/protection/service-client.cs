using System;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Linq;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

public static class AutopilotProtectionClient {
  [StructLayout(LayoutKind.Sequential)] struct FileInfo { public uint Attr,C1,C2,A1,A2,W1,W2,Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow; }
  [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle file,out FileInfo info);
  [StructLayout(LayoutKind.Sequential)] struct BasicProcess {public IntPtr ExitStatus,Peb,Affinity,Priority,Id,Parent;}
  [StructLayout(LayoutKind.Sequential)] struct FileLock {public IntPtr Internal,InternalHigh;public uint Offset,OffsetHigh;public IntPtr Event;}
  [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr process,int kind,out BasicProcess info,int size,out int length);
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool GetTokenInformation(IntPtr token,int kind,IntPtr data,int size,out int needed);
  [DllImport("advapi32.dll")] static extern uint GetSecurityInfo(SafeFileHandle handle,int kind,uint information,out IntPtr owner,out IntPtr group,out IntPtr dacl,out IntPtr sacl,out IntPtr descriptor);
  [DllImport("advapi32.dll")] static extern uint GetSecurityDescriptorLength(IntPtr descriptor);
  [DllImport("advapi32.dll")] static extern uint SetSecurityInfo(SafeFileHandle handle,int kind,uint information,IntPtr owner,IntPtr group,IntPtr dacl,IntPtr sacl);
  [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr memory);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool LockFileEx(SafeFileHandle handle,uint flags,uint reserved,uint low,uint high,ref FileLock state);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool UnlockFileEx(SafeFileHandle handle,uint reserved,uint low,uint high,ref FileLock state);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool ReadFile(SafeFileHandle handle,byte[] bytes,int count,out int read,IntPtr overlapped);
  const string Admins="S-1-5-32-544",SystemSid="S-1-5-18";
  sealed class StagePin : IDisposable {
    public string Path,Identity;public bool Directory,Locked;public SafeFileHandle Handle;
    public void Dispose(){if(Handle!=null){if(Locked){var state=new FileLock();UnlockFileEx(Handle,0,UInt32.MaxValue,UInt32.MaxValue,ref state);}Handle.Dispose();Handle=null;}}
  }
  sealed class StageFile {public string Name,Key,Hash;public int Size;public StageFile(string name,string key,int size,string hash){Name=name;Key=key;Size=size;Hash=hash;}}
  static IOException StageFailure(string code){return new IOException(code,new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error()));}
  static string Full(string path){if(String.IsNullOrEmpty(path)||path.Length>2048||path.IndexOf('\0')>=0||path.StartsWith("\\\\",StringComparison.Ordinal)||path.IndexOf(':')!=1)throw new IOException("SERVICE_STAGE_PATH");string full=System.IO.Path.GetFullPath(path);if(!String.Equals(path,full,StringComparison.OrdinalIgnoreCase))throw new IOException("SERVICE_STAGE_PATH");return full.TrimEnd('\\');}
  static FileInfo Info(StagePin pin){FileInfo info;if(!GetFileInformationByHandle(pin.Handle,out info)||(info.Attr&0x400)!=0||((info.Attr&0x10)!=0)!=pin.Directory||(!pin.Directory&&info.Links!=1))throw new IOException("SERVICE_STAGE_FILE");if(pin.Identity!=null&&pin.Identity!=info.Volume+":"+info.IndexHigh+":"+info.IndexLow)throw new IOException("SERVICE_STAGE_IDENTITY");return info;}
  static StagePin PinStage(string path,bool directory,bool writable,string expected=null){var pin=new StagePin{Path=Full(path),Directory=directory};try{pin.Handle=CreateFile(pin.Path,writable?0x02000000u:0x80020000u,3,IntPtr.Zero,3,directory?0x02200000u:0x00200000u,IntPtr.Zero);if(pin.Handle.IsInvalid)throw StageFailure("SERVICE_STAGE_OPEN");var info=Info(pin);pin.Identity=info.Volume+":"+info.IndexHigh+":"+info.IndexLow;if(expected!=null&&pin.Identity!=expected)throw new IOException("SERVICE_STAGE_IDENTITY");if(!directory&&writable){var state=new FileLock();if(!LockFileEx(pin.Handle,3,0,UInt32.MaxValue,UInt32.MaxValue,ref state))throw StageFailure("SERVICE_STAGE_LOCK");pin.Locked=true;}return pin;}catch{pin.Dispose();throw;}}
  static byte[] Security(StagePin pin){IntPtr owner,group,dacl,sacl,descriptor;uint status=GetSecurityInfo(pin.Handle,1,5,out owner,out group,out dacl,out sacl,out descriptor);if(status!=0)throw new IOException("SERVICE_STAGE_SECURITY_READ",new System.ComponentModel.Win32Exception((int)status));try{uint size=GetSecurityDescriptorLength(descriptor);if(size<20||size>65536)throw new IOException("SERVICE_STAGE_SECURITY_SIZE");var bytes=new byte[(int)size];Marshal.Copy(descriptor,bytes,0,bytes.Length);return bytes;}finally{if(descriptor!=IntPtr.Zero)LocalFree(descriptor);}}
  internal static byte[] StageDescriptor(string sid){var user=new SecurityIdentifier(sid);var acl=new RawAcl(GenericAcl.AclRevision,3);foreach(string value in new[]{sid,SystemSid,Admins})acl.InsertAce(acl.Count,new CommonAce(AceFlags.None,AceQualifier.AccessAllowed,(int)FileSystemRights.FullControl,new SecurityIdentifier(value),false,null));var valueDescriptor=new RawSecurityDescriptor(ControlFlags.SelfRelative|ControlFlags.DiscretionaryAclPresent|ControlFlags.DiscretionaryAclProtected,user,null,null,acl);var bytes=new byte[valueDescriptor.BinaryLength];valueDescriptor.GetBinaryForm(bytes,0);return bytes;}
  internal static void ValidateStageSecurity(byte[] bytes,string sid,bool final){var value=new RawSecurityDescriptor(bytes,0);string owner=value.Owner==null?null:value.Owner.Value;if(owner!=sid&&(final||owner!=Admins))throw new IOException("SERVICE_STAGE_OWNER");if(!final)return;var acl=value.DiscretionaryAcl;if((value.ControlFlags&ControlFlags.DiscretionaryAclProtected)==0||acl==null||acl.Count!=3)throw new IOException("SERVICE_STAGE_ACL");var expected=new HashSet<string>(new[]{sid,SystemSid,Admins},StringComparer.Ordinal);foreach(GenericAce raw in acl){var ace=raw as CommonAce;if(ace==null||ace.AceFlags!=AceFlags.None||ace.AceQualifier!=AceQualifier.AccessAllowed||ace.IsCallback||ace.AccessMask!=(int)FileSystemRights.FullControl||!expected.Remove(ace.SecurityIdentifier.Value))throw new IOException("SERVICE_STAGE_ACL");}if(expected.Count!=0)throw new IOException("SERVICE_STAGE_ACL");}
  internal static bool NeedsStageNormalization(byte[] bytes,string sid){ValidateStageSecurity(bytes,sid,false);try{ValidateStageSecurity(bytes,sid,true);return false;}catch(IOException error){if(error.Message!="SERVICE_STAGE_OWNER"&&error.Message!="SERVICE_STAGE_ACL")throw;return true;}}
  internal static bool DeferSetupContainerNormalization(byte[] bytes,string sid,bool setup){ValidateStageSecurity(bytes,sid,false);return setup&&new RawSecurityDescriptor(bytes,0).Owner.Value==sid&&NeedsStageNormalization(bytes,sid);}
  internal static void ValidateUserContainerOwner(byte[] bytes,string sid){var descriptor=new RawSecurityDescriptor(bytes,0);if(descriptor.Owner==null||descriptor.Owner.Value!=sid)throw new IOException("SERVICE_STAGE_OWNER");}
  static void Claim(StagePin pin,string sid){ValidateStageSecurity(Security(pin),sid,false);var descriptor=new RawSecurityDescriptor(StageDescriptor(sid),0);var owner=new byte[descriptor.Owner.BinaryLength];descriptor.Owner.GetBinaryForm(owner,0);var acl=new byte[descriptor.DiscretionaryAcl.BinaryLength];descriptor.DiscretionaryAcl.GetBinaryForm(acl,0);IntPtr ownerMemory=IntPtr.Zero,aclMemory=IntPtr.Zero;try{ownerMemory=Marshal.AllocHGlobal(owner.Length);aclMemory=Marshal.AllocHGlobal(acl.Length);Marshal.Copy(owner,0,ownerMemory,owner.Length);Marshal.Copy(acl,0,aclMemory,acl.Length);uint status=SetSecurityInfo(pin.Handle,1,0x80000005u,ownerMemory,IntPtr.Zero,aclMemory,IntPtr.Zero);if(status!=0)throw new IOException("SERVICE_STAGE_SECURITY_WRITE",new System.ComponentModel.Win32Exception((int)status));}finally{if(ownerMemory!=IntPtr.Zero)Marshal.FreeHGlobal(ownerMemory);if(aclMemory!=IntPtr.Zero)Marshal.FreeHGlobal(aclMemory);}ValidateStageSecurity(Security(pin),sid,true);}
  static string ProcessSid(Process process){IntPtr token;if(!OpenProcessToken(process.Handle,8,out token))throw StageFailure("SERVICE_STAGE_PARENT");try{int size;GetTokenInformation(token,1,IntPtr.Zero,0,out size);if(size<8||size>65536)throw new IOException("SERVICE_STAGE_PARENT");IntPtr data=Marshal.AllocHGlobal(size);try{if(!GetTokenInformation(token,1,data,size,out size))throw StageFailure("SERVICE_STAGE_PARENT");return new SecurityIdentifier(Marshal.ReadIntPtr(data)).Value;}finally{Marshal.FreeHGlobal(data);}}finally{CloseHandle(token);}}
  internal static void ValidateStagePath(string directory,string root,bool setup){directory=Full(directory);root=Full(root);string container=System.IO.Path.Combine(root,"protection");if(!String.Equals(System.IO.Path.GetDirectoryName(directory),container,StringComparison.OrdinalIgnoreCase)||!System.Text.RegularExpressions.Regex.IsMatch(System.IO.Path.GetFileName(directory),setup?"^service-setup-[A-Za-z0-9]+$":"^protection-[A-Za-z0-9]+$",System.Text.RegularExpressions.RegexOptions.CultureInvariant))throw new IOException("SERVICE_STAGE_PATH");}
  static void Shape(string directory,StageFile[] files){var names=Directory.EnumerateFileSystemEntries(directory).Take(files.Length+1).Select(System.IO.Path.GetFileName).ToArray();if(names.Length!=files.Length||files.Any(file=>names.Count(name=>String.Equals(name,file.Name,StringComparison.OrdinalIgnoreCase))!=1))throw new IOException("SERVICE_STAGE_SHAPE");}
  internal static void ValidatePayload(byte[] bytes,int size,string hash){if(bytes.Length!=size)throw new IOException("SERVICE_STAGE_CONTENT");if(hash==null){if(size!=0)throw new IOException("SERVICE_STAGE_CONTENT");return;}using(var digest=SHA256.Create()){if(BitConverter.ToString(digest.ComputeHash(bytes)).Replace("-","").ToLowerInvariant()!=hash)throw new IOException("SERVICE_STAGE_HASH");}}
  static void Verify(StagePin pin,StageFile file){var info=Info(pin);if(info.SizeHigh!=0||info.SizeLow!=file.Size)throw new IOException("SERVICE_STAGE_CONTENT");var bytes=new byte[file.Size];int position=0;while(position<bytes.Length){var buffer=new byte[bytes.Length-position];int read;if(!ReadFile(pin.Handle,buffer,buffer.Length,out read,IntPtr.Zero)||read==0)throw StageFailure("SERVICE_STAGE_READ");Buffer.BlockCopy(buffer,0,bytes,position,read);position+=read;}ValidatePayload(bytes,file.Size,file.Hash);}
  static Dictionary<string,object> Prepare(string directory,int parentPid,string expectedTicks,bool setup,StageFile[] files){
    if(parentPid<1)throw new IOException("SERVICE_STAGE_PARENT");string root=Full(System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"Autopilot")),sid=WindowsIdentity.GetCurrent().User.Value;ValidateStagePath(directory,root,setup);var pins=new List<StagePin>();
    using(var self=Process.GetCurrentProcess())using(var parent=Process.GetProcessById(parentPid)){
      BasicProcess basic;int needed;if(NtQueryInformationProcess(self.Handle,0,out basic,Marshal.SizeOf(typeof(BasicProcess)),out needed)!=0||basic.Parent.ToInt64()!=parentPid||parent.HasExited||ProcessSid(parent)!=sid)throw new IOException("SERVICE_STAGE_PARENT");string ticks=parent.StartTime.ToUniversalTime().Ticks.ToString(CultureInfo.InvariantCulture);if(expectedTicks!=null&&ticks!=expectedTicks)throw new IOException("SERVICE_STAGE_PARENT");
      try{
        string cursor=System.IO.Path.GetPathRoot(root);foreach(string part in root.Substring(cursor.Length).Split('\\')){if(part.Length==0)continue;cursor=System.IO.Path.Combine(cursor,part);pins.Add(PinStage(cursor,true,false));}
        var rootSecurity=new RawSecurityDescriptor(Security(pins[pins.Count-1]),0);if(rootSecurity.Owner==null||rootSecurity.Owner.Value!=sid)throw new IOException("SERVICE_STAGE_OWNER");
        // MAXIMUM_ALLOWED is the documented non-propagating SetSecurityInfo
        // mode. No root or old child ACL is changed. File byte-range locks
        // prevent existing app handles from writing during hash/identity checks.
        // Completed broker records may still retain no-delete ancestor pins.
        // An already strict container needs only verification, never a maximal
        // access reopen. Setup also preserves an existing User-owned legacy
        // container until the legitimate installer stops the old broker holding
        // ancestor pins. Fresh stage/files always become strict; subsequent
        // session preparation still normalizes the container against its ID.
        string containerPath=System.IO.Path.Combine(root,"protection");var container=PinStage(containerPath,true,false);pins.Add(container);byte[] containerSecurity=Security(container);bool deferContainer=DeferSetupContainerNormalization(containerSecurity,sid,setup);bool normalizeContainer=!deferContainer&&NeedsStageNormalization(containerSecurity,sid);
        if(normalizeContainer){string priorIdentity=container.Identity;container.Dispose();pins.Remove(container);container=PinStage(containerPath,true,true,priorIdentity);pins.Add(container);ValidateStageSecurity(Security(container),sid,false);}
        var stage=PinStage(directory,true,true);pins.Add(stage);var filePins=new List<StagePin>();foreach(var file in files){var pin=PinStage(System.IO.Path.Combine(directory,file.Name),false,true);filePins.Add(pin);pins.Add(pin);}
        foreach(var pin in new[]{container,stage}.Concat(filePins))ValidateStageSecurity(Security(pin),sid,false);Shape(directory,files);for(int i=0;i<files.Length;i++)Verify(filePins[i],files[i]);
        if(normalizeContainer)Claim(container,sid);else if(deferContainer)ValidateUserContainerOwner(Security(container),sid);else ValidateStageSecurity(Security(container),sid,true);foreach(var pin in new[]{stage}.Concat(filePins))Claim(pin,sid);Shape(directory,files);Info(container);if(deferContainer)ValidateUserContainerOwner(Security(container),sid);else ValidateStageSecurity(Security(container),sid,true);foreach(var pin in new[]{stage}.Concat(filePins)){Info(pin);ValidateStageSecurity(Security(pin),sid,true);}
        if(parent.HasExited||parent.StartTime.ToUniversalTime().Ticks.ToString(CultureInfo.InvariantCulture)!=ticks)throw new IOException("SERVICE_STAGE_PARENT");var result=new Dictionary<string,object>();for(int i=0;i<files.Length;i++)result[files[i].Key]=filePins[i].Identity;if(!setup)result["parentTicks"]=ticks;return result;
      }finally{foreach(var pin in pins)pin.Dispose();}
    }
  }
  public static Dictionary<string,object> PrepareSession(string directory,int parentPid){return Prepare(directory,parentPid,null,false,new[]{new StageFile("state.json","outputIdentity",0,null),new StageFile("control.json","controlIdentity",0,null)});}
  public static Dictionary<string,object> PrepareSetup(string directory,int parentPid,string parentTicks,string serviceHash,int serviceSize,string collectorHash,int collectorSize){if(parentPid<1||!System.Text.RegularExpressions.Regex.IsMatch(parentTicks??"","^[0-9]{10,20}$")||!System.Text.RegularExpressions.Regex.IsMatch(serviceHash??"","^[a-f0-9]{64}$")||!System.Text.RegularExpressions.Regex.IsMatch(collectorHash??"","^[a-f0-9]{64}$")||serviceSize<1||serviceSize>262144||collectorSize<1||collectorSize>131072)throw new IOException("SERVICE_STAGE_PAYLOAD");return Prepare(directory,parentPid,parentTicks,true,new[]{new StageFile("service.exe","serviceIdentity",serviceSize,serviceHash),new StageFile("collector.ps1","collectorIdentity",collectorSize,collectorHash),new StageFile("setup-state.json","receiptIdentity",0,null)});}
  public static string Identity(string path) {using(var h=CreateFile(path,0x80000000u,3,IntPtr.Zero,3,0x00200000,IntPtr.Zero)){FileInfo f;if(h.IsInvalid||!GetFileInformationByHandle(h,out f)||f.Links!=1||(f.Attr&0x410)!=0)throw new IOException("SERVICE_STAGE_FILE");return f.Volume+":"+f.IndexHigh+":"+f.IndexLow;}}
  [StructLayout(LayoutKind.Sequential)] struct Status { public uint Type,State,Controls,Win32Exit,SpecificExit,Checkpoint,WaitHint,Pid,Flags; }
  [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenSCManager(string machine,string database,uint access);
  [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr OpenService(IntPtr manager,string name,uint access);
  [DllImport("advapi32.dll",SetLastError=true)] static extern bool QueryServiceStatusEx(IntPtr service,int kind,out Status status,int size,out int needed);
  [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool StartService(IntPtr service,uint count,IntPtr arguments);
  [DllImport("advapi32.dll")] static extern bool CloseServiceHandle(IntPtr handle);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe,out uint pid);
  public static int[] Query(string name,bool wake) {
    IntPtr manager=OpenSCManager(null,null,1);if(manager==IntPtr.Zero)throw new IOException("SERVICE_QUERY_DENIED");
    try {IntPtr service=OpenService(manager,name,wake?0x14u:4u);if(service==IntPtr.Zero){int error=Marshal.GetLastWin32Error();if(error==1060)return new[]{0,0,0};throw new IOException("SERVICE_QUERY_DENIED");}
      try {Status s;int needed;if(!QueryServiceStatusEx(service,0,out s,Marshal.SizeOf(typeof(Status)),out needed))throw new IOException("SERVICE_QUERY_FAILED");
        if(wake&&s.State==1){if(!StartService(service,0,IntPtr.Zero)&&Marshal.GetLastWin32Error()!=1056)throw new IOException("SERVICE_START_FAILED");}
        return new[]{1,(int)s.State,(int)s.Pid};
      } finally{CloseServiceHandle(service);}
    }finally{CloseServiceHandle(manager);}
  }
  static void ReadExact(Stream stream,byte[] b,DateTime deadline){int at=0;while(at<b.Length){int remaining=(int)Math.Ceiling((deadline-DateTime.UtcNow).TotalMilliseconds);if(remaining<=0)throw new IOException("SERVICE_PIPE_TIMEOUT");var work=stream.BeginRead(b,at,b.Length-at,null,null);if(!work.AsyncWaitHandle.WaitOne(remaining))throw new IOException("SERVICE_PIPE_TIMEOUT");int n=stream.EndRead(work);work.AsyncWaitHandle.Close();if(n==0)throw new IOException("SERVICE_PIPE_CLOSED");at+=n;}}
  public static string Request(string serviceName,string pipeName,string json) {
    var q=Query(serviceName,false);if(q[0]!=1||q[1]!=4||q[2]<1)throw new IOException("SERVICE_NOT_RUNNING");
    return Exchange(pipeName,json,q[2],serviceName);
  }
  // Exchange is also exercised by an owned unelevated pipe fixture. Production
  // Request always supplies the PID freshly obtained from Windows SCM.
  public static string Exchange(string pipeName,string json,int expectedPid,string serviceName) {
    byte[] body=Encoding.UTF8.GetBytes(json);if(body.Length<1||body.Length>16384)throw new IOException("SERVICE_REQUEST_SIZE");
    using(var pipe=new NamedPipeClientStream(".",pipeName,PipeDirection.InOut,PipeOptions.Asynchronous,TokenImpersonationLevel.Identification)) {
      pipe.Connect(3000);uint actual;if(!GetNamedPipeServerProcessId(pipe.SafePipeHandle,out actual)||actual!=(uint)expectedPid)throw new IOException("SERVICE_SERVER_IDENTITY");
      if(!String.IsNullOrEmpty(serviceName)){var current=Query(serviceName,false);if(current[1]!=4||current[2]!=expectedPid)throw new IOException("SERVICE_SERVER_CHANGED");}
      byte[] frame=new byte[body.Length+4];Buffer.BlockCopy(BitConverter.GetBytes(body.Length),0,frame,0,4);Buffer.BlockCopy(body,0,frame,4,body.Length);
      var sent=pipe.BeginWrite(frame,0,frame.Length,null,null);if(!sent.AsyncWaitHandle.WaitOne(5000))throw new IOException("SERVICE_PIPE_TIMEOUT");pipe.EndWrite(sent);sent.AsyncWaitHandle.Close();pipe.Flush();
      DateTime deadline=DateTime.UtcNow.AddSeconds(5);byte[] length=new byte[4];ReadExact(pipe,length,deadline);int count=BitConverter.ToInt32(length,0);if(count<1||count>16384)throw new IOException("SERVICE_RESPONSE_SIZE");byte[] result=new byte[count];ReadExact(pipe,result,deadline);return new UTF8Encoding(false,true).GetString(result);
    }
  }
}
