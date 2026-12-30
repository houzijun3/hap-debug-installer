const {test} = require('node:test');
const assert = require('node:assert/strict');
const {loadEts} = require('./load_ets.cjs');

function environment(deviceType) {
  const env = loadEts('jobs/DeviceEnvironment', {'@kit.BasicServicesKit': {deviceInfo: {deviceType}}});
  env.DeviceEnvironment.initialize();
  return env;
}

test('hardware type is independent of the window and unknown hardware cannot install', () => {
  for (const type of ['phone', 'tablet', '2in1']) {
    const {DeviceEnvironment:E} = environment(type);
    assert.equal(E.localType(), type);
    assert.equal(E.desktop(), type === '2in1');
  }
  for (const unknown of [undefined, '', 'default', 'tv']) {
    assert.throws(() => environment(unknown).DeviceEnvironment.localType(), /暂不支持/);
  }
});

test('only genuine desktop entry declarations enable desktop HAP and APP installs', async () => {
  const {InstallDeviceCompatibility:C} = loadEts('jobs/InstallDeviceCompatibility', {
    '../jobs/DeviceEnvironment': environment('2in1'),
    '../data/DeviceSupportDisplay':loadEts('data/DeviceSupportDisplay', {'./ReleaseInfo':loadEts('data/ReleaseInfo')})
  });
  const {PackageArchive:A} = loadEts('jobs/PackageArchive');
  const entry = (...deviceTypes) => ({moduleType:'entry',deviceTypes});
  const feature = {moduleType:'feature',deviceTypes:['2in1']};
  for (const types of [[], ['phone'], ['pc'], ['default'], A.deviceTypes([entry('phone'),feature]),
    A.deviceTypes([entry('2in1'),entry()])]) {
    await assert.rejects(C.confirmPackage({},types,''), /未声明/);
  }
  assert.equal(await C.confirmPackage({},['tablet','2in1'],''),true);
  assert.equal(await C.confirmPackage({},A.deviceTypes([entry('phone'),entry('2in1')]),''),true);
  await assert.rejects(C.confirmPackage({installTarget:'remote'},['2in1'],''),/仅支持本机/);
});

test('desktop download policy permits wired networks, cellular requires opt-in', async () => {
  const connection = {NetBearType:{BEARER_WIFI:1,BEARER_CELLULAR:0,BEARER_ETHERNET:3},
    getDefaultNet:async()=>1, getNetCapabilities:async()=>({bearerTypes:[bearer]})};
  let bearer, mobile = '';
  for (const type of ['phone','tablet','2in1']) {
    const {Updates} = loadEts('updates/Updates', {
      '../jobs/DeviceEnvironment':environment(type), '@kit.NetworkKit':{connection},
      '@kit.ArkData':{preferences:{getPreferencesSync:()=>({getSync:()=>mobile})}}
    });
    const db = new Updates({});
    mobile = ''; bearer=1; assert.equal(await db.network(),true);
    bearer=3; assert.equal(await db.network(),type==='2in1');
    bearer=0; assert.equal(await db.network(),false);
    mobile='yes'; assert.equal(await db.network(),true);
    bearer=4; assert.equal(await db.network(),false);
  }
});

test('single file grants enter preview; multiple items, text and web links do not', () => {
  class File { constructor(uri) { this.uri=uri; } getTypes(){return ['general.file'];} }
  const {PackageDrop:D}=loadEts('jobs/PackageDrop',{
    '@kit.ArkData':{unifiedDataChannel:{File}}, './LocalImport':loadEts('jobs/LocalImport')
  });
  const file=new File('file://docs/demo.HAP');
  assert.equal(D.uri([file]),file.uri);
  const record={getTypes:()=>['general.file-uri'],getEntry:()=>({oriUri:'file://docs/test.app'})};
  assert.equal(D.uri([record]),'file://docs/test.app');
  for(const records of [[],[file,file],[new File('https://example.org/a.hap')],[new File('file://docs/demo.txt')],[{getTypes:()=>[]}]]){
    assert.equal(D.uri(records),'');
  }
});

test('resizing and larger fonts keep the list at the rail and centre only the reading pane', () => {
  const {AdaptiveLayout}=loadEts('theme/AdaptiveLayout');
  const {InstallerLayout}=loadEts('installer/InstallerLayout');
  for(const [w,h,rail] of [[360,780,0],[800,1280,72],[540,720,0],[768,600,72],[960,640,144],
    [1280,800,213],[1440,900,232],[1920,1080,232]]) {
    assert.equal(new AdaptiveLayout(w,1).rail,rail);
    const view = new InstallerLayout(w,h);
    assert.ok(view.width<=488 && view.contentWidth<=620 && view.button*2+view.bottom+view.gap<h);
  }
  for(const scale of [1,1.25,1.75,2]) for(let w=320;w<=2100;w++) {
    const v=new AdaptiveLayout(w,scale);
    assert.equal(v.split,w/scale>=960);
    assert.ok(v.listX>=v.rail && v.detailX>=v.rail && v.detailX+v.detail<=w);
    if(v.split) {
      assert.equal(v.listX,v.rail);
      assert.ok(v.list>=320 && v.list<=480 && v.detail>=420 && v.detail-2*v.inset<=840);
      const before=v.detailX-v.listX-v.list;
      const after=w-v.detailX-v.detail;
      assert.ok(before>=0 && Math.abs(before-after)<=1);
    } else {
      assert.ok(Math.abs(v.listX-v.rail-(w-v.listX-v.list))<=1);
    }
  }
});

test('vertical installer keeps both actions below the scrolling review in short and wide windows', () => {
  const {InstallerLayout,InstallerMeasurements,InstallerFit}=loadEts('installer/InstallerLayout');
  for(const [w,h] of [[320,240],[540,720],[768,360],[960,640],[1280,800],[1920,1080]]) {
    const view=new InstallerLayout(w,h);
    const sizes=new InstallerMeasurements();
    sizes.available=h-view.bottom-2*view.button-view.gap;
    sizes.title=64;
    sizes.permission=62;
    sizes.notes=1500;
    const fit=new InstallerFit(view,sizes,true,true,true);
    assert.ok(sizes.available>0 && view.width<=view.contentWidth && view.contentWidth<=w);
    assert.ok(fit.icon>=42 && fit.notesMax>=63 && fit.notesMax<sizes.notes);
    if(h>=640) {
      const header=fit.top+fit.icon+fit.nameGap+sizes.title+fit.statusGap+sizes.status;
      const cards=2*fit.cardGap+sizes.permission+40+sizes.heading+fit.notesMax;
      assert.ok(header+cards+fit.bottom<=sizes.available);
    }
  }
});

test('desktop FileOpen closes the workspace and returns the receipt after the queue drains', async () => {
  const calls=[];
  let pending=false;
  const {default:Ability}=loadEts('entryability/InstallAbility',{
    '@kit.AbilityKit':{UIAbility:class{}},
    '../jobs/DeviceEnvironment':environment('2in1'),
    '../installer/InstallRequests':{InstallRequests:{pending:()=>pending,revision:()=>1}},
    '../installer/InstallerRuntime':{InstallerRuntime:{session:()=>1,completionPending:()=>false,complete:async(context,s,r,result)=>{
      calls.push('entry');
      if(result) await context.terminateSelfWithResult(result); else await context.terminateSelf();
    }}}
  });
  const win=new Ability();
  win.context={terminateSelf:async()=>calls.push('close'), moveAbilityToBackground:async()=>calls.push('hide'),
    terminateSelfWithResult:async result=>calls.push(result.want.parameters.requestId)};
  await win.complete({callerCode:'',requestId:'first'},{status:'installed'});
  await win.complete({callerCode:'5',requestId:'second'},{status:'installed'});
  pending=true;
  await win.complete({callerCode:''},{status:'failed'});
  assert.deepEqual(calls,['entry','close','entry','second']);
});

test('desktop authorization errors keep protocol details out of the UI',()=>{
  const {ConnectionHint:H}=loadEts('jobs/ConnectionHint');
  assert.equal(H.desktop('[Fail] device unauthorized'),'等待系统授权');
  assert.match(H.desktop('not supported'),/暂不可用/);
  assert.match(H.desktop('connection refused'),/端口/);
});
