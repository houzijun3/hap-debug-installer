const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const vm=require('node:vm');
const ts=require(process.env.QINGQI_TYPESCRIPT);
const {loadEts}=require('./load_ets.cjs');

function runtime() {
  let revision=1,pending=false,local=false;
  const calls=[];
  const {InstallerRuntime:R}=loadEts('installer/InstallerRuntime',{
    './InstallRequests':{InstallRequests:{revision:()=>revision,pending:()=>pending,localPending:()=>local}}
  });
  const context=name=>({abilityInfo:{name},terminateSelf:async()=>calls.push(name),
    terminateSelfWithResult:async result=>calls.push(result.resultCode)});
  const entry=context('EntryAbility'),install=context('InstallAbility');
  R.owners.set('EntryAbility',entry);R.owners.set('InstallAbility',install);
  R.foregroundOwners.add('EntryAbility');
  return {R,entry,install,calls,newRequest:()=>revision++,pending:()=>{pending=true;},local:()=>{local=true;}};
}

test('successful completion closes all windows, including a visible desktop main window',async()=>{
  for(const which of ['entry','install']) {
    const f=runtime();
    await f.R.complete(f[which],f.R.session(),1);
    assert.deepEqual(f.calls,which==='entry'?['EntryAbility']:['EntryAbility','InstallAbility']);
  }
});

test('new interactions, queued installs and staged picker grants prevent late window cleanup',async()=>{
  for(const action of ['newRequest','pending','local','touch']) {
    const f=runtime(),session=f.R.session();
    if(action==='touch')f.R.touch();else f[action]();
    await f.R.complete(f.install,session,1);
    assert.deepEqual(f.calls,[]);
  }
  const f=runtime(),session=f.R.session();
  f.entry.terminateSelf=async()=>{f.calls.push('entry');f.newRequest();};
  await f.R.complete(f.install,session,1);
  assert.deepEqual(f.calls,['entry']);
});

test('a failed result or window cleanup can be retried without discarding the request',async()=>{
  let failed=true;
  const {InstallRequests:R,InstallResponse}=loadEts('installer/InstallRequests',{},
    {AppStorage:{get:()=>0,setOrCreate(){}}});
  R.configure(async()=>{if(failed)throw Error('close failed');});
  R.receive({uri:'file://demo.hap'});const id=R.current().id;
  await assert.rejects(R.finish(id,new InstallResponse()),/close failed/);
  assert.equal(R.current().id,id);
  failed=false;await R.finish(id,new InstallResponse());assert.equal(R.pending(),false);
});

function pageFixture() {
  const source=fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/pages/Installer.ets'),'utf8');
  const imports=source.match(/^import .*;$/gm).join('\n');
  const body=source.slice(source.indexOf('  private async saveResult('),source.indexOf('  private changeDetails('));
  const code=ts.transpileModule(imports+'\nexport class Installer {\n'+body+'\n}',
    {compilerOptions:{target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS}}).outputText;
  const calls=[],options={openFails:false};
  const modules={
    '../installer/InstallerRuntime':{InstallerRuntime:{session:()=>3,complete:async()=>{calls.push('close');return true;}}},
    '../installer/InstallRequests':{InstallRequests:{revision:()=>5}},
    '../installer/RenewalService':{RenewalService:{release:()=>calls.push('release')}},
    '../jobs/HdcDeviceBridge':{HdcDeviceBridge:class {async openApp(){calls.push('open');if(options.openFails)throw Error('open failed');}}},
    '../installer/InstallerSetup':{InstallerSetup:{resume:()=>new Promise(()=>{})}}
  };
  const exports={};
  vm.runInNewContext(code,{exports,require:name=>modules[name]||{},console});
  const p=new exports.Installer();
  Object.assign(p,{stage:'success',installed:{bundleName:'test.app'},request:{id:1},local:true,
    savedResult:{status:'installed'},generation:1,disposed:false});
  p.context=()=>({});p.releaseTask=()=>calls.push('unlock');p.receipt=()=>calls.push('receipt');
  p.getUIContext=()=>({getRouter:()=>({back:()=>calls.push('back')})});
  return {p,calls,options};
}

test('Done saves the result and releases locks before closing, without showing the main page',async()=>{
  const {p,calls}=pageFixture();
  await p.finish(false);
  assert.deepEqual(calls,['unlock','receipt','release','close']);
  assert.equal(p.request,undefined);
});

test('Open failure retains the success page for retry and Done, successful Open closes afterward',async()=>{
  const {p,calls,options}=pageFixture();options.openFails=true;
  await p.finish(true);
  assert.equal(p.stage,'success');assert.equal(p.closing,false);assert.equal(p.request.id,1);
  assert.deepEqual(calls,['open']);
  options.openFails=false;await p.finish(true);
  assert.deepEqual(calls,['open','open','unlock','receipt','release','close']);
});

test('an obsolete launch completion cannot close a newer installation page',async()=>{
  const {p,calls}=pageFixture();
  p.saveResult=async()=>{p.generation++;};p.savedResult=undefined;
  await p.finish(true);
  assert.deepEqual(calls,[]);
});

test('the last cancellation closes the installer after an earlier successful queued install',async()=>{
  const f=runtime();f.R.rememberCompletion(f.R.session(),1);
  const {default:Ability}=loadEts('entryability/InstallAbility',{
    '@kit.AbilityKit':{UIAbility:class{}},
    '../installer/InstallerRuntime':{InstallerRuntime:f.R},
    '../installer/InstallRequests':{InstallRequests:{revision:()=>1,pending:()=>false}}
  });
  const ability=new Ability();ability.context=f.install;
  await ability.complete({finishSession:-1,finishRevision:-1},{status:'cancelled'});
  assert.deepEqual(f.calls,['EntryAbility','InstallAbility']);
});
