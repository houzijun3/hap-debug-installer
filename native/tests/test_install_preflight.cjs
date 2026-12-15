const {test}=require('node:test'),assert=require('node:assert/strict');
const {loadEts,publicConsentModule}=require('./load_ets.cjs');
const {InstallPreflight:P}=publicConsentModule('./InstallPreflight');
const {InstallJob,InstallStage}=loadEts('jobs/InstallJob');
const {DeviceInstallTarget:T}=loadEts('jobs/DeviceInstallTarget');
const {InstalledSigningIdentity:State}=loadEts('jobs/InstalledAppRegistry');
const hash='a'.repeat(64),other='b'.repeat(64);
function target(id='c'){return T.snapshot(Object.assign(new T(),{key:id.repeat(64),udid:id.repeat(64),host:'192.168.3.8',port:54321,name:'平板',kind:'tablet'}));}
function job(){return Object.assign(new InstallJob(),{id:'new',sourceUrl:'https://example.com/a.hap',bundleName:'com.example.a',versionCode:7,expectedSha256:hash,packageSourceSha256:hash});}
function state(code=7){return Object.assign(new State(),{versionCode:code,versionName:'1.0.0',updateTime:10000,fingerprint:'A'.repeat(64),appIdentifier:'app'});}
test('only first installs and strictly higher internal codes pass', () => {
  assert.equal(P.versionError(0, 1), '');
  assert.equal(P.versionError(10005, 10006), '');
  assert.equal(P.versionError(10006, 10006), '已安装相同版本的应用，请选择更高版本的安装包。\n已安装 10006，待安装 10006');
  assert.equal(P.versionError(10006, 10005), '已安装更高版本的应用，不支持降级安装。\n已安装 10006，待安装 10005');
});
test('unknown device observations and malformed incoming codes fail closed', () => {
  for (const code of [undefined, null, NaN, -1, 0.5, '0', Infinity, Number.MAX_SAFE_INTEGER + 1]) {
    assert.match(P.versionError(code, 7), /重新检查/);
    assert.match(P.versionError(0, code), /安装包缺少/);
  }
  assert.match(P.versionError(0, 0), /安装包缺少/);
});
test('consent is invalidated by changed source, device, installed update time or signature, but not a changed port',()=>{
 const j=job(),s=state();j.installTarget=target();
 Object.assign(j,{approvedInstallProof:P.packageProof(j),approvedInstalledVersion:7,approvedInstalledUpdateTime:10000,
  approvedInstalledFingerprint:s.fingerprint,approvedInstalledAppIdentifier:s.appIdentifier});
 assert.equal(P.approved(j,s),true);
 const peer=T.parse(j.installTarget);peer.port=65432;j.installTarget=T.snapshot(peer);assert.equal(P.approved(j,s),true);
 s.updateTime++;assert.equal(P.approved(j,s),false);s.updateTime--;
 j.packageSourceSha256=other;assert.equal(P.approved(j,s),false);j.packageSourceSha256=hash;
 j.installTarget=target('d');assert.equal(P.approved(j,s),false);
});
test('a version observed before submission cannot complete a pending local job', () => {
  const jobs = loadEts('jobs/InstallJob');
  const {recoveryStage} = loadEts('jobs/RecoveryPlanner', {'./InstallJob':jobs});
  const j = Object.assign(job(), {sourceUrl:'local', reinstallRequired:false, stage:InstallStage.INSTALLING});
  const evidence = Object.assign(new jobs.RecoveryEvidence(), {installedVersionCode:7});
  assert.notEqual(recoveryStage(j, evidence), InstallStage.INSTALLED);
  evidence.replacementConfirmed = true;
  assert.equal(recoveryStage(j, evidence), InstallStage.INSTALLED);
});
