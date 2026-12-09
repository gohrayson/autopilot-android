'use strict';
// Disposable hosted acceptance only. It exercises the real ordinary adapters,
// actual administrator setup, SCM broker and collector. Never invoke locally.
const fs=require('node:fs'),path=require('node:path'),crypto=require('node:crypto'),assert=require('node:assert/strict');
const [work,mode,workspace]=process.argv.slice(2);
if(process.argv.length!==5||process.env.GITHUB_ACTIONS!=='true'||process.env.RUNNER_ENVIRONMENT!=='github-hosted'||process.env.GITHUB_REPOSITORY!=='gohrayson/autopilot-android'||!['restricted-medium','elevated'].includes(mode)||!/^autopilot-protection-hosted-[a-f0-9]{32}$/.test(path.basename(work))||path.dirname(work)!==path.resolve(process.env.RUNNER_TEMP))throw Error('HOSTED_ONLY');
const childProcess=require('node:child_process'),originalExecFile=childProcess.execFile;
function shellOperation(file,args){
  if(typeof file!=='string'||path.basename(file).toLowerCase()!=='powershell.exe'||!Array.isArray(args))return null;
  try{const encoded=args.indexOf('-EncodedCommand'),literal=args.indexOf('-Command');let source;if(encoded>=0)source=Buffer.from(args[encoded+1],'base64').toString('utf16le');else if(literal>=0)source=args[literal+1];else return null;
    const client=source.match(/\$c=\[Text.Encoding\]::UTF8.GetString\(\[Convert\]::FromBase64String\('([A-Za-z0-9+/=]+)'\)\)/),collector=source.match(/-ConfigBase64 '([A-Za-z0-9+/=]+)'$/);let operation='other-fixed-shell';
    if(client){const value=JSON.parse(Buffer.from(client[1],'base64').toString());if(['identity','query','request','prepare'].includes(value.action))operation='client-'+value.action;}
    else if(collector){const value=JSON.parse(Buffer.from(collector[1],'base64').toString());if(['prepare','inspect','monitor','recover'].includes(value.mode))operation='collector-'+value.mode;}
    return {operation,scriptSha256:hash(Buffer.from(source)),scriptChars:source.length,transport:encoded>=0?'encoded':'literal'};
  }catch{return null;}
}
function recordShellFailure(file,args,error,stdout,stderr,durationMs){
  if(!error||receipt.shellFailures.length>=8)return;const operation=shellOperation(file,args);if(!operation)return;
  receipt.shellFailures.push({...operation,durationMs:Math.max(0,durationMs),killed:error.killed===true,signal:typeof error.signal==='string'&&/^[A-Z][A-Z0-9]{1,20}$/.test(error.signal)?error.signal:null,code:Number.isInteger(error.code)?error.code:typeof error.code==='string'&&/^[A-Z][A-Z0-9_]{1,70}$/.test(error.code)?error.code:null,stdoutTail:diagnosticTail(stdout),stderrTail:diagnosticTail(stderr),maximumTailBytes:2048,originalAttemptObserved:true});
}
function observedExecFile(file,args,options,callback){
  if(typeof callback!=='function')return originalExecFile.apply(this,arguments);
  const started=Date.now();try{return originalExecFile.call(this,file,args,options,function(...values){try{recordShellFailure(file,args,values[0],values[1],values[2],Date.now()-started);}catch{}return callback.apply(this,values);});}
  catch(error){try{recordShellFailure(file,args,error,'','',Date.now()-started);}catch{}throw error;}
}
// Observe the original calls before the real modules capture execFile. Delegate
// unchanged arguments/options/results; never replay a mutating operation.
childProcess.execFile=observedExecFile;
const wp=require(path.join(workspace,'src/main/windows-protection')),ps=require(path.join(workspace,'src/main/protection-service'));
const dataRoot=path.join(process.env.APPDATA,'Autopilot'),dataDir=path.join(dataRoot,'protection'),wait=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const hash=b=>crypto.createHash('sha256').update(b).digest('hex');
let setupRequests=0;
const receipt={schemaVersion:1,status:'FAILED',stage:'initialization',appLaunchMode:mode,cases:[],preparations:[],transportDiagnostics:[],shellFailures:[],errors:[],realProviderCoverage:false};
function safe(value){return Object.fromEntries(['state','code','checkedAt','desiredEnabled','shieldScope','allProfilesShield','auditEnabled','auditPolicyFlags','auditBaselineFlags','firewallProfiles','recoveryStatus','bootstrapDiagnostic','serviceReady','serviceVersion','serviceCode'].map(key=>[key,value[key]]));}
function save(name,value){fs.writeFileSync(path.join(work,name),JSON.stringify(value));}
function diagnosticTail(raw){let text=String(raw||'');text=text.replace(/#< CLIXML\s*/g,'').replace(/<S S="Error">([^<]*)<\/S>/g,(_,line)=>line.replace(/_x([a-f0-9]{4})_/gi,(_,hex)=>String.fromCharCode(parseInt(hex,16)))).replace(/<[^>]*>/g,'');text=text.replace(/[a-z]:[\\/][^\r\n"<>]*/gi,'<path>').replace(/\\\\[^\r\n"<>]+/g,'<path>').replace(/https?:\/\/[^\s"<>]+/gi,'<url>').replace(/(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})/g,'<credential>').replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi,'Bearer <credential>').replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g,'?');const bytes=Buffer.from(text);let start=Math.max(0,bytes.length-2048);while(start<bytes.length&&(bytes[start]&0xc0)===0x80)start++;return bytes.subarray(start).toString('utf8');}
function constructorOnlyReadonlyIdentity(script){
  let variant=script;
  for(const [original,replacement] of [
    ['$m=New-Object IO.MemoryStream(,$b);','$m=[IO.MemoryStream]::new($b);'],
    ['$g=New-Object IO.Compression.GZipStream($m,[IO.Compression.CompressionMode]::Decompress);','$g=[IO.Compression.GZipStream]::new($m,[IO.Compression.CompressionMode]::Decompress);'],
    ['$r=New-Object IO.StreamReader($g,[Text.Encoding]::UTF8);','$r=[IO.StreamReader]::new($g,[Text.Encoding]::UTF8);']
  ]){assert.equal(variant.split(original).length,2);variant=variant.replace(original,replacement);}
  return variant;
}
function instrumentReadonlyIdentity(script,constructorVariant=false){
  const base64=script.match(/\$b=\[Convert\]::FromBase64String\('[A-Za-z0-9+/=]+'\);/);assert.ok(base64);
  const identity="if($c.action -eq 'identity'){";assert.equal(script.split(identity).length,2);
  const marker=phase=>"[Console]::Error.WriteLine('AP_IDENTITY_"+phase+"');[Console]::Error.Flush();";
  let instrumented=script;
  for(const [phase,fragment] of [['BASE64',base64[0]],['MEMORY_CTOR',constructorVariant?'$m=[IO.MemoryStream]::new($b);':'$m=New-Object IO.MemoryStream(,$b);'],['GZIP_CTOR',constructorVariant?'$g=[IO.Compression.GZipStream]::new($m,[IO.Compression.CompressionMode]::Decompress);':'$g=New-Object IO.Compression.GZipStream($m,[IO.Compression.CompressionMode]::Decompress);'],['READER_CTOR',constructorVariant?'$r=[IO.StreamReader]::new($g,[Text.Encoding]::UTF8);':'$r=New-Object IO.StreamReader($g,[Text.Encoding]::UTF8);'],['READ_TO_END','$s=$r.ReadToEnd();'],['DISPOSE','$r.Dispose();$g.Dispose();$m.Dispose();'],['ADDTYPE','Add-Type -TypeDefinition $s;']]){assert.equal(instrumented.split(fragment).length,2);instrumented=instrumented.replace(fragment,marker('BEFORE_'+phase)+fragment+marker('AFTER_'+phase));}
  return marker('ENTRY')+marker('BEFORE_GZIP')+instrumented.replace(identity,identity+marker('BEFORE_IDENTITY'))+marker('COMPLETE');
}
function utilityModuleReadonlyIdentity(script,instrument=false){
  const command="Import-Module ($PSHOME+'\\Modules\\Microsoft.PowerShell.Utility\\Microsoft.PowerShell.Utility.psd1') -ErrorAction Stop;";
  const management="Import-Module ($PSHOME+'\\Modules\\Microsoft.PowerShell.Management\\Microsoft.PowerShell.Management.psd1') -ErrorAction Stop;";
  if(!instrument)return command+management+script;
  return "[Console]::Error.WriteLine('AP_IDENTITY_BEFORE_UTILITY_IMPORT');[Console]::Error.Flush();"+command+"[Console]::Error.WriteLine('AP_IDENTITY_AFTER_UTILITY_IMPORT');[Console]::Error.Flush();[Console]::Error.WriteLine('AP_IDENTITY_BEFORE_MANAGEMENT_IMPORT');[Console]::Error.Flush();"+management+"[Console]::Error.WriteLine('AP_IDENTITY_AFTER_MANAGEMENT_IMPORT');[Console]::Error.Flush();"+instrumentReadonlyIdentity(script);
}
let identityReplayAttempted=false;
async function actualClient(script,options,config){try{return await ps.runServicePowerShell(script,options);}catch(error){
  if(config?.action==='identity'&&error.code==='SERVICE_IO_FAILED'&&!identityReplayAttempted){identityReplayAttempted=true;const program=path.join(process.env.SystemRoot||'C:\\Windows','System32/WindowsPowerShell/v1.0/powershell.exe');const variant=utilityModuleReadonlyIdentity(script),instrumented=utilityModuleReadonlyIdentity(script,true);const arguments_=['-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand',Buffer.from(instrumented,'utf16le').toString('base64')];
    const replayStarted=Date.now();const diagnostic=await new Promise(resolve=>require('node:child_process').execFile(program,arguments_,{windowsHide:true,timeout:12000,encoding:'utf8',maxBuffer:65536},(failure,stdout,stderr)=>resolve({operation:'readonly-identity-replay',sameNodeTokenAndEnvironment:true,constructorVariant:false,utilityModuleImportVariant:true,managementModuleImportVariant:true,phaseInstrumentation:true,originalScriptSha256:hash(Buffer.from(script)),moduleVariantScriptSha256:hash(Buffer.from(variant)),instrumentedScriptSha256:hash(Buffer.from(instrumented)),durationMs:Date.now()-replayStarted,killed:failure?.killed===true,signal:typeof failure?.signal==='string'&&/^[A-Z][A-Z0-9]{1,20}$/.test(failure.signal)?failure.signal:null,exitCode:Number.isInteger(failure?.code)?failure.code:null,errorCode:typeof failure?.code==='string'&&/^[A-Z][A-Z0-9_]{1,70}$/.test(failure.code)?failure.code:null,succeeded:!failure,stdoutTail:diagnosticTail(stdout),stderrTail:diagnosticTail(stderr),maximumTailBytes:2048})));receipt.transportDiagnostics.push(diagnostic);
  }throw error;
}}
const oldDirectory=path.join(dataDir,'fixture-old-'+path.basename(work).slice(-32)),oldFile=path.join(oldDirectory,'keep.txt');
async function observe(paths){
  const data=Buffer.from(JSON.stringify({paths,root:dataRoot,oldDirectory,oldFile})).toString('base64');
  const script=`$ErrorActionPreference='Stop';$c=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${data}'))|ConvertFrom-Json;$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value;$values=@();foreach($p in $c.paths){$a=Get-Acl -LiteralPath $p;$r=@($a.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]));$exact=$r.Count -eq 3;foreach($s in @($sid,'S-1-5-18','S-1-5-32-544')){if(@($r|Where-Object {$_.IdentityReference.Value -ceq $s -and $_.AccessControlType -eq 'Allow' -and $_.FileSystemRights -eq 'FullControl' -and $_.InheritanceFlags -eq 'None' -and $_.PropagationFlags -eq 'None' -and -not $_.IsInherited}).Count -ne 1){$exact=$false}};$values+=@{userOwner=($a.GetOwner([Security.Principal.SecurityIdentifier]).Value -ceq $sid);adminOwner=($a.GetOwner([Security.Principal.SecurityIdentifier]).Value -ceq 'S-1-5-32-544');strictFinal=($exact -and $a.AreAccessRulesProtected)}};$unchanged=@();foreach($p in @($c.root,$c.oldDirectory,$c.oldFile)){$unchanged+=(Get-Acl -LiteralPath $p).Sddl};@{objects=$values;unchanged=$unchanged}|ConvertTo-Json -Depth 5 -Compress`;
  return JSON.parse((await ps.runServicePowerShell(script,{timeoutMs:12000})).trim());
}
async function preparation(kind,directory,work){
  assert.equal(path.dirname(directory),dataDir);
  const names=kind==='setup'?['service.exe','collector.ps1','setup-state.json']:['state.json','control.json'];
  const paths=[dataDir,directory,...names.map(name=>path.join(directory,name))],before=await observe(paths),bytesBefore=hash(fs.readFileSync(oldFile));
  assert.ok(before.objects.slice(1).every(value=>mode==='elevated'?value.adminOwner:value.userOwner),'Launch default owner must be reproduced');
  const result=await work(),after=await observe(paths);assert.ok(after.objects.every(value=>value.userOwner&&value.strictFinal));assert.deepEqual(after.unchanged,before.unchanged);assert.equal(hash(fs.readFileSync(oldFile)),bytesBefore);
  receipt.preparations.push({kind,launchMode:mode,freshDefaultOwnerReproduced:true,allFinalOwnersUser:true,allFinalAclsExactProtectedNonInheriting:true,rootAndOldChildAclsUnchanged:true,oldChildBytesUnchanged:true,actualOpenNodeHandlesAccepted:true});return result;
}
async function run(script,options={}){
  if(!options.plain){const match=script.match(/\$c=\[Text.Encoding\]::UTF8.GetString\(\[Convert\]::FromBase64String\('([A-Za-z0-9+/=]+)'\)\)/);if(match){const config=JSON.parse(Buffer.from(match[1],'base64').toString('utf8'));if(config.action==='prepare')return preparation('setup',config.directory,()=>actualClient(script,options,config));return actualClient(script,options,config);}return actualClient(script,options,null);}
  assert.equal(++setupRequests,1,'Only the initial fixed setup is allowed');
  const match=script.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/);assert.ok(match);
  const child=require('node:zlib').gunzipSync(Buffer.from(match[1],'base64')).toString('utf8');
  const suffix=child.match(/-ConfigBase64 '([A-Za-z0-9+/=]+)'$/);assert.ok(suffix);
  const config=JSON.parse(Buffer.from(suffix[1],'base64').toString('utf8'));
  const setupSource=fs.readFileSync(path.join(workspace,'src/main/protection/service-setup.ps1'),'utf8');
  assert.equal(script,ps.setupLauncher(setupSource,config),'Only the exact production setup handover is accepted');
  assert.equal(config.parentPid,process.pid);assert.equal(config.userDataRoot,dataRoot);assert.equal(path.dirname(config.stagingDirectory),dataDir);
  save('setup-request.json',{config,scriptSha256:hash(Buffer.from(script)),setupSourceSha256:hash(Buffer.from(setupSource))});
  const deadline=Date.now()+90000;
  while(Date.now()<deadline){try{const result=JSON.parse(fs.readFileSync(path.join(work,'setup-reply.json'),'utf8'));assert.equal(result.ok,true);assert.ok(Number.isInteger(result.pid)&&result.pid>0);return JSON.stringify({launched:true,pid:result.pid});}catch(error){if(error.code!=='ENOENT')throw error;}await wait(100);}
  throw Error('HOSTED_SETUP_HANDOVER_TIMEOUT');
}
async function main(){
  fs.mkdirSync(oldDirectory,{recursive:true});fs.writeFileSync(oldFile,'OWNED FIXTURE SENTINEL');
  const broker=ps.createProtectionService({dataDir,run});const protection=wp.createWindowsProtection({dataDir,broker,run:async(script,options)=>{const match=script.match(/-ConfigBase64 '([A-Za-z0-9+/=]+)'$/);if(match){const config=JSON.parse(Buffer.from(match[1],'base64').toString('utf8'));if(config.mode==='prepare')return preparation('session',config.directory,()=>wp.runProtectionScript(script,options));}return wp.runProtectionScript(script,options);}});
  try{
    const identity=await broker._identity();save('node-identity.json',{pid:process.pid,ticks:identity.parentTicks,userSid:identity.userSid});
    receipt.stage='baseline';const before=JSON.parse((await wp.runProtectionScript(wp.collectorScript({mode:'inspect',nonce:'a'.repeat(32)}),{plain:true,timeoutMs:20000})).trim().split(/\r?\n/).at(-1));
    receipt.stage='initial-start';
    const active=await protection.start({requestElevation:true});assert.equal(active.state,'monitoring');assert.equal(active.allProfilesShield,true);assert.equal(active.shieldScope,'all');assert.equal(active.auditEnabled,true);assert.equal(active.serviceReady,true);
    receipt.cases.push({name:'actual-scm-collector-monitors-all-profiles',status:'PASS',proof:safe(active)});
    receipt.stage='fresh-evidence';await wait(3200);const steady=await protection.refresh();assert.equal(steady.state,'monitoring');assert.ok(steady.checkedAt>active.checkedAt);
    receipt.cases.push({name:'actual-collector-publishes-fresh-evidence',status:'PASS',proof:{first:active.checkedAt,next:steady.checkedAt}});
    receipt.stage='stop';const stopped=await protection.stopMonitoring({preservePreference:true});assert.equal(stopped.state,'stopped');assert.equal(stopped.recoveryStatus,'none');assert.deepEqual(stopped.firewallProfiles,before.firewallProfiles);for(const value of [stopped.auditPolicyFlags,active.auditBaselineFlags])assert.ok(Number.isInteger(value)&&value>=0&&value<=7);assert.equal(stopped.auditPolicyFlags&3,active.auditBaselineFlags&3);
    receipt.cases.push({name:'stop-restores-profile-and-audit-baseline',status:'PASS',proof:{...safe(stopped),auditRestore:{baselineRaw:active.auditBaselineFlags,stoppedRaw:stopped.auditPolicyFlags,normalizedBaseline:active.auditBaselineFlags&3,normalizedStopped:stopped.auditPolicyFlags&3,semanticReadbackMatched:true}}});
    receipt.stage='subsequent-start';const again=await protection.start({requestElevation:false});assert.equal(again.state,'monitoring');assert.equal(setupRequests,1);
    const secondStop=await protection.stopMonitoring({preservePreference:true});assert.equal(secondStop.state,'stopped');assert.equal(secondStop.recoveryStatus,'none');assert.deepEqual(secondStop.firewallProfiles,before.firewallProfiles);
    receipt.cases.push({name:'subsequent-monitoring-without-setup',status:'PASS',proof:{setupRequests,state:again.state,stopped:secondStop.state}});
    receipt.stage='recover-only';const recovered=await protection.recoverPreviousSession({requestElevation:false});assert.equal(recovered.state,'stopped');assert.equal(recovered.recoveryStatus,'none');assert.deepEqual(recovered.firewallProfiles,before.firewallProfiles);assert.equal(setupRequests,1);
    receipt.cases.push({name:'recover-only-confirms-cleanup-without-setup',status:'PASS',proof:safe(recovered)});
    receipt.status='PASS';
  }catch(error){receipt.errors.push({type:/^[A-Za-z][A-Za-z0-9]{0,79}$/.test(error.name)?error.name:'Error',code:/^[A-Z][A-Z0-9_]{1,70}$/.test(error.code||error.message)?(error.code||error.message):'PROTECTION_HOSTED_ASSERTION',protection:safe(protection.status())});}
  finally{try{await protection.stop();await broker.stop();}catch{receipt.errors.push({code:'HOSTED_PARENT_CLEANUP_FAILED'});}if(receipt.errors.length)receipt.status='FAILED';save('runtime-result.json',receipt);}
  if(receipt.status!=='PASS')process.exitCode=1;
}
main().catch(error=>{save('runtime-result.json',{...receipt,errors:[{type:error.name,code:'HOSTED_INITIALIZATION_FAILED'}]});process.exitCode=1;});
