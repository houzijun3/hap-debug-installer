const { test } = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');
const jobs = loadEts('jobs/InstallJob');
const failures = loadEts('data/ServiceFailure');
const quota = loadEts('data/CertificateQuota', {'../jobs/InstallJob':jobs,'./ServiceFailure':failures});
const {RenewalPolicy: policy, RenewalProof} = loadEts('installer/RenewalPolicy');
const day = 86400, now = Math.floor(Date.now()/1000);
test('developer deadlines, unknown accounts and the short authorization midpoint use the same receipt', () => {
  const proof = Object.assign(new RenewalProof(), {account:'u',currentAccount:'u',enabled:true,
    version:2,installedVersion:2,installedAt:now*1000,currentInstalledAt:now*1000,
    fingerprint:'x',currentFingerprint:'x',expiresAt:now+90*day});
  for (const developer of [true,false,undefined]) {
    proof.developer=developer;
    const threshold=proof.expiresAt-(developer?30:7)*day;
    assert.match(policy.reason(proof,threshold-1),/尚未/);
    assert.equal(policy.reason(proof,threshold),'');
  }
  proof.expiresAt=now+7*day;
  assert.match(policy.reason(proof,now+3.5*day-1),/尚未/);
  assert.equal(policy.reason(proof,now+3.5*day),'');
  assert.match(policy.label(proof.expiresAt,proof.installedAt,7),/过半/);
});
test('real-name alone and string flags never grant developer scheduling', () => {
  const account=loadEts('data/DeveloperAccount');
  const {DevEcoLogin}=loadEts('data/DevEcoLogin',{'./DeveloperAccount':account});
  for(const flag of [true,false,undefined,'true']) {
    const info={userId:'u',accessToken:'a',realName:true,isDeveloper:flag};
    const a=DevEcoLogin.fromUserInfo(info,'session','CN');
    const restored=account.DeveloperAccount.fromJson(JSON.parse(a.toJson()));
    assert.equal(policy.days(restored.developerVerified),flag===true?30:7);
  }
});

function fixture() {
  const f={account:{userId:'u',teamId:'t',site:'CN'},prefs:new Map(),deleted:[],adds:0,files:new Map(),rows:[]};
  const record=(id,days,type=1)=>({certType:type,id,certObjectId:id,expireTime:now+days*day});
  f.rows=[record('1',1),record('2',4),record('3',2),record('4',1,2)];
  f.context={filesDir:'/sandbox'};
  f.scope=JSON.stringify(['CN','u','t']);
  f.fp=id=>id.repeat(64);
  f.owned=ids=>f.prefs.set('created:'+f.scope,JSON.stringify(Object.fromEntries(ids.map(id=>[id,f.fp(id)]))));
  f.owned(['2','3','4']);
  f.files.set('/sandbox/signing-identity/identity.pem','-----BEGIN PRIVATE KEY-----');
  f.actions=[];
  f.bind=()=>{
    const dir='/sandbox/signing-identity/';
    f.files.set(dir+'identity.cer','2');
    f.prefs.set('identity',JSON.stringify({accountId:'u',teamId:'t',certId:'2',privateKeyPath:dir+'identity.pem',
      certificatePath:dir+'identity.cer',certExpiry:now+4*day}));
  };
  class AgcClient {
    async certificates(){return f.rows;}
    async certificateUrl(id){return id;}
    async download(id){return f.wrong?'9':id;}
    async deleteCertificates(ids){
      f.deleted.push(...ids);f.actions.push('delete:'+ids.join(','));
      if(f.deny)throw new failures.ServiceFailure(jobs.FailureKind.INTERNAL,'refused');
      if(!f.keep) f.rows=f.rows.filter(r=>!ids.includes(r.id));
      if(f.drop)throw Error('timeout');
    }
    async createCertificate(){
      f.adds++;f.actions.push('add');if(f.lost)throw Error('timeout');
      if(!f.space && (f.adds===1 || f.full))throw new failures.ServiceFailure(jobs.FailureKind.CERTIFICATE_LIMIT,quota.CERTIFICATE_FULL);
      const created=record('5',100);f.rows.push(created);return created;
    }
  }
  const io={accessSync:p=>f.files.has(p),readTextSync:p=>f.files.get(p),mkdirSync:p=>f.files.set(p,''),
    renameSync:(a,b)=>{f.files.set(b,f.files.get(a));f.files.delete(a);},unlinkSync:p=>f.files.delete(p)};
  f.io=io;
  const prefs={get:async(k,d)=>f.prefs.get(k)??d,put:async(k,v)=>f.prefs.set(k,v),delete:async k=>f.prefs.delete(k),flush:async()=>{}};
  const {SigningIdentityRecovery:R}=loadEts('data/SigningIdentity',{
    './AgcClient':{AgcClient},'../jobs/InstallJob':jobs,'./ServiceFailure':failures,'./CertificateQuota':quota,
    './DeviceIdentity':{DeviceIdentity:{certNameFor:async()=>'test',csrFor:async()=>'csr'}},
    '@kit.ArkData':{preferences:{getPreferences:async()=>prefs}},'@kit.CoreFileKit':{fileIo:io},
    'libhap_core.so':{keyMatchesCertificate:(key,path)=>f.files.get(path)!==f.unpaired,
      certificateFingerprint:path=>f.fp(f.files.get(path))}
  },{AppStorage:{get(){},setOrCreate(){}}});
  R.writeFile=(p,b)=>f.files.set(p,b);
  f.issue=(guard=async()=>true)=>R.ensureForRenewal(f.context,f.account,now+8*day,guard);
  f.R=R;
  return f;
}

test('single slot: rotate only the bound certificate, even with free slots and earlier historical expiry',async()=>{
  for (const free of [true,false]) {
    const f=fixture(); f.bind(); f.space=true;
    if(free) f.rows=f.rows.filter(r=>r.id!=='1');
    const [a,b]=await Promise.all([f.issue(),f.issue()]);
    assert.deepEqual(f.deleted,['2']); assert.equal(f.adds,1);
    assert.deepEqual(f.actions,['delete:2','add']);
    assert.equal(a.certId,'5');assert.equal(b.certId,'5');
    assert.equal(JSON.parse(f.prefs.get('created:'+f.scope))['5'],f.fp('5'));
    assert.equal((await f.issue()).certId,'5');assert.equal(f.adds,1);
  }
});
test('unproven ownership, team switch, protected app or shared role never deletes a slot',async()=>{
  for (const mode of ['legacy','team','changed','protected','shared']) {
    const f=fixture();f.bind();
    if(mode==='legacy') f.owned([]);
    if(mode==='team') f.account.teamId='other';
    if(mode==='changed') f.wrong=true;
    if(mode==='shared') {f.prefs.set('shared:'+f.scope,true);f.prefs.set('import-scope',f.scope);}
    await assert.rejects(f.issue(async()=>mode!=='protected'));
    assert.deepEqual(f.actions,[]);
  }
});
test('shared device recovers the main device successor and never issues its own',async()=>{
  const f=fixture();f.bind();f.prefs.set('shared:'+f.scope,true);
  f.prefs.set('import-scope',f.scope);
  f.rows=[];await assert.rejects(f.issue(),/主设备/);
  f.rows.push({id:'6',certType:1,expireTime:now+100*day,certObjectId:'6',certName:'hdi-main-2'});
  assert.equal((await f.issue()).certId,'6');assert.deepEqual(f.actions,[]);
  assert.equal(await f.R.role(f.context,f.account),'共享设备');
});
test('shared synchronization follows multiple renamed successors and stops on ambiguity',async()=>{
  const f=fixture();f.bind();f.prefs.set('shared:'+f.scope,true);
  f.prefs.set('import-scope',f.scope);
  const row=id=>({id,certType:1,expireTime:now+90*day,certObjectId:id,certName:'custom-'+id});
  for(const id of ['6','7']) {
    f.rows=[row(id)];
    const pair=await f.R.ensureForInstall(f.context,f.account);
    assert.equal(pair.certId,id);
  }
  assert.equal(f.prefs.get('generation:'+f.scope),2);
  assert.deepEqual(Array.from(await f.R.rotatedLeaves(f.context,f.account)),[f.fp('2'),f.fp('6')]);
  f.rows=[row('8'),row('9')];
  await assert.rejects(f.R.ensureForInstall(f.context,f.account),/多个/);
  assert.equal((await f.R.load(f.context,f.account)).certId,'7');
  assert.deepEqual(f.actions,[]);
});
test('first login on another device sees installer marker before generating a key',async()=>{
  const f=fixture(); f.files.clear(); f.owned([]);
  f.rows[0].certName='hdi-main-initial';
  await assert.rejects(f.R.ensureForInstall(f.context,f.account),/主设备/);
  assert.deepEqual(f.actions,[]);assert.ok(!f.files.has('/sandbox/signing-identity/identity.pem'));
});
test('only refresh the profile when current certificate has enough time',async()=>{
  const f=fixture();f.bind();
  assert.equal((await f.R.ensureForRenewal(f.context,f.account,now+day,async()=>true)).certId,'2');
  assert.deepEqual(f.actions,[]);
});
test('lost delete response checks inventory without issuing a second delete',async()=>{
  for(const keep of [true,false]){
    const f=fixture();f.bind();f.drop=true;f.keep=keep;f.space=true;
    if(keep){
      await assert.rejects(f.issue());await assert.rejects(f.issue());
      assert.equal(f.adds,0);
    } else assert.equal((await f.issue()).certId,'5');
    assert.deepEqual(f.deleted,['2']);
  }
});
test('rejected deletion preserves original signing material',async()=>{
  const f=fixture();f.bind();f.deny=true;
  await assert.rejects(f.issue(),/refused/);
  assert.equal((await f.R.load(f.context,f.account)).certId,'2');
  assert.equal(f.prefs.has('rotation:'+f.scope),false);assert.equal(f.adds,0);
});
test('a full slot after release never cascades to a second deletion',async()=>{
  const f=fixture();f.bind();f.full=true;
  await assert.rejects(f.issue(),/上限/);await assert.rejects(f.issue(),/上限/);
  assert.deepEqual(f.deleted,['2']);assert.equal(f.adds,1);
});
test('lost create response never issues twice and cannot confer deletion authority',async()=>{
  const f=fixture();f.bind();f.lost=true;
  await assert.rejects(f.issue(),/timeout/);await assert.rejects(f.issue(),/待核对/);
  f.rows.push({id:'6',certType:1,expireTime:now+100*day,certObjectId:'6',certName:'hdi-main-2'});
  assert.equal((await f.issue()).certId,'6');
  assert.equal(await f.R.role(f.context,f.account),'身份待核对');
  assert.equal(f.prefs.has('management:'+f.scope),false);
  assert.deepEqual(f.actions,['delete:2','add']);
});

test('legacy certificate selection grants one rotation target without creating a receipt or using another slot',async()=>{
  const f=fixture();f.bind();f.owned([]);f.space=true;f.unpaired='1';
  assert.equal(await f.R.role(f.context,f.account),'身份待核对');
  const candidates=await f.R.rotationCertificates(f.context,f.account);
  assert.ok(!candidates.some(c=>c.id==='1'||c.id==='4'));
  const selected=candidates.find(c=>c.id==='2');assert.ok(selected);
  await f.R.exclusive(f.context,f.account,()=>f.R.bindRotation(f.context,f.account,selected));
  assert.equal(await f.R.role(f.context,f.account),'主设备');
  assert.deepEqual(JSON.parse(f.prefs.get('created:'+f.scope)),{});
  assert.deepEqual(f.actions,[]);
  await f.issue();
  assert.deepEqual(f.actions,['delete:2','add']);
  assert.equal(JSON.parse(f.prefs.get('management:'+f.scope)).certificate,'5');
  assert.deepEqual(Array.from(await f.R.rotatedLeaves(f.context,f.account)),[f.fp('2')]);
});

test('shared roles, remote ownership and changed cloud material reject local rotation selection',async()=>{
  for(const mode of ['shared','remote-bound','remote-pending','coord','changed']) {
    const f=fixture();f.bind();f.owned([]);
    const selected=(await f.R.rotationCertificates(f.context,f.account)).find(c=>c.id==='2');
    if(mode==='shared') {f.prefs.set('shared:'+f.scope,true);f.prefs.set('import-scope',f.scope);}
    else if(mode==='changed') f.wrong=true;
    else f.prefs.set(mode+':'+f.scope,'identity');
    await assert.rejects(f.R.exclusive(f.context,f.account,()=>f.R.bindRotation(f.context,f.account,selected)));
    assert.equal(f.prefs.has('management:'+f.scope),false);assert.deepEqual(f.actions,[]);
  }
});

test('selected rotation can resume after a failed replacement without touching historical certificates',async()=>{
  const f=fixture();f.bind();f.owned([]);f.full=true;
  const selected=(await f.R.rotationCertificates(f.context,f.account)).find(c=>c.id==='2');
  await f.R.exclusive(f.context,f.account,()=>f.R.bindRotation(f.context,f.account,selected));
  await assert.rejects(f.issue(),/上限/);
  f.full=false;f.space=true;await f.R.retryCertificate(f.context,f.account);
  await f.issue();
  assert.deepEqual(f.deleted,['2']);assert.equal(f.rows.some(r=>r.id==='1'),true);
  assert.equal(f.rows.some(r=>r.id==='3'),true);
});

test('icon archive fallback is shared, each row owns pixels, and renewal reuses the cached thumbnail',async()=>{
  const files=new Map(), context={filesDir:'/sandbox'};
  let reads=0,system=0,discarded=0;
  const io={OpenMode:{},accessSync:p=>files.has(p),mkdirSync:p=>files.set(p,null),
    openSync:path=>({fd:path}),closeSync(){},unlinkSync:p=>files.delete(p),
    statSync:p=>({size:files.get(p).byteLength}),
    renameSync:(a,b)=>{files.set(b,files.get(a));files.delete(a);},
    readSync:(p,b)=>{new Uint8Array(b).set(new Uint8Array(files.get(p)));return b.byteLength;},
    writeSync:(p,b)=>{files.set(p,b);return b.byteLength;}};
  const pixels=bytes=>({bytes,release(){discarded++;}});
  const {HistoryIcons:H}=loadEts('installer/HistoryIcons',{
    '@kit.ImageKit':{image:{createImageSource:bytes=>({release(){},createPixelMap:async()=>pixels(bytes)}),
      createImagePacker:()=>({packing:async p=>p.bytes,release(){}})}},
    '@kit.CoreFileKit':{fileIo:io},
    '../jobs/PackageArchive':{PackageArchive:{icon:async()=>{reads++;return Uint8Array.of(42).buffer;},release(){}}},
    '../jobs/LocalBundles':{LocalBundles:{liveInstalledState:async()=>{throw Error('denied');},
      installedIcon:async()=>{system++;return undefined;}}}
  });
  const load=()=>H.load(context,'com.example.app','Main',8,async()=>'/original.app');
  const [a,b]=await Promise.all([load(),load()]);
  assert.notEqual(a,b);assert.equal(discarded,1);assert.equal(reads,1);
  await H.capture(context,'com.example.app',8,'/renew.hap',true);
  assert.equal(new Uint8Array((await load()).bytes)[0],42);assert.equal(system,1);assert.equal(reads,1);
  H.remove(context,'com.example.app',8);
  await load();assert.equal(reads,2);
  await H.capture(context,'com.example.app',9,'/new.hap',false);
  assert.equal(new Uint8Array((await H.load(context,'com.example.app','Main',9,async()=>'')).bytes)[0],42);
  assert.equal(system,2);
});

test('rotated receipts renew before the old deadline but still require exact device identity and retry window',async()=>{
  const f=fixture(); f.bind(); f.space=true;
  await f.issue();
  const leaves=await f.R.rotatedLeaves(f.context,f.account);
  assert.deepEqual([...leaves],[f.fp('2')]);
  const proof=Object.assign(new RenewalProof(),{enabled:true,account:'u',currentAccount:'u',
    version:2,installedVersion:2,installedAt:now*1000,currentInstalledAt:now*1000,
    fingerprint:f.fp('2'),currentFingerprint:f.fp('2'),expiresAt:now+60*day});
  assert.match(policy.reason(proof,now),/尚未/);
  proof.certificateReplaced=leaves.includes(proof.fingerprint);
  assert.equal(policy.reason(proof,now),'');
  proof.retryAfter=now+3600; assert.match(policy.reason(proof,now),/等待/);
  proof.currentFingerprint=f.fp('3');assert.match(policy.reason(proof,now),/身份/);
});
test('an ambiguous legacy binding cannot replace a vanished certificate on a different device',async()=>{
  const f=fixture();f.bind();f.owned([]);f.rows=[];f.space=true;
  await assert.rejects(f.issue(),/主设备/);
  assert.deepEqual(f.actions,[]);
});

test('interrupted shared import commits the verified pair after restart without revocation authority',async()=>{
  const f=fixture();f.bind();
  const rename=f.io.renameSync;
  f.io.renameSync=(a,b)=>{if(a.endsWith('.import'))throw Error('power loss');rename(a,b);};
  const apply=()=>f.R.useShared(f.context,f.account,{certId:'7',certExpiry:now+90*day},
    '-----BEGIN PRIVATE KEY-----shared','7',3,true);
  await assert.rejects(f.R.exclusive(f.context,f.account,apply),/power loss/);
  assert.ok(f.prefs.get('import-target'));
  f.io.renameSync=rename;
  const identity=await f.R.load(f.context,f.account);
  assert.equal(identity.certId,'7');
  assert.equal(f.files.get(identity.certificatePath),'7');
  assert.equal(await f.R.role(f.context,f.account),'共享设备');
  assert.equal(f.prefs.get('generation:'+f.scope),3);
  assert.equal(f.prefs.has('import-target'),false);
  assert.deepEqual(f.actions,[]);
});
test('a different pending mutation prevents replacing the original private key',async()=>{
  const f=fixture();f.bind();f.prefs.set('issuing:'+f.scope,'request:hdi-main-2');
  const before=[...f.files];
  await assert.rejects(f.R.exclusive(f.context,f.account,async()=>{throw Error('should not run');}),/核对/);
  assert.deepEqual([...f.files],before);
});

test('install and renewal wait for a failed remote commit without leaking the migration lock',async()=>{
  const f=fixture();f.bind();
  let resume,entered;
  const ready=new Promise(r=>{entered=r;});
  const block=new Promise(r=>{resume=r;});
  const sync=f.R.commitSync(f.context,f.account,async()=>{entered();await block;throw Error('offline');});
  await ready;
  let finished=0;
  const jobs=[f.R.ensureForInstall(f.context,f.account),f.R.ensureForRenewal(f.context,f.account,now+day)]
    .map(p=>p.then(v=>{finished++;return v.certId;}));
  await new Promise(r=>setImmediate(r));
  assert.equal(finished,0);
  resume();
  await assert.rejects(sync,/offline/);
  assert.deepEqual(await Promise.all(jobs),['2','2']);
  assert.deepEqual(f.actions,[]);
});
