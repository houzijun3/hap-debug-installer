const {test} = require('node:test');
const assert = require('node:assert/strict');
const {loadEts} = require('./load_ets.cjs');

const display = loadEts('data/DeviceSupportDisplay', {'./ReleaseInfo':loadEts('data/ReleaseInfo')});
const job = {cachePath:'preview.hap', expectedSha256:'a'.repeat(64)};
function fixture(manifests, abis = {}, missing = false) {
  const files = Object.keys(manifests);
  const core = {
    readModuleJson: path => JSON.stringify(manifests[path]),
    readNativeAbis: path => abis[path] || '',
    readPackInfo: () => JSON.stringify({summary:{app:{bundleName:'org.demo.app',version:{code:42,name:'1.2'}}}}),
    listPackageEntries: () => files.map(name => ({name,size:10})),
    extractPackageEntry: async () => {}
  };
  const io = {fileIo:{statSync: () => ({size:1048576,mtime:1}), accessSync: () => true}};
  const inspector = loadEts('jobs/PackageInspector',{
    'libhap_core.so':core, './PackagePresentation':{PackagePresentation:{label:()=>'示例'}}
  });
  const {PackageArchive} = loadEts('jobs/PackageArchive',{
    'libhap_core.so':core, '@kit.CoreFileKit':io, './PackageInspector':inspector,
    './StorageBudget':{StorageBudget:{require:async()=>{}}}
  });
  if (missing) PackageArchive.modulePaths = async () => { throw Error('unavailable'); };
  const {PackageDetails} = loadEts('installer/PackageDetails',{
    'libhap_core.so':core, '@kit.CoreFileKit':io, '../jobs/PackageArchive':{PackageArchive},
    '../data/DeviceSupportDisplay':display
  });
  return {PackageDetails, PackageArchive};
}
function manifest(name, type, deviceTypes, min = 60101024) {
  return {app:{bundleName:'org.demo.app',versionCode:1,versionName:'stale',minAPIVersion:min,
    targetAPIVersion:260000026,targetMinorAPIVersion:1,targetPatchAPIVersion:3,
    compileSdkVersion:'26.0.1.130', debug:false, vendor:'Example'},
    module:{name,type,deviceTypes,mainElement:'EntryAbility',installationFree:false,deliveryWithInstall:true}};
}
function row(snapshot, section, key) {
  return snapshot.groups.find(group=>group.title===section).rows.find(field=>field.label===key);
}

test('HAP preview keeps pack.info identity, original digest, numbered APIs and explicit false flags', async () => {
  const {PackageDetails,PackageArchive} = fixture({'preview.hap':manifest('main','entry',['tablet','phone','2in1'])},
    {'preview.hap':'arm64-v8a'});
  const identity = await PackageArchive.inspect(job.cachePath);
  const snap = await PackageDetails.capture(job,identity,'demo.hap');
  assert.equal(snap.version,'1.2');
  assert.equal(row(snap,'基本信息','内部版本号').value,'42');
  assert.equal(row(snap,'基本信息','包名').copy,true);
  assert.equal(row(snap,'基本信息','安装包格式').value,'HAP');
  assert.equal(row(snap,'SDK 信息','最低 API').value,'API 24');
  assert.equal(row(snap,'SDK 信息','目标 API').value,'API 26.1.3');
  assert.equal(row(snap,'SDK 信息','编译 SDK').value,'26.0.1.130');
  assert.equal(row(snap,'构建信息','允许调试').value,'否');
  assert.equal(row(snap,'模块信息','随安装分发').value,'是');
  assert.equal(row(snap,'模块信息','免安装').value,'否');
  assert.equal(row(snap,'文件信息','SHA-256').value,job.expectedSha256);
  assert.equal(row(snap,'文件信息','原始文件名').value,'demo.hap');
  assert.deepEqual([...snap.devices],['phone','tablet','2in1']);
  assert.ok(!JSON.stringify(snap).includes('preview.hap'));
});

test('APP lists every module, with only entry targets in the overview and no invented common minimum', async () => {
  const local = {...job,cachePath:'demo.app'};
  const {PackageDetails,PackageArchive} = fixture({
    'demo.app.module-0.hsp':manifest('shared','shared',['tv'],27),
    'demo.app.module-1.hap':manifest('handheld','entry',['phone','tablet'],24),
    'demo.app.module-2.hap':manifest('desktop','entry',['2in1'],26)
  }, {'demo.app.module-1.hap':'arm64-v8a','demo.app.module-2.hap':'arm64-v8a,x86_64'});
  const identity = await PackageArchive.inspect(local.cachePath);
  const snap = await PackageDetails.capture(local,identity,'demo.app');
  assert.equal(identity.minApi,0);
  assert.deepEqual([...snap.devices],['phone','tablet','2in1']);
  assert.equal(row(snap,'基本信息','安装包格式').value,'APP');
  assert.equal(row(snap,'构建信息','原生库架构').value,'arm64-v8a、x86_64');
  assert.equal(row(snap,'SDK 信息','最低 API').value,'API 24、API 26');
  assert.equal(row(snap,'模块 1','声明终端').value,'电视');
  assert.equal(row(snap,'模块 2','最低 API').value,'API 24');
  assert.equal(row(snap,'模块 3','声明终端').value,'电脑');
});

test('missing optional metadata retains verified identity and does not guess terminal or debug mode', async () => {
  const {PackageDetails} = fixture({}, {}, true);
  const snap = await PackageDetails.capture(job,{bundleName:'org.demo.app',versionCode:23,deviceTypes:[]},'');
  assert.equal(snap.version,'23');
  assert.equal(snap.devices.length,0);
  assert.equal(row(snap,'基本信息','包名').value,'org.demo.app');
  assert.equal(row(snap,'构建信息','允许调试').value,'未声明');
  assert.equal(row(snap,'SDK 信息','最低 API').value,'未声明');
  assert.equal(row(snap,'文件信息','原始文件名').value,'未声明');
});

test('local and remote previews display original names without URL parameters or cache names', () => {
  const {PackageDetails:d} = fixture({});
  assert.equal(d.fileName('本地.app','',''),'本地.app');
  assert.equal(d.fileName('cache.hap','release.hap','https://example.com/artifact'),'release.hap');
  assert.equal(d.fileName('cache.hap','','https://example.com/Demo%202.hap?source=sample'),'Demo 2.hap');
  assert.equal(d.fileName('cache.hap','','https://example.com/download?name=demo.hap'),'');
});

test('details and permission controls are available only for a verified preview including empty permissions', () => {
  const {PackageDetails:d} = fixture({});
  for (const stage of ['checking','login','connect','preparing','ready','installing','retry','blocked','success','ready']) {
    assert.equal(d.visible(stage,'未声明应用权限'),stage==='ready');
    assert.equal(d.visible(stage,''),false);
  }
});

test('installer safe areas leave the information button clear of the centered icon on phones and desktops', () => {
  const {InstallerLayout, InstallerFit, InstallerMeasurements} = loadEts('installer/InstallerLayout');
  for (const [w,h] of [[320,480],[360,780],[540,720],[768,360],[960,640],[1280,800],[1920,1080]]) {
    const view = new InstallerLayout(w,h,35,24,12,22);
    const sizes = Object.assign(new InstallerMeasurements(), {
      available:h - view.bottom - 2 * view.button - view.gap,title:110,status:52,permission:98,notes:2000
    });
    const fit = new InstallerFit(view,sizes,true,true,true);
    const iconRight = view.left + (w - view.left - view.right + fit.icon) / 2;
    assert.ok(iconRight < w - view.right - 16 - 44);
    assert.ok(view.topInset + 8 + 44 < sizes.available);
    assert.equal(view.bottomInset,24);
  }
});
