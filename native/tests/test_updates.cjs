const test = require('node:test');
const assert = require('node:assert/strict');
const {loadEts} = require('./load_ets.cjs');
const {AppQueryError}=loadEts('jobs/HdcDeviceBridge');
const policy = loadEts('updates/Policy');
const {Policy, Source} = policy;
const app = {get:()=>0,setOrCreate(){}};
const hap = (name='app-1.2.0.hap') => ({size:12,state:'uploaded',name,digest:'sha256:'+'a'.repeat(64),
  browser_download_url:'https://github.com/owner/repo/releases/download/v1/'+name});
const release = (day, opts={}) => ({tag_name:'v'+day,assets:[hap()],published_at:'2026-01-0'+day,...opts});

test('select published time, skip drafts, empty and incomplete releases',()=>{
  const rows=[release(4,{assets:[hap('a.zip')]}),release(2,{prerelease:true}),release(3,{draft:true}),
    release(1),release(5,{assets:[{...hap(),state:'new'}]})];
  assert.equal(Policy.newest(rows,false).tag_name,'v1');
  assert.equal(Policy.newest(rows,true).tag_name,'v2');
  assert.equal(Policy.newest(rows.slice(0,1),true),undefined);
});
test('repository and direct URLs reject authority confusion and non HTTPS',()=>{
  assert.equal(Policy.repo(' https://github.com/owner/repo/ '),'owner/repo');
  assert.equal(Policy.repo('owner/repo'),'owner/repo');
  for(const bad of ['owner/..','https://github.com@evil.org/foo','foo/bar?token','file://foo/bar']) assert.throws(()=>Policy.repo(bad));
  for(const bad of ['http://example.com/a','https://127.0.0.1/a','https://example.com@evil.net/a']) assert.throws(()=>Policy.https(bad));
});
test('variant is remembered but ambiguity or missing variant blocks selection',()=>{
  const pattern=Policy.pattern('tablet-1.2.4.hap');
  const one=hap('tablet-2.0.0.hap');
  assert.equal(Policy.match([one,hap()],pattern),one);
  assert.equal(Policy.match([one,hap()],''),undefined);
  assert.equal(Policy.match([one,hap('tablet-2.0.1.hap')],pattern),undefined);
  assert.equal(Policy.match([hap()],pattern),undefined);
});
test('manifest requires exact name and unique valid sha256',()=>{
  const digest='b'.repeat(64);
  assert.equal(Policy.manifest(digest+' *app.hap','app.hap'),digest);
  assert.equal(Policy.manifest(digest+'  otherapp.hap','app.hap'),'');
  assert.throws(()=>Policy.manifest('bad  app.hap','app.hap'));
  assert.throws(()=>Policy.manifest((digest+'  app.hap\n').repeat(2),'app.hap'));
});
test('ignore only affects requested release and manual checks override it',()=>{
  assert.ok(!Policy.remind('v0.1.7','0.1.6','v0.1.7',false));
  assert.ok(Policy.remind('v0.1.7','0.1.6','v0.1.7',true));
  assert.ok(Policy.remind('v0.1.10','0.1.6','v0.1.7',false));
  assert.ok(!Policy.remind('v0.1.6','0.1.6','',true));
});
function fixture(){
  const memory=new Map();
  const db={getSync:(k,v)=>memory.get(k)??v,putSync:(k,v)=>memory.set(k,v),flushSync(){}};
  const state={requested:['net'],versionCode:1,versionName:'1',fingerprint:'signer'};
  const f={state,submits:0,history:0,wifi:true,api:[],headers:[],disk:new Map(),permissions:['net']};
  const fs={OpenMode:{},accessSync:p=>f.disk.has(p),renameSync:(a,b)=>{f.disk.set(b,f.disk.get(a));f.disk.delete(a)},
    openSync:path=>({fd:path}),writeSync:(path,data)=>{f.disk.set(path,data);return data.byteLength},
    closeSync(){},unlinkSync:p=>f.disk.delete(p)};
  const net={connection:{getDefaultNet:async()=>1,getNetCapabilities:async()=>({bearerTypes:f.wifi?[1]:[]}),NetBearType:{BEARER_WIFI:1}},
    http:{HttpDataType:{STRING:1},createHttp:()=>({destroy(){},request:async(url,opt)=>{
      f.headers.push(opt.header);
      if(!f.api.length)throw Error('interrupted');
      return f.api.shift();
    },on(k,cb){this.cb=cb},async requestInStream(){this.cb(new ArrayBuffer(12));return 200}})}};
  const core={fileIo:fs,hash:{hash:async()=>f.actual||'a'.repeat(64)},fileUri:{getUriFromPath:s=>s}};
  const storage=loadEts('updates/Updates',{'./Policy':policy,'@kit.ArkData':{preferences:{getPreferencesSync:()=>db}},
    '@kit.NetworkKit':net,'@kit.CoreFileKit':core},{AppStorage:app});
  const bridge=class {async installedState(){if(f.offline)throw new AppQueryError();return state}};
  const task={id:'job',bundleName:'me.demo',expectedSha256:'a'.repeat(64),versionCode:2,versionName:'2',cachePath:'p'};
  const coordinator={prepare:async()=>{f.prepare?.();return {...task,stage:1}},
    confirm:async(c,a)=>{assert.ok(a.valid());f.submits++;if(f.failed) throw Error('failed');
      return {...task,stage:2,installedFingerprint:'signer'}}};
  const {UpdateFlow,Candidate}=loadEts('updates/UpdateFlow',{'./Policy':policy,'./Updates':storage,
    '@kit.CoreFileKit':core,'../jobs/HdcDeviceBridge':{HdcDeviceBridge:bridge,AppQueryError},
    '../installer/RenewalService':{RenewalService:{paused:()=>false}},
    '../jobs/InstallJob':{InstallStage:{SIGNATURE_VERIFIED:1,INSTALLED:2}},
    '../jobs/InstallCoordinator':{InstallCoordinator:coordinator,InstallApproval:class {constructor(j,r,v){this.valid=v}}},
    '../jobs/LocalImport':{LocalImport:{previewsFromUri:async()=>[task],commitPreview:async()=>task,discardPreview(){}}},
    '../jobs/PackageArchive':{PackageArchive:{inspect:async()=>({displayName:'Test'}),permissions:async()=>f.permissions}},
    '../jobs/InstallDeviceCompatibility':{InstallDeviceCompatibility:{confirmPackage:async()=>true}},
    '../jobs/JobStore':{JobStore:{open:async()=>({})}},'../jobs/JobScheduler':{JobScheduler:{cancel:async()=>{}}},
    '../installer/InstallationHistory':{InstallationHistory:{baseline:async(c,b,s)=>s.requested,installed:async()=>f.history++}},
    '../data/AccountService':{AccountService:{current:async()=>({userId:'1',teamId:'2'})}}
  },{AppStorage:app});
  const context={cacheDir:'cache'};
  const store=new storage.Updates(context);
  const row=Object.assign(new Source(),{repo:'owner/repo',identity:'1/2',bundle:'me.demo',title:'Demo',permissions:['net'],
    fingerprint:'signer',account:'["1","2"]',current:'1',installedCode:1});
  store.save(row);
  f.respond=(x)=>f.api.push({header:{etag:'"stable"'},responseCode:200,result:JSON.stringify(x)});
  f.ready=()=>{f.respond({id:2,owner:{id:1},full_name:'owner/repo'});f.respond([release(2)])};
  return Object.assign(f,{store,row,task,UpdateFlow,Candidate,context,scan:(manual=false)=>UpdateFlow.scan(context,manual),
    read:()=>store.find(row.bundle)});
}
test('ETag reuse, 429 backoff persists, connection error retains source',async()=>{
  const f=fixture();f.respond([release(1)]);
  await f.store.release('owner/repo',false);
  f.api.push({responseCode:304,header:{}});
  assert.equal((await f.store.release('owner/repo',false)).tag_name,'v1');
  assert.equal(f.headers[1]['If-None-Match'],'"stable"');
  await assert.rejects(f.store.release('owner/repo',false),/interrupted/);
  f.api.push({responseCode:429,header:{'retry-after':'300'}});
  await assert.rejects(f.store.release('owner/repo',false),/受限/);
  await assert.rejects(f.store.release('owner/repo',false),/限流/);
  assert.equal(f.headers.length,4);
  assert.ok(f.read());
});
test('automatic upgrade commits history only on success, deduplicates followup',async()=>{
  const f=fixture();f.ready();await f.scan();
  assert.equal(f.read().status,'更新成功');
  assert.equal(f.history,1);assert.equal(f.submits,1);
  f.state.versionCode=2;await f.scan();
  assert.equal(f.headers.length,2);
});
for(const change of ['digest','missing','other','same','lower','permissions','identity','account','signer','wifi','paused','withdrawn','manual','failed']){
  test('automatic update stops safely: '+change,async()=>{
    const f=fixture();f.ready();
    if(change==='digest')f.actual='e'.repeat(64);
    if(change==='missing')f.api[1].result=JSON.stringify([release(2,{assets:[{...hap(),digest:null}]})]);
    if(change==='other')f.task.bundleName='other.app';
    if(change==='same')f.task.versionCode=1;
    if(change==='lower')f.state.versionCode=3;
    if(change==='permissions')f.permissions.push('location');
    if(change==='identity')f.api[0].result=JSON.stringify({id:3,owner:{id:1},full_name:f.row.repo});
    if(change==='account'){f.row.account='changed';f.store.save(f.row)}
    if(change==='signer')f.state.fingerprint='different';
    if(change==='wifi')f.wifi=false;
    if(change==='paused'){f.row.paused=true;f.store.save(f.row)}
    if(change==='withdrawn')f.prepare=()=>f.store.save(f.row,true);
    if(change==='failed')f.failed=true;
    await f.scan(change==='manual');
    assert.equal(f.submits,change==='failed'?1:0);
    assert.equal(f.history,0);
    if(change==='withdrawn')assert.equal(f.read(),undefined);
    else if(change==='same'||change==='lower'){
      assert.equal(f.read().status,'已是最新版本');
      assert.equal(f.read().seen,f.task.expectedSha256);
    } else assert.equal(f.read().seen,'');
    if(['identity','permissions','account','signer','missing'].includes(change))assert.ok(f.read().paused);
    if(change==='digest')assert.equal(f.disk.size,0);
  });
}
test('confirmed uninstall removes subscription, offline state does not',async()=>{
  const f=fixture();f.offline=true;await f.scan();assert.ok(f.read());
  f.offline=false;f.state.versionCode=0;await f.scan(true);assert.equal(f.read(),undefined);
});
test('Want uses system caller over user supplied bundle',()=>{
  const {InstallRequests}=loadEts('installer/InstallRequests',{},{AppStorage:app});
  InstallRequests.receive({uri:'hapdebuginstaller://subscribe',parameters:{requestId:'one',
    'ohos.aafwk.param.callerBundleName':'my.app',bundleName:'other.app',repository:'owner/repo',preview:true}});
  const req=InstallRequests.current();
  assert.equal(req.caller,'my.app');assert.equal(req.link,'owner/repo');assert.ok(req.preview);
});

for (const old of [undefined, []]) {
  test('unverified or changed device permissions stop before signing: '+JSON.stringify(old),async()=>{
    const f=fixture();
    f.state.requested=old;
    let signed=false;
    f.prepare=()=>{signed=true};
    f.ready();
    await f.scan();
    assert.equal(f.read().status,'等待权限确认');
    assert.equal(f.read().paused,true);
    assert.equal(signed,false);
  });
}
test('enabling a channel cannot grant the release permissions before installation',async()=>{
  const f=fixture();
  f.permissions.push('ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY');
  f.ready();
  const item=await f.UpdateFlow.github(f.store,'owner/repo',false);
  await f.UpdateFlow.inspect(f.context,item,'me.demo');
  item.source.revision=f.read().revision;
  f.UpdateFlow.bind(f.store,item);
  assert.deepEqual([...f.read().permissions],['net']);
  assert.equal(f.read().status,'等待权限确认');
  assert.equal(f.read().paused,true);
});

test('a missed observation does not erase a permission review on reconnect',async()=>{
  const f=fixture();
  f.row.status='等待权限确认';f.row.paused=true;f.store.save(f.row);
  f.offline=true;await f.scan(true);
  assert.ok(f.read().queryRetryAt>0);
  assert.equal(f.read().status,'等待权限确认');
  f.offline=false;await f.UpdateFlow.scan(f.context,false,true);
  assert.equal(f.read().queryRetryAt,0);
  assert.equal(f.read().status,'等待权限确认');
  assert.equal(f.read().paused,true);
  assert.equal(f.headers.length,0);
  assert.equal(f.submits,0);
});

test('failure after preparation preserves the original and never confirms the stale job',async()=>{
  const f=fixture();f.ready();f.prepare=()=>{f.offline=true};
  await f.scan();
  assert.equal(f.submits,0);
  assert.equal(f.history,0);
  assert.equal(f.read().installedCode,1);
  assert.ok(f.read().queryRetryAt>0);
  f.offline=false;f.prepare=undefined;f.ready();
  await f.scan(true);
  assert.equal(f.read().queryRetryAt,0);
  assert.equal(f.read().status,'有可用更新');
  assert.equal(f.submits,0);
});

test('a paused 0.1.11 subscription recovers from a persisted device error without auto-enabling',async()=>{
  const f=fixture();
  const legacy=f.read();
  delete legacy.queryRetryAt;
  legacy.status='无法核对目标设备上的应用，已保留原应用';
  legacy.paused=true;
  legacy.retry=Date.now()+60000;
  f.store.set('sources',JSON.stringify([legacy]));
  await f.scan();
  assert.equal(f.read().paused,true);
  assert.equal(f.read().queryRetryAt,0);
  assert.equal(f.read().status,'请重新确认');
  assert.equal(f.headers.length,0);
  assert.equal(f.submits,0);
});

test('a changed signing identity pauses before a repository request even within the six-hour interval',async()=>{
  const f=fixture();
  f.row.checked=Date.now();f.store.save(f.row);
  f.state.fingerprint='replacement';
  await f.scan();
  assert.ok(f.read().paused);
  assert.equal(f.read().status,'身份变化，请重新确认');
  assert.equal(f.read().fingerprint,'signer');
  assert.equal(f.headers.length,0);
  assert.equal(f.submits,0);
});

test('checking a single subscription reports only its own progress and never installs', async () => {
  const f = fixture();
  const other = Object.assign(new Source(), { bundle: 'other.app', repo: 'o/other', status: '等待权限确认', paused: true });
  f.store.save(other);
  f.ready();
  const progress = [];
  await f.UpdateFlow.scan(f.context, true, false, f.row.bundle, bundle => progress.push(bundle));
  assert.deepEqual(progress, [f.row.bundle]);
  assert.equal(f.read().status, '有可用更新');
  assert.equal(f.submits, 0);
  assert.equal(f.store.find(other.bundle).revision, other.revision);
  assert.equal(f.store.find(other.bundle).status, '等待权限确认');
});
