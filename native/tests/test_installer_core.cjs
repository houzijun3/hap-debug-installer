const {test} = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const {loadEts} = require('./load_ets.cjs');
const jobs = loadEts('jobs/InstallJob');
function storage() { const values = new Map(); return {get:k=>values.get(k),setOrCreate:(k,v)=>values.set(k,v)}; }
const {RenewalPolicy,RenewalProof}=loadEts('installer/RenewalPolicy');
function proof() { return Object.assign(new RenewalProof(),{enabled:true,account:'a',currentAccount:'a',version:7,installedVersion:7,installedAt:100,currentInstalledAt:100,fingerprint:'A'.repeat(64),currentFingerprint:'A'.repeat(64),expiresAt:1800000000+7*86400}); }
test('automatic renewal requires exact build/account/receipt and verified seven-day deadline',()=>{
 const p=proof();assert.equal(RenewalPolicy.reason(p,1800000000),'');
 for(const change of [{enabled:false},{account:'b'},{installedVersion:8},{currentInstalledAt:101},{currentFingerprint:'B'.repeat(64)},{expiresAt:0},{expiresAt:Infinity},{expiresAt:NaN},{expiresAt:1800000000+7*86400+1},{retryAfter:1800000001}])
  assert.notEqual(RenewalPolicy.reason(Object.assign(proof(),change),1800000000),'',JSON.stringify(change));
 assert.equal(RenewalPolicy.reason(Object.assign(proof(),{expiresAt:1799999999}),1800000000),'','expiry does not authorize destructive recovery');
});
test('file requests preserve each caller and drain all holds on ability destruction',async()=>{
 const {InstallRequests:R,InstallResponse}=loadEts('installer/InstallRequests',{}, {AppStorage:storage()});
 const out=[];R.configure(async(a,b)=>out.push([a.callerCode,a.requestId,b.status]));
 R.receive({uri:'file://one',parameters:{'ohos.extra.param.key.callerRequestCode':'17',requestId:'one'}});
 R.receive({parameters:{'ability.params.stream':['file://two'],'ohos.extra.param.key.callerRequestCode':18,requestId:'two'}});
 assert.equal(R.current().uri,'file://one');const result=new InstallResponse();result.status='installed';
 await R.finish(R.current().id,result);assert.equal(R.current().uri,'file://two');
 await R.finish(R.current().id,new InstallResponse());assert.deepEqual(out,[['17','one','installed'],['18','two','cancelled']]);
 R.receive({uri:'file://three'});assert.equal(R.dispose().length,1);assert.equal(R.pending(),false);
});
test('opening the installed app preserves foreground and returns the caller result on termination', async () => {
  const calls = [];
  const { default: Ability } = loadEts('entryability/InstallAbility', {
    '@kit.AbilityKit': { UIAbility: class {} },
    '../installer/InstallRequests': { InstallRequests: { pending: () => false, revision: () => 1 } },
    '../installer/InstallerRuntime': { InstallerRuntime: { session: () => 1, completionPending: () => false, complete: async (context, s, r, result) => {
      calls.push('entry');
      if (result) await context.terminateSelfWithResult(result); else await context.terminateSelf();
    } } },
    '../installer/InstallerSetup': { InstallerSetup: { resume: async () => calls.push('resume') } },
    '../installer/RenewalService': { RenewalService: { paused: () => false, busy: () => false } },
    '../jobs/BackgroundInstallTask': { BackgroundInstallTask: { acquire: async () => {}, release: async () => {} } }
  });
  const ability = new Ability();
  ability.context = {
    moveAbilityToBackground: async () => calls.push('move'),
    backToCallerAbilityWithResult: async (_, code) => calls.push('caller:' + code),
    terminateSelf: async () => calls.push('close'),
    terminateSelfWithResult: async result => calls.push('result:' + result.want.parameters.requestId)
  };
  const request = { callerCode: '17', requestId: 'original' };
  await ability.complete(request, { status: 'installed', opened: true });
  assert.deepEqual(calls.splice(0), ['entry', 'result:original']);
  await ability.complete(request, { status: 'installed', opened: false });
  assert.deepEqual(calls.splice(0), ['entry', 'result:original']);
  await ability.complete({ callerCode: '' }, { status: 'installed', opened: true });
  assert.deepEqual(calls, ['entry', 'close']);
});
function historyFixture() {
 const f={files:new Map(),prefs:new Map(),pruned:[],copied:[],badCopy:false,full:false};const context={filesDir:'/sandbox'};
 const digest=b=>crypto.createHash('sha256').update(b).digest('hex');
 const io={accessSync:p=>f.files.has(p),mkdirSync:p=>f.files.set(p,''),statSync:p=>({size:Buffer.byteLength(f.files.get(p)||'')}),
  copyFile:async(a,b)=>{if(f.full)throw Error('no space');f.copied.push([a,b]);f.files.set(b,f.badCopy?'corrupt':f.files.get(a));},
  renameSync:(a,b)=>{f.files.set(b,f.files.get(a));f.files.delete(a);},unlinkSync:p=>f.files.delete(p)};
 f.icons=new Set();
 const {InstallationHistory:H,InstallationRecord}=loadEts('installer/InstallationHistory',{
  './HistoryIcons':{HistoryIcons:{capture:async(_c,b,v,p)=>{assert.ok(f.files.has(p));f.icons.add(b+':'+v);},
    remove:(_c,b,v)=>f.icons.delete(b+':'+v)}},
  '@kit.ArkData':{preferences:{getPreferencesSync:()=>({getSync:(k,v)=>f.prefs.get(k)??v,putSync:(k,v)=>f.prefs.set(k,v),flush:async()=>{if (f.failFlush) throw Error('disk full');}}),getPreferences:async()=>({get:async(k,v)=>f.prefs.get(k)??v,put:async(k,v)=>f.prefs.set(k,v),flush:async()=>{}})}},
  '@kit.CoreFileKit':{fileIo:io,hash:{hash:async p=>{if(!f.files.has(p))throw Error('missing');return digest(f.files.get(p));}}},
  '../jobs/InstallJob':jobs,'../jobs/JobStore':{JobStore:{open:async()=>({pruneCompleted:async(_c,id)=>{f.pruned.push(id);f.files.delete(f.job.cachePath);}})}},
  '../jobs/InstalledSigningExpiry':{InstalledSigningExpiry:{read:async()=>1900000000}},
  '../jobs/StorageBudget':{StorageBudget:{require:async()=>{if(f.full)throw Error('no space');}}},
  '../jobs/LocalBundles':{LocalBundles:{isSelfBundle:b=>b==='io.github.houzijun3.hapdebuginstaller'}},
  '../data/AccountService':{AccountService:{current:async()=>({userId:'u',teamId:'t'})}}
 },{AppStorage:storage()});
 f.H=H;f.context=context;f.record=()=>new InstallationRecord();
 f.job=Object.assign(new jobs.InstallJob(),{id:'local:one',bundleName:'com.example.app',assetName:'Example.hap',versionCode:7,versionName:'1.0',stage:jobs.InstallStage.INSTALLED,cachePath:'/sandbox/install-jobs/original.hap',expectedSha256:digest('original'),installedUpdateTime:100,installedFingerprint:'A'.repeat(64)});
 f.files.set(f.job.cachePath,'original');return f;
}
test('keep original archives and checksums bytes before job cleanup, then detects tampering',async()=>{
 const f=historyFixture();const row=await f.H.installed(f.context,f.job,true);
 assert.equal(row.autoRenew,true);assert.equal(f.files.get(row.originalPath),'original');assert.deepEqual(f.pruned,[f.job.id]);
 assert.equal(await f.H.validOriginal(f.context,row),true);f.files.set(row.originalPath,'tampered');assert.equal(await f.H.validOriginal(f.context,row),false);
});
test('complete without retention preserves history; installer itself always keeps original',async()=>{
 const f=historyFixture();const row=await f.H.installed(f.context,f.job,false);assert.equal(row.originalPath,'');assert.equal(row.autoRenew,false);assert.equal(row.events.length,1);
 const g=historyFixture();g.job.bundleName='io.github.houzijun3.hapdebuginstaller';assert.ok((await g.H.installed(g.context,g.job,false)).originalPath);
});
for(const mode of ['badCopy','full'])test('failed archive never prunes the only original: '+mode,async()=>{
 const f=historyFixture();f[mode]=true;await assert.rejects(f.H.installed(f.context,f.job,true));assert.equal(f.files.get(f.job.cachePath),'original');assert.equal(f.pruned.length,0);assert.equal((await f.H.list(f.context)).length,0);
});
test('recording a completed renewal respects disabled automation and removing original preserves history',async()=>{
 const f=historyFixture();let row=await f.H.installed(f.context,f.job,true);row.autoRenew=false;await f.H.update(f.context,row);
 f.files.set(f.job.cachePath,'original');f.job.renewalRequestedAt=1;f.job.installedUpdateTime=200;
 row=await f.H.installed(f.context,f.job,true);assert.equal(row.autoRenew,false);assert.equal(row.events.length,2);
 await f.H.forgetOriginal(f.context,row.bundleName);row=(await f.H.list(f.context))[0];assert.equal(row.events.length,2);assert.equal(row.originalPath,'');assert.equal(row.autoRenew,false);
});
test('thumbnail survives cleanup without package retention but follows version and history deletion',async()=>{
 const f=historyFixture();f.job.installedFingerprint='';await f.H.installed(f.context,f.job,false);
 const key=f.job.bundleName+':';assert.deepEqual([...f.icons],[key+'7']);
 f.files.set(f.job.cachePath,'original');f.job.versionCode=8;f.job.installedUpdateTime=200;
 const row=await f.H.installed(f.context,f.job,false);assert.deepEqual([...f.icons],[key+'8']);
 await f.H.remove(f.context,row,true);assert.equal(f.icons.size,0);
});
test('a pending receipt prevents deleting its original',async()=>{
 const f=historyFixture();const row=await f.H.installed(f.context,f.job,true);row.pendingJobId='pending';await f.H.update(f.context,row);await assert.rejects(f.H.forgetOriginal(f.context,row.bundleName),/等待/);assert.equal(await f.H.validOriginal(f.context,row),true);
});
function renewalFixture() {
 const f={account:{userId:'u',teamId:'t'},rows:[],calls:[],pending:new Map(),interactive:false};
 const account=JSON.stringify(['u','t']);const self='io.github.houzijun3.hapdebuginstaller';
 f.make=(bundle)=>({bundleName:bundle,account,autoRenew:true,sha256:'a'.repeat(64),originalPath:'/sandbox/'+bundle+'.hap',versionCode:7,installedAt:100,fingerprint:'A'.repeat(64),expiresAt:Date.now()/1000+86400,retryAfter:0,pendingJobId:''});
 class Bridge{static async withHostWork(work){return work();} static deviceLinked(){return !f.offline;}async connected(){return !f.offline;}
  async installedState(){if (!f.state) throw Error('incomplete list');return f.state;}
  async installedSigningIdentity(b){if(f.missing)return undefined;if(f.preflight)await f.preflight();return f.actual||{versionCode:7,updateTime:100,fingerprint:'A'.repeat(64)};}}
 const store={get:async id=>f.pending.get(id),save:async job=>{f.pending.set(job.id,job);},forget:async id=>f.pending.delete(id),listAll:async()=>[...f.pending.values()]};
 const {RenewalService:R}=loadEts('installer/RenewalService',{
  '../data/CertificateQuota':loadEts('data/CertificateQuota'),
  '../data/SigningIdentity':{SigningIdentityRecovery:{rotatedLeaves:async()=>f.leaves||[],retryCertificate:async()=>{f.retry=true;},rememberLimit:async()=>{f.limit=true;}}},
  '../jobs/InstalledSigningExpiry':{InstalledSigningExpiry:{read:async()=>f.expiry || 0}},
  '@kit.CoreFileKit':{fileUri:{getUriFromPath:x=>x}},'./RenewalPolicy':{RenewalPolicy,RenewalProof},
  './InstallationHistory':{InstallationHistory:{setRenewalState:async(_c,r,id,message,retry,expiry=r.expiresAt)=>{
    Object.assign(r,{pendingJobId:id,lastError:message,retryAfter:retry,expiresAt:expiry});
  },clearRenewalFailure:async(_c,r,clearPending=false)=>{r.lastError='';r.retryAfter=0;if(clearPending)r.pendingJobId='';},
  setAutoRenew:async(_c,r,enabled)=>{r.autoRenew=enabled;if(!enabled){r.lastError='';r.retryAfter=0;}},
  remove:async(_c,r)=>{r.autoRenew=false;r.uninstalled=true;},list:async()=>f.rows,update:async(_c,r)=>{const i=f.rows.findIndex(x=>x.bundleName===r.bundleName);f.rows[i]=r;},validOriginal:async()=>!f.corrupt,installed:async(_c,j)=>{f.calls.push('saved:'+j.bundleName);}}},
  './InstallRequests':{InstallRequests:{pending:()=>f.interactive,localPending:()=>!!f.local}},'./SelfRenewal':{SelfRenewal:{BUNDLE:self}},
  '../data/AccountService':{AccountService:{current:async()=>f.account}},
  '../jobs/JobStore':{JobStore:{open:async()=>store}},'../jobs/SelfInstallRecovery':{SelfInstallRecovery:{reconcile:async()=>{},confirmed:async()=>!!f.confirmed}},
  '../jobs/BackgroundInstallTask':{BackgroundInstallTask:{acquire:async()=>{},release:async()=>{}}},
  '../jobs/HdcDeviceBridge':{HdcDeviceBridge:Bridge},'../jobs/InstallJob':jobs,
  '../jobs/LocalImport':{LocalImport:{previewsFromUri:async(_c,path)=>{const r=f.rows.find(x=>x.originalPath===path);return [{...r,cachePath:path}];},
   commitPreview:async(_c,_s,p)=>({...p,id:p.bundleName,stage:jobs.InstallStage.QUEUED}),discardPreview(){}}},
  '../jobs/InstallCoordinator':{InstallCoordinator:{recovered:async()=>{},run:async(_c,id)=>{f.calls.push(id);if(f.onInstall)await f.onInstall(id);return {...f.pending.get(id),stage:jobs.InstallStage.INSTALLED};}}}
 },{AppStorage:storage()});f.R=R;f.self=self;return f;
}
test('renewal processes other apps first and itself last',async()=>{const f=renewalFixture();f.rows=[f.make(f.self),f.make('com.a.app'),f.make('com.b.app')];await f.R.run({});assert.deepEqual(f.calls.filter(x=>!x.startsWith('saved:')),['com.a.app','com.b.app',f.self]);});
test('interactive invocation during preflight pauses automatic submission',async()=>{const f=renewalFixture();f.rows=[f.make('com.a.app')];f.preflight=async()=>{f.interactive=true;};await f.R.run({});assert.equal(f.calls.length,0);});
test('account change and user invocation stop subsequent automatic renewals',async()=>{
 for(const mode of ['account','interactive']){const f=renewalFixture();f.rows=[f.make('com.a.app'),f.make('com.b.app')];f.onInstall=async()=>{if(mode==='account')f.account={userId:'other',teamId:'t'};else f.interactive=true;};await f.R.run({});assert.deepEqual(f.calls.filter(x=>!x.startsWith('saved:')),['com.a.app']);}
});
test('external version or timestamp change cannot authorize old-package renewal',async()=>{
 for(const state of [{versionCode:8,updateTime:100,fingerprint:'A'.repeat(64)},{versionCode:7,updateTime:200,fingerprint:'A'.repeat(64)}]){const f=renewalFixture();f.rows=[f.make('com.a.app')];f.actual=state;await f.R.run({});assert.equal(f.calls.length,0);await assert.rejects(f.R.checkResult({},'com.a.app'),/没有待核对/);}
});
test('corrupt retained originals pause automation without install calls',async()=>{const f=renewalFixture();f.rows=[f.make('com.a.app')];f.corrupt=true;await f.R.run({});assert.equal(f.calls.length,0);assert.equal(f.rows[0].autoRenew,false);});
test('completed pending submission reconciles without resubmitting',async()=>{const f=renewalFixture();const r=f.make('com.a.app');r.pendingJobId='pending';f.rows=[r];f.actual={versionCode:7,updateTime:200,fingerprint:r.fingerprint};f.pending.set('pending',{bundleName:r.bundleName,versionCode:7,expectedSha256:r.sha256,renewalRequestedAt:1,installedUpdateTime:200,installedFingerprint:r.fingerprint,stage:jobs.InstallStage.INSTALLED});await f.R.run({});assert.deepEqual(f.calls,['saved:com.a.app']);});
function interruptedRenewal(f,stage) {
 const r=f.make(f.self); r.pendingJobId='old';f.rows=[r];
 const job=Object.assign(new jobs.InstallJob(),{id:'old',sourceUrl:'local',bundleName:r.bundleName,
  versionCode:r.versionCode,expectedSha256:r.sha256,renewalRequestedAt:1,stage,
  lastError:'Error: Error: AGC 拒绝请求：[AppGalleryConnectProvisionService]certificate number exceeds limit.'});
 f.pending.set('old',job);
 return job;
}
test('upgrade releases a rejected renewal offline without deleting the retained original or changing opt-in',async()=>{
 for (const stage of [jobs.InstallStage.TERMINAL_ERROR,jobs.InstallStage.WAITING_CERTIFICATE]){
  const f=renewalFixture();f.offline=true;
  const job=interruptedRenewal(f,stage);const row=f.rows[0];row.expiresAt=0;
  await f.R.recoverFailures({});await f.R.recoverFailures({});
  assert.equal(row.pendingJobId,'');assert.equal(row.lastError,'调试证书数量已达上限');
  assert.equal(f.pending.size,0);assert.equal(job.stage,jobs.InstallStage.TERMINAL_ERROR);assert.equal(f.limit,true);
  assert.equal(row.autoRenew,true);assert.equal(row.originalPath,f.make(f.self).originalPath);assert.deepEqual(f.calls,[]);
 }
});
test('disabling renewal clears an unsubmitted terminal task after automatic reconciliation', async()=>{
 const f=renewalFixture(), row=f.make('com.example.app'); row.pendingJobId='pending'; row.lastError='续签失败'; f.rows=[row];
 f.pending.set('pending',{id:'pending',bundleName:row.bundleName,versionCode:row.versionCode,expectedSha256:row.sha256,
   renewalRequestedAt:1,sourceUrl:'local',stage:jobs.InstallStage.TERMINAL_ERROR,lastError:'续签失败'});
 await f.R.disableAutoRenew({},row);
 assert.equal(row.autoRenew,false); assert.equal(row.pendingJobId,''); assert.equal(row.lastError,'');
 assert.equal(f.pending.size,0); assert.equal(row.originalPath,f.make(row.bundleName).originalPath);
});
test('disabling renewal never clears a submitted task that still needs reconciliation', async()=>{
 const f=renewalFixture(), row=f.make('com.example.app'); row.pendingJobId='pending'; f.rows=[row];
 f.pending.set('pending',{id:'pending',bundleName:row.bundleName,versionCode:row.versionCode,expectedSha256:row.sha256,
   renewalRequestedAt:1,sourceUrl:'local',stage:jobs.InstallStage.INSTALLING,renewalInstallBaseline:row.installedAt,
   lastError:'续签失败',stageHistory:[{stage:jobs.InstallStage.INSTALLING,at:101}]});
 await assert.rejects(f.R.disableAutoRenew({},row),/仍可能恢复|仍在处理中/);
 assert.equal(row.autoRenew,true); assert.equal(row.pendingJobId,'pending'); assert.equal(f.pending.size,1);
});
test('submitted renewal only reconciles receipts, even when a previous failure mentions quota',async()=>{
 const f=renewalFixture(); const j=interruptedRenewal(f,jobs.InstallStage.RETRYABLE_ERROR);
 j.renewalInstallBaseline=100;j.stageHistory=[{stage:jobs.InstallStage.INSTALLING,at:101}];
 await f.R.recoverFailures({}); await f.R.run({});
 assert.equal(f.rows[0].pendingJobId,'old');assert.deepEqual(f.calls,[]);
 f.confirmed=true; f.actual={versionCode:7,updateTime:110,fingerprint:f.rows[0].fingerprint};
 await f.R.checkResult({},f.self);assert.deepEqual(f.calls,['saved:'+f.self]);
});
test('expiry checks cannot create a job, even without a receipt',async()=>{
 const f=renewalFixture(); const row=f.make('com.example.app');row.expiresAt=0;f.rows=[row];
 await assert.rejects(f.R.checkExpiry({},row),/未找到/);
 f.expiry=1922222222;await f.R.checkExpiry({},row);assert.equal(row.expiresAt,f.expiry);
 assert.equal(f.pending.size,0);assert.deepEqual(f.calls,[]);assert.equal(f.retry,undefined);
});
function nativeRuntime() {
 const {JobFailure}=loadEts('jobs/JobRunner',{'./InstallJob':jobs});
 const f={installs:0,uninstalls:0,state:{versionCode:7,updateTime:100,fingerprint:'A'.repeat(64),appIdentifier:'same'}};
 const bridge={connected:async()=>true,installedVersion:async()=>f.state.versionCode,installedSigningIdentity:async()=>f.state,install:async()=>{f.installs++;throw Error('signature rejected: code: 9568264');},uninstall:async()=>{f.uninstalls++;throw Error('forbidden');}};
 const {NativeJobRuntime:N}=loadEts('jobs/NativeJobRuntime',{
  '../data/AccountService':{AccountService:{current:async()=>({userId:'u'})}},
  '../installer/InstallationHistory':{InstallationHistory:{list:async()=>[f.row]}},
  './InstallJob':jobs,'./JobRunner':{JobFailure},'./JobCancellation':{JobCancellation:{assertActive(){}}},
  './InstalledAppRegistry':{InstalledSigningIdentity:class{}},'./InstallTaskState':{InstallTaskState:{installProgress(){}}},
  './LocalBundles':{LocalBundles:{isSelfBundle:()=>false,liveInstalledVersion:()=>7,isKnown:()=>true}},
  '../data/AgcProfile':{AgcProfile:{signingFingerprint:async()=>f.candidate||'B'.repeat(64),appIdentifier:()=>f.identifier||'other'}}
 },{setTimeout,clearTimeout});
 f.runtime=new N({filesDir:'/sandbox'},{save:async()=>{}},{userId:'u'},bridge);
 f.job=Object.assign(new jobs.InstallJob(),{bundleName:'com.example.app',versionCode:7,profilePath:'/sandbox/p',reinstallRequired:true,sourceUrl:'local',signedPath:'/sandbox/signed.hap'});return f;
}
test('signature incompatibility remains blocked even with a legacy data-loss approval',async()=>{
 const f=nativeRuntime();f.job.allowDataLoss=true;await assert.rejects(f.runtime.assertCompatibleUpdate(f.job),/原应用已保留/);assert.equal(f.installs,0);assert.equal(f.uninstalls,0);assert.equal(f.job.allowDataLoss,false);
});
test('same-app identity or matching certificate permits only compatible overwrite',async()=>{for(const mode of ['certificate','app']){const f=nativeRuntime();if(mode==='certificate')f.candidate='A'.repeat(64);else f.identifier='same';await f.runtime.assertCompatibleUpdate(f.job);assert.equal(f.uninstalls,0);}});
test('system signature rejection is never retried or converted into uninstall',async()=>{
 const f=nativeRuntime();f.job.versionCode=8;await assert.rejects(f.runtime.installWithRecovery(f.job,f.job.signedPath,()=>{}),/signature/);assert.equal(f.installs,1);assert.equal(f.uninstalls,0);
});

test('an interrupted renewal cannot replace a subsequent external installation', async () => {
  for (const stage of [jobs.InstallStage.INSTALLING, jobs.InstallStage.INSTALLED]) {
    const f = renewalFixture(), row = f.make('com.a.app');
    row.pendingJobId = 'pending'; f.rows = [row];
    f.actual = {versionCode:7, updateTime:300, fingerprint:row.fingerprint};
    f.pending.set('pending',{bundleName:row.bundleName, versionCode:7, expectedSha256:row.sha256,
      renewalRequestedAt:1, installedUpdateTime:200, installedFingerprint:row.fingerprint, stage});
    await f.R.run({});
    await assert.rejects(f.R.checkResult({}, row.bundleName), /已保留/);
    assert.deepEqual(f.calls, []);
  }
});
test('an account switch during preparation stops even the first pending install', async () => {
  const f=renewalFixture(); f.rows=[f.make('com.a.app')];
  f.preflight=async()=>{f.account={userId:'other',teamId:'t'};};
  await f.R.run({}); assert.deepEqual(f.calls, []);
});

test('local picker keeps ownership across external requests and pauses renewals until handoff', async () => {
  const { InstallRequests: requests } = loadEts('installer/InstallRequests', {}, { AppStorage: storage() });
  const picked = { cachePath: '/cache/selected.hap' };
  requests.stageLocal(picked);
  assert.throws(() => requests.stageLocal({}), /已有本地安装请求/);
  requests.receive({ uri: 'file://another.hap' });
  assert.equal(requests.current().uri, 'file://another.hap');
  requests.dispose();
  const f = renewalFixture();
  f.rows = [f.make('com.example.app')];
  f.local = requests.localPending();
  await f.R.run({});
  assert.equal(f.calls.length, 0);
  assert.equal(requests.takeLocal(), picked);
  assert.equal(requests.takeLocal(), undefined);
  f.local = requests.localPending();
  await f.R.run({});
  assert.deepEqual(f.calls, ['com.example.app', 'saved:com.example.app']);
});

test('stale toggle cannot replace a pending receipt or an updated installation', async () => {
  const f = historyFixture();
  const row = await f.H.installed(f.context, f.job, true);
  await f.H.setAutoRenew(f.context, row, false);
  assert.equal((await f.H.list(f.context))[0].autoRenew, false);
  for (const change of [{ pendingJobId: 'pending' }, { installedAt: 200 }]) {
    await f.H.update(f.context, { ...row, ...change });
    await assert.rejects(f.H.setAutoRenew(f.context, row, false), /已更新/);
    assert.equal((await f.H.list(f.context))[0].autoRenew, true);
  }
});
test('disabling automatic renewal clears a failed warning but keeps the installation record', async () => {
  const f = historyFixture();
  const row = await f.H.installed(f.context, f.job, true);
  row.lastError = '续签失败'; row.retryAfter = 12345;
  await f.H.update(f.context, row);
  await f.H.setAutoRenew(f.context, row, false);
  const saved = (await f.H.list(f.context))[0];
  assert.equal(saved.autoRenew, false);
  assert.equal(saved.lastError, '');
  assert.equal(saved.retryAfter, 0);
  assert.equal(saved.originalPath, row.originalPath);
});
test('a legacy disabled record can clear its stale renewal warning without deleting history', async () => {
  const f = historyFixture();
  const row = await f.H.installed(f.context, f.job, true);
  row.autoRenew = false; row.lastError = '旧续签失败'; row.retryAfter = 99;
  await f.H.update(f.context, row);
  await f.H.clearRenewalFailure(f.context, row);
  const saved = (await f.H.list(f.context))[0];
  assert.equal(saved.lastError, '');
  assert.equal(saved.retryAfter, 0);
  assert.equal(saved.originalPath, row.originalPath);
});
test('invalid local file is shown once and never consumes an external request', () => {
  const { InstallRequests: requests } = loadEts('installer/InstallRequests', {}, { AppStorage: storage() });
  requests.stageLocalFailure('invalid');
  requests.receive({ uri: 'file://another.hap' });
  assert.equal(requests.localPending(), true);
  assert.equal(requests.takeLocalFailure(), 'invalid');
  assert.equal(requests.localPending(), false);
  assert.equal(requests.current().uri, 'file://another.hap');
});

test('only confirmed local removal clears renewal, even before the renewal window', async () => {
  for (const scenario of ['offline', 'unknown', 'unsigned', 'removed', 'loggedOut']) {
    const f = renewalFixture(), row = f.make('com.example.installed');
    f.rows = [row]; row.expiresAt += 86400 * 100;
    f.missing = true; f.offline = scenario === 'offline';
    if (scenario === 'loggedOut') f.account = undefined;
    if (scenario !== 'unknown') f.state = {versionCode: scenario === 'unsigned' ? 7 : 0};
    await f.R.run({});
    assert.equal(row.autoRenew, !['removed', 'loggedOut'].includes(scenario));
    assert.deepEqual(f.calls, []);
  }
});
test('removal clears the retained file and history, stale observations cannot disable a new install', async () => {
  const f = historyFixture();
  const saved = await f.H.installed(f.context, f.job, true);
  await f.H.remove(f.context, {...saved, installedAt: saved.installedAt - 1});
  assert.equal((await f.H.list(f.context))[0].autoRenew, true);
  await f.H.remove(f.context, saved);
  assert.equal((await f.H.list(f.context)).length, 0);
  assert.equal(f.files.has(saved.originalPath), false);
  await assert.rejects(f.H.setAutoRenew(f.context, saved, true));
});

test('a new file retires a stale failure with its own result and keeps active installs intact', async () => {
  const {InstallRequests:R,InstallResponse} = loadEts('installer/InstallRequests', {}, {AppStorage:storage()});
  const responses = [];
  R.configure(async (req,res) => responses.push([req.uri,res.status]));
  R.receive({uri:'file://broken.hap'});
  const first = R.current().id;
  assert.equal(R.superseded(first,'blocked'),false);
  R.receive({uri:'file://new.hap'});
  for (const phase of ['checking','preparing','ready','installing','success']) assert.equal(R.superseded(first,phase),false);
  for (const phase of ['blocked','retry','connect','login']) assert.ok(R.superseded(first,phase));
  await R.finish(first,Object.assign(new InstallResponse(),{status:'failed'}));
  assert.equal(R.current().uri,'file://new.hap');
  assert.deepEqual(responses,[['file://broken.hap','failed']]);
  await assert.rejects(R.finish(first,new InstallResponse()),/已变化/);
  assert.equal(R.current().uri,'file://new.hap');
});

test('uninstall scans cover retained packages even with automatic renewal disabled', async () => {
  const f = renewalFixture(), row = f.make('com.disabled.app');
  row.autoRenew = false; f.rows = [row]; await f.R.run({});
  assert.deepEqual(f.calls, []); assert.ok(!row.uninstalled);
  f.missing = true; f.state = {versionCode:0}; await f.R.run({});
  assert.equal(row.uninstalled, true); assert.deepEqual(f.calls, []);
});
test('removal never deletes a shared archive or a file outside the private archive directory', async () => {
  const f = historyFixture(), row = await f.H.installed(f.context, f.job, true);
  const shared = {...row, bundleName:'com.another.app'};
  await f.H.update(f.context, shared);
  await f.H.remove(f.context, row);
  assert.equal(f.files.has(row.originalPath), true);
  shared.originalPath = '/downloads/app.hap'; f.files.set(shared.originalPath,'original');
  await f.H.update(f.context, shared); await f.H.remove(f.context, shared);
  assert.equal(f.files.get(shared.originalPath), 'original');
});

test('a confirmed upgrade replaces the file and all old events even when version names match', async () => {
  const f = historyFixture(), old = await f.H.installed(f.context, f.job, true);
  f.files.set(f.job.cachePath, 'updated');
  f.job.expectedSha256 = crypto.createHash('sha256').update('updated').digest('hex');
  f.job.versionCode++; f.job.installedUpdateTime++;
  const current = await f.H.installed(f.context, f.job, true);
  assert.equal(f.files.has(old.originalPath), false); assert.equal(f.files.get(current.originalPath), 'updated');
  assert.equal(current.events.length, 1); assert.equal(current.events[0].at, 101);
});
test('manual deletion of installer itself persists the opt out until explicitly imported again', async () => {
  const f = historyFixture(); f.job.bundleName = 'io.github.houzijun3.hapdebuginstaller';
  const row = await f.H.installed(f.context, f.job, true);
  await f.H.remove(f.context, row); assert.equal((await f.H.list(f.context)).length, 1);
  assert.equal((await f.H.list(f.context))[0].name, 'HAP调测安装器');
  await f.H.remove(f.context, row, true); assert.equal((await f.H.list(f.context)).length, 0);
  assert.equal(await f.H.selfRemoved(f.context), true);
  await f.H.update(f.context, row); assert.equal(await f.H.selfRemoved(f.context), false);
});

test('a failed default renewal write keeps the last saved setting available for retry', async () => {
  const f = historyFixture();
  for (const enabled of [true, false]) {
    f.failFlush = true;
    await assert.rejects(f.H.setDefaultRetention(f.context, enabled), /disk full/);
    assert.equal(f.H.defaultRetention(f.context), !enabled);
    f.failFlush = false;
    await f.H.setDefaultRetention(f.context, enabled);
    assert.equal(f.H.defaultRetention(f.context), enabled);
  }
});

test('the default applies to new installs without losing existing automatic renewal during updates', async () => {
  const f = historyFixture();
  assert.equal(f.H.defaultRetention(f.context), false);
  assert.equal((await f.H.installed(f.context, f.job)).autoRenew, false);
  await f.H.setDefaultRetention(f.context, true);
  f.files.set(f.job.cachePath, 'original');
  assert.ok((await f.H.installed(f.context, f.job)).autoRenew);
  await f.H.setDefaultRetention(f.context, false);
  f.job.versionCode++; f.files.set(f.job.cachePath, 'original');
  assert.ok((await f.H.installed(f.context, f.job)).autoRenew);
});

test('normal submission rechecks the live version even with legacy overwrite flags', async () => {
  for (const code of [7, 8]) {
    const f = nativeRuntime();
    Object.assign(f.job, {forceInstall:true, versionName:'99.0', expectedSha256:'f'.repeat(64)});
    f.state.versionCode = 6;
    assert.equal(await f.runtime.preflight(f.job), '');
    f.state.versionCode = code;
    const blocked = e => e.kind === jobs.FailureKind.INVALID_PACKAGE && e.message.includes(`已安装 ${code}，待安装 7`);
    await assert.rejects(f.runtime.preflight(f.job), blocked);
    await assert.rejects(f.runtime.installWithRecovery(f.job, f.job.signedPath, () => {}), blocked);
    assert.equal(f.installs, 0);
    assert.equal(f.uninstalls, 0);
  }
});
test('unavailable device version pauses before transfer and permits a fresh check', async () => {
  const f = nativeRuntime();
  for (const state of [undefined, {versionCode:-1}]) {
    f.state = state;
    await assert.rejects(f.runtime.installWithRecovery(f.job, f.job.signedPath, () => {}),
      e => e.kind === jobs.FailureKind.TRANSIENT && /重新检查/.test(e.message));
  }
  f.state = {versionCode:0};
  assert.equal(await f.runtime.preflight(f.job), '');
  assert.equal(f.installs, 0);
});
test('same-code renewal requires a matching pending job, original and live identity', async () => {
  const f = nativeRuntime();
  Object.assign(f.job, {id:'pending', renewalRequestedAt:1, expectedSha256:'a'.repeat(64)});
  f.row = {bundleName:f.job.bundleName, pendingJobId:f.job.id, account:JSON.stringify(['u', null]),
    versionCode:7, sha256:f.job.expectedSha256, installedAt:100, fingerprint:f.state.fingerprint};
  f.runtime.device.install = async () => { f.installs++; };
  const submit = () => f.runtime.installWithRecovery(f.job, f.job.signedPath, () => {});
  await submit();
  f.job.versionCode = 6;
  await assert.rejects(submit(), /记录已变化/);
  f.job.versionCode = 7;
  f.row.sha256 = 'b'.repeat(64);
  await assert.rejects(submit(), /记录已变化/);
  assert.equal(f.installs, 1);
});

test('lost renewal response is probed without resubmitting a same-version install',async()=>{
  const f=nativeRuntime();
  Object.assign(f.job,{id:'pending', renewalRequestedAt:1, expectedSha256:'a'.repeat(64)});
  f.row={bundleName:f.job.bundleName,pendingJobId:f.job.id,account:JSON.stringify(['u',null]),
    versionCode:7,sha256:f.job.expectedSha256,installedAt:100,fingerprint:f.state.fingerprint};
  f.runtime.device.install=async()=>{f.installs++;throw Error('Response channel closed');};
  let probes=0;f.runtime.installResultAfterError=async()=>{probes++;return false;};
  await assert.rejects(f.runtime.installWithRecovery(f.job,f.job.signedPath,()=>{}),/channel closed/);
  assert.equal(f.installs,1);assert.equal(probes,3);assert.equal(f.uninstalls,0);
});

test('SDK rejection wins over a lost link; real connection loss still requests reconnection', async () => {
  const {stageForFailure}=loadEts('jobs/RecoveryPlanner',{'./InstallJob':jobs});
  for (const reason of ['[Fail]App install failed: error: failed to install bundle. code:9568297 error: install failed due to older sdk version in the device.',
    'code: 9568297','Install failed due to older SDK version in the device','connection reset']) {
    const f=nativeRuntime();
    let checks=0;
    f.runtime.assertSourceDeviceCompatibility=async()=>{};
    f.runtime.device.connected=async()=>{checks++; return false;};
    f.runtime.device.install=async()=>{f.installs++;throw Error(reason);};
    f.job.versionCode=8;
    const disconnected=reason==='connection reset';
    await assert.rejects(f.runtime.install(f.job), error=>{
      assert.equal(stageForFailure(error.kind),disconnected ? jobs.InstallStage.WAITING_DEVICE : jobs.InstallStage.TERMINAL_ERROR);
      assert.match(error.message,disconnected ? /调试已断开/ : /系统版本过低/);
      return true;
    });
    if (!disconnected) assert.equal(checks,0);
    assert.equal(f.installs,1);
    assert.equal(f.uninstalls,0);
  }
});

test('HAP minimum API is checked separately from target API, including HarmonyOS encoded versions', () => {
  const deviceInfo={sdkApiVersion:26,sdkMinorApiVersion:0,sdkPatchApiVersion:1};
  const {DeviceEnvironment:E}=loadEts('jobs/DeviceEnvironment',{'@kit.BasicServicesKit':{deviceInfo}});
  const app={bundleName:'com.example.browser',versionCode:158,targetAPIVersion:270000027};
  const {inspectPackage}=loadEts('jobs/PackageInspector',{
    'libhap_core.so':{readModuleJson:()=>JSON.stringify({app,module:{deviceTypes:['2in1']}}),readPackInfo:()=>''},
    './PackagePresentation':{PackagePresentation:{label:()=>''}}
  });
  const check=()=>E.requireSystem(inspectPackage('browser.hap'));
  for (const required of [undefined,0,24,60101024,260000026]) {
    app.minAPIVersion=required;
    assert.doesNotThrow(check);
  }
  for (const required of [27,270000027]) {
    app.minAPIVersion=required;
    assert.throws(check,/系统版本过低/);
  }
  app.minAPIVersion=26;
  app.minPatchAPIVersion=1;
  assert.doesNotThrow(check);
  app.minPatchAPIVersion=2;
  assert.throws(check,/系统版本过低/);
  deviceInfo.sdkMinorApiVersion=1;
  assert.doesNotThrow(check);
  deviceInfo.sdkApiVersion=24;
  assert.throws(check,/系统版本过低/);
});

test('mid-batch rotation revisits skipped receipts and signs self last',async()=>{
  const f=renewalFixture(), early=f.make('com.example.early'), target=f.make('com.example.due');
  early.expiresAt=Date.now()/1000+90*86400;
  f.rows=[early,target,f.make(f.self)];
  f.onInstall=async id=>{if(id===target.bundleName) f.leaves=[target.fingerprint];};
  await f.R.run({});
  assert.deepEqual(f.calls.filter(id=>!id.startsWith('saved:')),[target.bundleName,early.bundleName,f.self]);
});
