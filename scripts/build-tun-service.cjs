'use strict';
// Build fixed Windows service/client payloads. This never installs or starts a
// service, native core, TUN adapter, or driver. --preflight is read-only.
const fs=require('node:fs'),path=require('node:path'),crypto=require('node:crypto');
const {execFileSync}=require('node:child_process');
const root=path.resolve(__dirname,'..'),output=path.join(root,'assets/tun');
const sourceRoot=path.join(root,'src/main/tun');
const hash=bytes=>crypto.createHash('sha256').update(bytes).digest('hex');
const read=file=>{const stat=fs.lstatSync(file);if(!stat.isFile()||stat.isSymbolicLink()||stat.size<1||stat.size>128*1024*1024)throw Error('TUN_BUILD_INPUT_REJECTED');return fs.readFileSync(file);};
const files={hostSourceHash:path.join(sourceRoot,'service-host.cs'),clientSourceHash:path.join(sourceRoot,'service-client.cs'),profileSourceHash:path.join(sourceRoot,'tun-profile.cs'),primitivesSourceHash:path.join(sourceRoot,'broker-primitives.cs'),nativeGuardSourceHash:path.join(sourceRoot,'tun-native-guard.cs'),setupSourceHash:path.join(sourceRoot,'service-setup.ps1'),contractHash:path.join(root,'src/shared/windows-tun-contract.json'),productContractHash:path.join(root,'src/shared/product-contract.json'),geoipHash:path.join(root,'assets/geoip.metadb')};
function main(){
 const args=process.argv.slice(2);if(args.length>1||args.length===1&&!['--preflight','--compile'].includes(args[0]))throw Error('TUN_BUILD_ARGUMENTS');
 const sources=Object.fromEntries(Object.entries(files).map(([name,file])=>[name,hash(read(file))]));
 const native=JSON.parse(read(path.join(root,'src/main/mihomo-manifest.json'))),nativeFile=path.join(root,'vendor/mihomo/mihomo.exe');
 const nativeBytes=read(nativeFile),nativeHash=hash(nativeBytes);if(nativeHash!=='b5c5fe6acefc43e5fdd057ad7a3640e746c638ea0f659ca014b4c9996067ebbf'||nativeBytes.length!==60469248||native.sha256!==nativeHash||native.size!==nativeBytes.length)throw Error('TUN_BUILD_NATIVE_PIN');
 const manifestFile=path.join(output,'service-manifest.json');let previous;try{previous=JSON.parse(read(manifestFile));}catch{}
 const identities={protocolVersion:1,serviceVersion:'1.0.0',serviceFile:'AutopilotTunService.exe',clientFile:'AutopilotTunClient.exe',...sources,nativeHash,nativeSize:nativeBytes.length};
 const unchanged=previous&&Object.entries(identities).every(([key,value])=>previous[key]===value)&&['service','client'].every(kind=>{try{return hash(read(path.join(output,previous[kind+'File'])))===previous[kind+'Hash'];}catch{return false;}});
 if(args[0]==='--preflight'){console.log('TUN_SERVICE_BUILD_PREFLIGHT '+JSON.stringify({compileRequired:!unchanged,serviceOrDriverStarted:false,...identities}));return;}
 if(!unchanged){
  if(process.platform!=='win32')throw Error('TUN_BUILD_WINDOWS_COMPILER_REQUIRED');
  const framework=path.join(process.env.WINDIR||'C:/Windows','Microsoft.NET/Framework64/v4.0.30319');
  const compiler=path.join(framework,'csc.exe');read(compiler);
  const staging=path.join(root,'.data/tun-060/service-build-'+crypto.randomUUID());fs.mkdirSync(staging,{recursive:true});
  const common=['/nologo','/target:exe','/optimize+','/platform:x64','/checked+',
   '/r:'+path.join(framework,'System.ServiceProcess.dll'),'/r:'+path.join(framework,'System.Web.Extensions.dll'),'/r:'+path.join(framework,'System.Core.dll'),
   files.hostSourceHash,files.clientSourceHash,files.profileSourceHash,files.primitivesSourceHash,files.nativeGuardSourceHash];
  for(const[kind,entry]of [['service','Autopilot.Tun.Program'],['client','Autopilot.Tun.ClientProgram']]){
   execFileSync(compiler,['/main:'+entry,'/out:'+path.join(staging,identities[kind+'File']),...common],{windowsHide:true,stdio:'pipe',timeout:60000,maxBuffer:2*1024*1024});
  }
  for(const[name,file]of Object.entries(files))if(hash(read(file))!==sources[name])throw Error('TUN_BUILD_SOURCE_CHANGED');
  fs.mkdirSync(output,{recursive:true});
  for(const kind of ['service','client'])fs.copyFileSync(path.join(staging,identities[kind+'File']),path.join(output,identities[kind+'File']));
 }
 fs.mkdirSync(output,{recursive:true});
 for(const[source,destination]of [[files.setupSourceHash,'service-setup.ps1'],[files.contractHash,'windows-tun-contract.json'],[files.productContractHash,'product-contract.json'],[files.geoipHash,'geoip.metadb']])fs.copyFileSync(source,path.join(output,destination));
 const result={...identities,serviceHash:hash(read(path.join(output,identities.serviceFile))),clientHash:hash(read(path.join(output,identities.clientFile)))};
 for(const[name,file]of Object.entries(files))if(hash(read(file))!==sources[name])throw Error('TUN_BUILD_SOURCE_CHANGED');
 fs.writeFileSync(manifestFile,JSON.stringify(result,null,2)+'\n');console.log('TUN_SERVICE_BUILD_PASS '+JSON.stringify({compiled:!unchanged,serviceOrDriverStarted:false,...result}));
}
try{main();}catch(error){console.error('TUN_SERVICE_BUILD_FAILED '+(error.stdout?.toString()||error.message));process.exitCode=1;}
