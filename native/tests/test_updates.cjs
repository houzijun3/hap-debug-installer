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
  const clock={now:1000};
  const timers=new Map();
  let id=0;
  const progress=loadEts('updates/UpdateProgress',{},{
    Date:{now:()=>clock.now}, setTimeout:fn=>{timers.set(++id,fn);return id}, clearTimeout:key=>timers.delete(key)
  });
  const db={getSync:(k,v)=>memory.get(k)??v,putSync:(k,v)=>memory.set(k,v),flushSync(){}};
  const state={requested:['net'],versionCode:1,versionName:'1',fingerprint:'signer'};
  const f={state,submits:0,history:0,wifi:true,api:[],headers:[],disk:new Map(),permissions:['net']};
  const fs={OpenMode:{},accessSync:p=>f.disk.has(p),renameSync:(a,b)=>{f.disk.set(b,f.disk.get(a));f.disk.delete(a)},
    openSync:path=>({fd:path}),writeSync:(path,data)=>{f.disk.set(path,data);return data.byteLength},
    closeSync(){f.closed=true},unlinkSync:p=>f.disk.delete(p)};
  const net={connection:{getDefaultNet:async()=>1,getNetCapabilities:async()=>({bearerTypes:f.wifi?[1]:[]}),NetBearType:{BEARER_WIFI:1}},
    http:{HttpDataType:{STRING:1},createHttp:()=>({off(){f.detached=true},destroy(){f.destroyed=(f.destroyed||0)+1},request:async(url,opt)=>{
      f.headers.push(opt.header);
      if(!f.api.length)throw Error('interrupted');
      return f.api.shift();
    },on(k,cb){this.cb=cb},async requestInStream(){
      if(f.stream)return f.stream(this.cb);
      for (const bytes of f.chunks || [12]) { clock.now+=60; this.cb(new ArrayBuffer(bytes)); }
      return 200;
    }})}};
  const core={fileIo:fs,hash:{hash:async()=>f.actual||'a'.repeat(64)},fileUri:{getUriFromPath:s=>s}};
  const registry=loadEts('jobs/TaskRegistry');
  const storage=loadEts('updates/Updates',{'../jobs/TaskRegistry':registry,'./UpdateProgress':progress,'./Policy':policy,'@kit.ArkData':{preferences:{getPreferencesSync:()=>db}},
    '@kit.NetworkKit':net,'@kit.CoreFileKit':core},{AppStorage:app});
  const bridge=class {async installedState(){if(f.offline)throw new AppQueryError();return state}};
  const task={id:'job',bundleName:'me.demo',expectedSha256:'a'.repeat(64),versionCode:2,versionName:'2',cachePath:'p'};
  const coordinator={prepare:async()=>{await f.prepare?.();return {...task,stage:1}},
    confirm:async(c,a)=>{assert.ok(a.valid());registry.TaskRegistry.job(task.id)?.commit();f.submits++;await f.submitted?.();if(f.failed) throw Error('failed');
      return {...task,stage:2,installedFingerprint:'signer'}}};
  const {UpdateFlow,Candidate}=loadEts('updates/UpdateFlow',{'../jobs/TaskRegistry':registry,'./UpdateProgress':progress,'./Policy':policy,'./Updates':storage,
    '@kit.CoreFileKit':core,'../jobs/HdcDeviceBridge':{HdcDeviceBridge:bridge,AppQueryError},
    '../installer/RenewalService':{RenewalService:{paused:()=>false}},
    '../jobs/InstallJob':{InstallStage:{SIGNATURE_VERIFIED:1,INSTALLED:2}},
    '../jobs/InstallCoordinator':{InstallCoordinator:coordinator,InstallApproval:class {constructor(j,r,v){this.valid=v}}},
    '../jobs/LocalImport':{LocalImport:{previewsFromUri:async()=>[task],commitPreview:async()=>task,discardPreview(){}}},
    '../jobs/PackageArchive':{PackageArchive:{inspect:async()=>({displayName:'Test'}),permissions:async()=>f.permissions}},
    '../jobs/InstallDeviceCompatibility':{InstallDeviceCompatibility:{confirmPackage:async()=>true}},
    '../jobs/JobStore':{JobStore:{open:async()=>({get:async()=>f.saved,save:async j=>{f.saved=j}})}},'../jobs/JobScheduler':{JobScheduler:{isRunning:()=>false,cancel:async()=>{f.cancelled=true}}},
    '../installer/InstallationHistory':{InstallationHistory:{list:async()=>[],baseline:async(c,b,s)=>s.requested,installed:async()=>f.history++}},
    '../data/AccountService':{AccountService:{current:async()=>({userId:'1',teamId:'2'})}}
  },{AppStorage:app});
  const context={cacheDir:'cache'};
  const store=new storage.Updates(context);
  const row=Object.assign(new Source(),{repo:'owner/repo',identity:'1/2',bundle:'me.demo',title:'Demo',permissions:['net'],
    fingerprint:'signer',account:'["1","2"]',current:'1',installedCode:1});
  store.save(row);
  f.respond=(x)=>f.api.push({header:{etag:'"stable"'},responseCode:200,result:JSON.stringify(x)});
  f.ready=()=>{f.respond({id:2,owner:{id:1},full_name:'owner/repo'});f.respond([release(2)])};
  return Object.assign(f,{registry,store,row,task,UpdateFlow,Candidate,context,Progress:progress.UpdateProgress,timers,clock,scan:(manual=false)=>UpdateFlow.scan(context,manual),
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
      assert.equal(f.read().status,change==='lower'?'本机安装包版本更高':'已是最新版本');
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
  f.Progress.watch(rows=>progress.push(...rows.map(frame=>frame.bundle)));
  await f.UpdateFlow.scan(f.context, true, false, f.row.bundle);
  assert.deepEqual([...new Set(progress)], [f.row.bundle]);
  assert.equal(f.read().status, '有可用更新');
  assert.equal(f.submits, 0);
  assert.equal(f.store.find(other.bundle).revision, other.revision);
  assert.equal(f.store.find(other.bundle).status, '等待权限确认');
});

test('scan reports actual writes at most every 100 ms, then verifies, signs and completes',async()=>{
  const f=fixture(), events=[];
  f.chunks=[3,3,3,3];
  f.Progress.watch(rows=>events.push(rows[0]));
  f.ready();await f.scan();
  assert.deepEqual(events.filter(Boolean).map(x=>x.step),
    ['正在检查','正在下载','正在下载','正在下载','正在校验','正在签名','正在安装','更新完成']);
  assert.deepEqual(events.filter(x=>x?.step==='正在下载').map(x=>[x.bytes,x.total]),[[0,12],[3,12],[9,12]]);
  assert.equal(f.timers.size,1);
  for (const fn of f.timers.values()) fn();
  assert.equal(events.at(-1),undefined);
});

test('cached updates bypass download and verification failures never show success',async()=>{
  const f=fixture(),events=[];
  f.Progress.watch(rows=>events.push(rows[0]?.step));
  f.ready();await f.scan(true);events.length=0;
  f.ready();await f.scan(true);
  assert.deepEqual(events,['正在检查','正在校验',undefined]);
  f.actual='d'.repeat(64);
  f.ready();await f.scan(true);
  assert.equal(events.at(-1),undefined);
  assert.ok(!events.includes('更新完成'));
  assert.equal(f.timers.size,0);
  assert.match(f.read().status,/SHA-256/);
});

test('old callbacks cannot clear a retry, other bundles are isolated, hidden pages resume from a snapshot',()=>{
  const f=fixture();let last;
  const watch=rows=>{last=rows};
  f.Progress.watch(watch);
  const old=new f.Progress(f.row.bundle),other=new f.Progress('other.app');
  old.end(true);
  const delayed=[...f.timers.values()][0];
  const retry=new f.Progress(f.row.bundle);
  delayed();old.stage('正在安装');old.end();
  assert.equal(last.length,2);
  assert.equal(last[0].step,'正在检查');
  f.Progress.unwatch(watch);
  retry.downloaded(0,0);retry.downloaded(121,0);
  assert.equal(last[0].step,'正在检查');
  f.Progress.watch(watch);
  assert.equal(last[0].bytes,121);assert.equal(last[0].total,0);
  f.store.save(f.row,true);retry.stage('正在签名');
  assert.equal(last.length,1);assert.equal(last[0].bundle,'other.app');
  other.end(true);f.Progress.unwatch(watch);
  assert.equal(f.timers.size,0);
  f.Progress.watch(watch);assert.equal(last.length,0);
});

test('full warning only for a new source; signing or channel changes use a short prompt',async()=>{
  const f=fixture(), prompts=[];
  f.ready();
  const item=await f.UpdateFlow.github(f.store,'owner/repo',false);
  await f.UpdateFlow.inspect(f.context,item,'me.demo');
  const ui={getPromptAction:()=>({showDialog:async options=>{prompts.push(options);return {index:0}}})};
  const original={...f.row,pattern:item.source.pattern};
  for (const previous of [undefined,{...original,identity:'3/2'},{...original,identity:'1/3'}]) {
    assert.equal(await f.UpdateFlow.trust(ui,item,previous),false);
    assert.match(prompts.pop().title,/较高风险/);
  }
  for(const prior of [original,{...original,paused:true},{...original,status:'等待权限确认',paused:true},
    {...original,repo:'OWNER/REPO'}]) {
    assert.equal(await f.UpdateFlow.trust(ui,item,prior),true);
    assert.equal(prompts.length,0);
  }
  for (const override of [{preview:true},{fingerprint:'new'},{account:'other'},{pattern:'other'}]) {
    assert.equal(await f.UpdateFlow.trust(ui,item,{...original,...override},true),false);
    assert.equal(prompts.pop().title,'确认订阅变更');
  }
  assert.ok(Policy.sameSettings({...original,paused:true},item.source));
  assert.ok(!Policy.sameSettings({...original,preview:true},item.source));
  assert.ok(!Policy.sameSettings({...original,bundle:'other.app'},item.source));
  assert.equal(f.read().revision,f.row.revision);
});

test('manual update replaces a pending review with the new installed baseline only on success',async()=>{
  const f=fixture();f.permissions.push('camera');f.ready();
  await f.scan();assert.equal(f.read().status,'等待权限确认');
  f.ready();
  const item=await f.UpdateFlow.github(f.store,'owner/repo',false);
  await f.UpdateFlow.inspect(f.context,item,'me.demo');
  item.source.revision=f.read().revision;
  assert.throws(()=>f.UpdateFlow.bind(f.store,item,{...f.task,stage:1}));
  assert.equal(f.read().status,'等待权限确认');
  f.UpdateFlow.bind(f.store,item,{...f.task,stage:2,installedFingerprint:'newKey'});
  const next=f.read();
  assert.equal(next.paused,false);assert.equal(next.status,'已是最新版本');
  assert.equal(next.fingerprint,'newKey');assert.equal(next.installedCode,2);
  assert.deepEqual([...next.permissions],['net','camera']);
  assert.equal(next.seen,f.task.expectedSha256);
});

test('missing digest on an upgrade stays manual without showing the full risk dialog',async()=>{
  const f=fixture();f.ready();
  const item=await f.UpdateFlow.github(f.store,'owner/repo',false);
  item.digest='';
  await f.UpdateFlow.inspect(f.context,item,'me.demo');
  item.source.revision=f.row.revision;
  assert.ok(await f.UpdateFlow.trust({},item,f.row));
  f.UpdateFlow.bind(f.store,item);
  assert.equal(f.read().paused,true);assert.match(f.read().status,/无可信摘要/);
  assert.equal(f.submits,0);
});

test('an approved channel change preserves user pause and a late installation never restores a removed source',async()=>{
  const f=fixture();f.ready();
  const item=await f.UpdateFlow.github(f.store,'owner/repo',true);
  await f.UpdateFlow.inspect(f.context,item,'me.demo');
  item.source.revision=f.row.revision;
  f.UpdateFlow.bind(f.store,item,undefined,true);
  assert.equal(f.read().preview,true);
  assert.equal(f.read().paused,true);
  assert.equal(f.read().status,'');
  f.store.save(f.read(),true);
  f.UpdateFlow.bind(f.store,item,{...f.task,stage:2,installedFingerprint:'signer'});
  assert.equal(f.read(),undefined);
});

test('an interrupted download removes progress and temp file before a successful retry',async()=>{
  const f=fixture();let snapshot=[];
  f.Progress.watch(rows=>{snapshot=rows});
  f.ready();f.chunks=[4];await f.scan();
  assert.match(f.read().status,/下载未完成/);
  assert.equal(snapshot.length,0);assert.equal(f.disk.size,0);assert.equal(f.history,0);
  f.ready();f.chunks=[4,8];await f.scan(true);
  assert.equal(f.read().status,'有可用更新');assert.equal(snapshot.length,0);
});

test('cancel a stalled stream, ignore late bytes, defer background but permit manual retry', async () => {
  const f = fixture();
  let frame, late, signal;
  f.Progress.watch(rows => { frame = rows[0]; });
  const started = new Promise(resolve => { signal = resolve; });
  f.stream = cb => {
    late = cb;
    cb(new ArrayBuffer(4));
    signal();
    return new Promise(() => {});
  };
  f.ready();
  const scan = f.scan();
  await started;
  const id = frame.id;
  f.UpdateFlow.cancel(f.context, f.row.bundle, 'stale');
  assert.equal(frame.step, '正在下载');
  f.UpdateFlow.cancel(f.context, f.row.bundle, id);
  await scan;
  assert.ok(f.closed && f.detached && f.destroyed === 3);
  late(new ArrayBuffer(8));
  assert.equal(f.disk.size, 0);
  assert.equal(frame, undefined);
  assert.equal(f.read().revision, f.row.revision);
  assert.equal(f.submits, 0);
  await f.scan();
  assert.equal(f.headers.length, 2);
  f.stream = undefined;
  f.ready();
  await f.scan(true);
  assert.equal(f.read().status, '有可用更新');
});

test('signing cancellation drains safely; a committed install ignores cancellation', async () => {
  for (const step of ['prepare', 'submitted']) {
    const f = fixture();
    let frame;
    f.Progress.watch(rows => { frame = rows[0]; });
    f[step] = () => {
      assert.equal(frame.cancellable, step === 'prepare');
      f.UpdateFlow.cancel(f.context, f.row.bundle, frame.id);
      assert.equal(frame.step, step === 'prepare' ? '正在取消' : '正在安装');
    };
    f.ready();
    await f.scan();
    assert.equal(f.submits, step === 'prepare' ? 0 : 1);
    assert.equal(!!f.cancelled, step === 'prepare');
    assert.equal(f.history, f.submits);
    assert.equal(f.registry.TaskRegistry.get('app:' + f.row.bundle), undefined);
  }
});

test('lost receipt is reconciled after restart without a second submission', async () => {
  const f = fixture();
  f.failed = true;
  f.ready();
  await f.scan();
  assert.equal(f.store.get('submitted:' + f.row.bundle), f.task.id);
  assert.equal(f.cancelled, undefined);
  f.saved = {...f.task, stage:2, sourceUrl:'local', installedUpdateTime:99, installedFingerprint:'signer'};
  Object.assign(f.state, {versionCode:2, versionName:'2', updateTime:99});
  await f.scan(true);
  assert.equal(f.history, 1);
  assert.equal(f.submits, 1);
  assert.equal(f.store.get('submitted:' + f.row.bundle), '');
});

test('Orahako prerelease changes preserve the unsigned HAP variant and separate shell versions',()=>{
  const tags=['0.15.0-canary.38','0.15.0-canary.39','0.15.0-rc.1','0.15.0-rc.3','0.15.0','0.16.0-alpha.1','0.16.0-beta.2'];
  const old='app-harmony-#-canary.38-unsigned.hap';
  for (const version of tags) {
    const item=hap('app-harmony-'+version+'-unsigned.hap');
    const signed=hap('app-harmony-'+version+'-signed.hap');
    assert.equal(Policy.match([signed,item],old,'v'+version),item);
    assert.equal(Policy.match([item,item],old,'v'+version),undefined);
  }
  const rows=tags.slice(0,4).map((tag,i)=>release(i+1,{tag_name:'v'+tag,prerelease:true,
    assets:[hap('app-harmony-'+tag+'-unsigned.hap')]}));
  rows.push(release(5,{assets:[]}));
  assert.equal(Policy.newest(rows,true).tag_name,'v0.15.0-rc.3');
  assert.equal(Policy.newest(rows,false),undefined);
  for(const [tag,version,code] of [['canary.39','0.1.2',1000002],['rc.3','0.2.0',1000003]]){
    const row=Object.assign(new Source(),{repo:'Youwenqwq/orahako',bundle:'me.uwen.orahako',
      tag:'v0.15.0-'+tag,current:version,installedCode:code,latestCode:code,latest:version});
    assert.match(Policy.packageStatus(row),/酸橙盒内/);
  }
});
test('migration retries only legacy selection failures, not intentional or safety pauses',()=>{
  for (const status of ['请手动选择 HAP 文件','','等待权限确认','身份变化，请重新确认']){
    const row={pattern:'app-harmony-#-canary.38-unsigned.hap',seen:'previous',paused:true,status,checked:123,retry:456};
    Policy.migrate(row);
    assert.equal(row.pattern,'app-harmony-#-unsigned.hap');
    assert.equal(row.seen,'');
    assert.equal(row.paused,status!=='请手动选择 HAP 文件');
    assert.equal(row.checked,row.paused?123:0);
    row.seen='verified';Policy.migrate(row);assert.equal(row.seen,'verified');
  }
});
test('replacement under the same tag has to pass digest inspection again',async()=>{
  const f=fixture();f.task.versionCode=1;f.ready();await f.scan(true);
  assert.equal(f.read().seen,'a'.repeat(64));
  f.ready();f.api[1].result=JSON.stringify([release(2,{assets:[{...hap(),digest:'sha256:'+'b'.repeat(64)}]})]);
  f.task.versionCode=2;await f.scan(true);
  assert.match(f.read().status,/SHA-256 不匹配/);assert.equal(f.read().seen,'');assert.equal(f.submits,0);
});

test('tag normalization retains numeric architecture and device variants',()=>{
  const variant=Policy.pattern('app-0.2.1-canary.3-x86_64-tablet-1.5.hap','v0.2.1-canary.3');
  assert.equal(variant,'app-#-x86_64-tablet-1.5.hap');
  const next=hap('app-0.2.1-rc.4-x86_64-tablet-1.5.hap');
  assert.equal(Policy.match([next,hap('app-0.2.1-rc.4-x86_32-tablet-1.5.hap'),
    hap('app-0.2.1-rc.4-x86_64-tablet-1.6.hap')],variant,'v0.2.1-rc.4'),next);
});
