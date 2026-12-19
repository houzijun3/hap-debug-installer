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
  class AgcClient {
    async certificates(){return f.rows;}
    async certificateUrl(id){return id;}
    async download(id){return f.wrong?'9':id;}
    async deleteCertificates(ids){
      f.deleted.push(...ids);
      if(f.deny)throw new failures.ServiceFailure(jobs.FailureKind.INTERNAL,'refused');
      if(!f.keep) f.rows=f.rows.filter(r=>!ids.includes(r.id));
      if(f.drop)throw Error('timeout');
    }
    async createCertificate(){
      f.adds++;
      if(!f.space && (f.adds===1 || f.full))throw new failures.ServiceFailure(jobs.FailureKind.CERTIFICATE_LIMIT,quota.CERTIFICATE_FULL);
      const created=record('5',100);f.rows.push(created);return created;
    }
  }
  const io={accessSync:p=>f.files.has(p),readTextSync:p=>f.files.get(p),mkdirSync:p=>f.files.set(p,''),
    renameSync:(a,b)=>{f.files.set(b,f.files.get(a));f.files.delete(a);},unlinkSync:p=>f.files.delete(p)};
  const prefs={get:async(k,d)=>f.prefs.get(k)??d,put:async(k,v)=>f.prefs.set(k,v),delete:async k=>f.prefs.delete(k),flush:async()=>{}};
  const {SigningIdentityRecovery:R}=loadEts('data/SigningIdentity',{
    './AgcClient':{AgcClient},'../jobs/InstallJob':jobs,'./ServiceFailure':failures,'./CertificateQuota':quota,
    './DeviceIdentity':{DeviceIdentity:{certNameFor:async()=>'test',csrFor:async()=>'csr'}},
    '@kit.ArkData':{preferences:{getPreferences:async()=>prefs}},'@kit.CoreFileKit':{fileIo:io},
    'libhap_core.so':{keyMatchesCertificate:()=>true,certificateFingerprint:path=>f.fp(f.files.get(path))}
  },{AppStorage:{get(){},setOrCreate(){}}});
  R.writeFile=(p,b)=>f.files.set(p,b);
  f.issue=(guard=async()=>true)=>R.ensureForRenewal(f.context,f.account,now+8*day,guard);
  f.R=R;
  return f;
}

test('one confirmed quota rejection releases only earliest owned debug certificate; concurrent renewals share issuance',async()=>{
  const f=fixture();
  const [a,b]=await Promise.all([f.issue(),f.issue()]);
  assert.deepEqual(f.deleted,['3']);assert.equal(f.adds,2);
  assert.equal(a.certId,'5');assert.equal(b.certId,'5');
  assert.equal(JSON.parse(f.prefs.get('created:'+f.scope))['5'],f.fp('5'));
  assert.equal((await f.issue()).certId,'5');assert.equal(f.adds,2);
});
test('unproven creation, different team, wrong fingerprint or protected dependency cannot trigger deletion',async()=>{
  for(const mode of ['legacy','team','changed','protected']){
    const f=fixture();
    if(mode==='legacy')f.owned([]);
    if(mode==='team')f.account.teamId='other';
    if(mode==='changed')f.wrong=true;
    await assert.rejects(f.issue(async()=>mode!=='protected'),/上限/);
    assert.deepEqual(f.deleted,[]);
  }
});
test('lost delete response uses fresh list and unresolved requests never trigger a second deletion', async()=>{
  for(const keep of [true,false]){
    const f=fixture();f.drop=true;f.keep=keep;
    if(keep){
      await assert.rejects(f.issue(),/上限/);
      await assert.rejects(f.issue(),/上限/);
      assert.equal(f.adds,1);
    } else assert.equal((await f.issue()).certId,'5');
    assert.deepEqual(f.deleted,['3']);
  }
});
test('a rejected cloud deletion leaves the original identity usable and clears pending markers',async()=>{
  const f=fixture();f.deny=true;
  const dir='/sandbox/signing-identity/';
  f.files.set(dir+'identity.cer','3');
  f.prefs.set('identity',JSON.stringify({accountId:'u',certId:'3',privateKeyPath:dir+'identity.pem',
    certificatePath:dir+'identity.cer',certExpiry:now+2*day}));
  await assert.rejects(f.issue(),/refused/);
  assert.equal((await f.R.load(f.context,f.account)).certId,'3');
  assert.equal(f.prefs.has('rotation:'+f.scope),false);
  assert.equal(f.adds,1);
});
test('second quota rejection pauses rather than exhausting all slots',async()=>{
  const f=fixture();f.full=true;
  await assert.rejects(f.issue(),/上限/);await assert.rejects(f.issue(),/上限/);
  assert.deepEqual(f.deleted,['3']);assert.equal(f.adds,2);
});
test('normal issuance retires old identity locally, keeps key and does not claim ownership of restored material',async()=>{
  const f=fixture();f.space=true;f.owned([]);
  const dir='/sandbox/signing-identity/';
  f.files.set(dir+'identity.cer','2');
  f.prefs.set('identity',JSON.stringify({accountId:'u',certId:'2',privateKeyPath:dir+'identity.pem',
    certificatePath:dir+'identity.cer',certExpiry:now+day}));
  await f.issue();
  assert.deepEqual(Array.from(await f.R.retired(f.context,f.account)),['2']);
  assert.deepEqual(Object.keys(JSON.parse(f.prefs.get('created:'+f.scope))),['5']);
  assert.deepEqual(f.deleted,[]);assert.equal(f.files.get(dir+'identity.pem'),'-----BEGIN PRIVATE KEY-----');
  assert.equal(await f.R.matchingInstalledCertificate(f.context,f.account,f.fp('2')),undefined);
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
