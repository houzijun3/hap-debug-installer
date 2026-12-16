const {test}=require('node:test');
const assert=require('node:assert/strict');
const {loadEts}=require('./load_ets.cjs');
const policy=loadEts('data/SideloadAclPolicy');
const key=name=>'ohos.permission.'+name;
function inspect(...groups) {
  const {PermissionReport}=loadEts('installer/PermissionReport',{
    '../data/SideloadAclPolicy':policy,
    '../jobs/PackageArchive':{PackageArchive:{permissions:async()=>groups.flat().map(key)}}
  });
  return PermissionReport.inspect('demo.app');
}
test('restricted entries are first, without extra labels or technical descriptions',async()=>{
  const r=await inspect(['INTERNET','CAMERA','READ_DOCUMENT'],['READ_DOCUMENT','READ_WRITE_DOWNLOAD_DIRECTORY','MICROPHONE']);
  r.compare(true,[key('CAMERA'),key('INTERNET')]);
  assert.equal(r.entries.length,5);
  assert.equal(r.difference,'新增 3 项权限');
  assert.deepEqual([...r.entries].map(e=>e.label),['读取文档','读取下载目录','麦克风','相机','访问互联网']);
  assert.equal(r.entries[3].use,'拍摄照片或视频');
  assert.equal(r.entries[3].sensitive,true);
  assert.equal(r.entries[4].sensitive,false);
  assert.ok(r.entries.every(e=>!/AGC|Profile|签名/.test(e.label+e.use)));
});
test('unknown declarations remain visible and cannot become ACLs',async()=>{
  const r=await inspect(['FUTURE']);
  assert.equal(r.entries[0].label,'其他权限');
  assert.equal(r.entries[0].restricted,false);
  r.compare(true);
  assert.equal(r.difference,'无法对比旧版权限');
  r.compare(true,[]);
  assert.equal(r.difference,'新增 1 项权限');
  r.compare(true,[key('FUTURE')]);
  assert.equal(r.difference,'与已安装版本相比无变化');
  r.compare(true,[key('FUTURE'),key('CAMERA')]);
  assert.equal(r.difference,'减少 1 项权限');
});
test('ordinary, sensitive, empty and unreadable packages are distinct',async()=>{
  assert.equal((await inspect(['INTERNET'])).entries[0].sensitive,false);
  assert.equal((await inspect(['CAMERA','MICROPHONE'])).entries[0].sensitive,true);
  assert.equal((await inspect([])).summary,'未声明应用权限');
  const {PermissionReport}=loadEts('installer/PermissionReport',{
    '../jobs/PackageArchive':{PackageArchive:{permissions:async()=>{throw Error('bad archive')}}}});
  assert.equal((await PermissionReport.inspect('broken')).summary,'无法读取安装包权限');
});
test('installed declarations outrank snapshots, and mismatched records are rejected',async()=>{
  const {InstallationHistory:h}=loadEts('installer/InstallationHistory');
  const state={versionCode:1,fingerprint:'abc',updateTime:7};
  h.list=async()=>[{bundleName:'demo',versionCode:1,fingerprint:'abc',installedAt:7,permissions:['old']}];
  assert.deepEqual(await h.baseline({},'demo',state),['old']);
  assert.deepEqual(await h.baseline({},'demo',{...state,requested:[]}),[]);
  for(const change of [{versionCode:2},{fingerprint:'def'},{updateTime:8}])
    assert.equal(await h.baseline({},'demo',{...state,...change}),undefined);
});
