const {test} = require('node:test');
const assert = require('node:assert/strict');
const {loadEts} = require('./load_ets.cjs');
const jobs = loadEts('jobs/InstallJob');
const service = loadEts('data/ServiceFailure');
const quota = loadEts('data/CertificateQuota',{'../jobs/InstallJob':jobs,'./ServiceFailure':service});
const rejection = 'AGC 拒绝请求：[AppGalleryConnectProvisionService]certificate number exceeds limit.';
function reject(message,kind=jobs.FailureKind.INTERNAL) {
  return quota.certificateQuotaFailure(new service.ServiceFailure(kind,message,-12));
}
test('AGC service prefix is not a Profile quota and unrelated failures are preserved',()=>{
  assert.equal(reject(rejection).failureKind,jobs.FailureKind.CERTIFICATE_LIMIT);
  assert.equal(reject(rejection).message,'调试证书数量已达上限');
  assert.equal(quota.cleanFailure('Error: Error: 请重试'),'请重试');
  for(const t of ['Profile number exceeds limit','provision certificate number exceeds limit',
    'HTTP 429','certificate not exist','device number exceeds limit','证书权限不足']) {
    assert.equal(reject(t).failureKind,jobs.FailureKind.INTERNAL);
  }
  assert.equal(reject(rejection,jobs.FailureKind.NETWORK).failureKind,jobs.FailureKind.NETWORK);
});
function fixture(){
  const f={account:{userId:'1',teamId:'a'},rows:[],store:new Map(),adds:0};
  class AgcClient {
    async certificates(){return f.rows;}
    async createCertificate(){f.adds++;throw reject(rejection);}
  }
  const preferences={getPreferences:async()=>({get:async(k,d)=>f.store.get(k)??d,has:async k=>f.store.has(k),
    put:async(k,v)=>f.store.set(k,v),flush:async()=>{},delete:async k=>f.store.delete(k)})};
  const mocks={'./AgcClient':{AgcClient},'./ServiceFailure':service,'../jobs/InstallJob':jobs,'./CertificateQuota':quota,
    '@kit.ArkData':{preferences},'@kit.CoreFileKit':{fileIo:{accessSync:()=>true,readTextSync:()=>''}},
    './DeviceIdentity':{DeviceIdentity:{certNameFor:async()=>'cert'}}};
  const {SigningIdentityRecovery:R}=loadEts('data/SigningIdentity',mocks);
  R.restore=async()=>f.identity;
  R.materialDir=()=>'/test'; R.readablePrivateKey=async()=>true; R.csrForExistingKey=async()=>'fixture';
  f.R=R;f.issue=()=>R.ensureForRenewal({},f.account,Math.floor(Date.now()/1000)+86400);
  const {debugCertificates}=loadEts('data/DebugCertificates',{...mocks,'./LocalDate':loadEts('data/LocalDate'),
    './AccountService':{AccountService:{current:async()=>f.account}},'./SigningIdentity':{SigningIdentityRecovery:R}});
  f.list=()=>debugCertificates({});return f;
}
test('a full quota survives repeat attempts; changed inventory, explicit retry and different team can try again',async()=>{
  const f=fixture();
  const check=()=>assert.rejects(f.issue(),/调试证书数量已达上限/);
  await check();await check();assert.equal(f.adds,1);
  assert.equal(await f.R.unchangedLimit({},f.account),true);
  f.identity={certId:'1',certExpiry:Date.now()/1000+800000};
  assert.equal((await f.R.ensureForInstall({},f.account)).certId,'1');
  assert.equal((await f.issue()).certId,'1');assert.equal(f.adds,1);
  f.identity=undefined;f.rows=[{certType:1,id:'1',expireTime:1}];
  assert.equal(await f.R.unchangedLimit({},f.account),false);
  await check();assert.equal(f.adds,2);await f.R.retryCertificate({},f.account);
  await check();assert.equal(f.adds,3);
  f.account.teamId='b';await check();assert.equal(f.adds,4);
});
test('legacy quota blocks first automatic issue and incomplete downloads never consume a slot',async()=>{
  const f=fixture();await f.R.rememberLimit({},f.account);
  await assert.rejects(f.issue(),/调试证书数量/);assert.equal(f.adds,0);
  f.rows=[{id:'1',certType:1,expireTime:Date.now()+900000000}];
  await assert.rejects(f.issue(),/下载失败/);assert.equal(f.adds,0);
});
test('read-only list filters release certificates, orders local first, normalizes dates and rejects stale account',async()=>{
  const f=fixture();f.rows=[{id:'1',certType:1,expireTime:10},{id:'2',certType:2},
    {id:'3',certType:1,certName:'current',expireTime:Date.now()+86400000}];
  f.R.load=async()=>({certId:'3'});
  const items=await f.list();
  assert.equal(items.length,2);assert.equal(items[0].name,'current');assert.equal(items[0].status,'本机使用中');
  assert.equal(items[1].status,'已过期');assert.match(items[0].deadline,/年.*月.*日/);
  f.R.load=async()=>{f.account={userId:'1',teamId:'b'};};
  await assert.rejects(f.list(),/账号已变化/);assert.equal(f.adds,0);
});
