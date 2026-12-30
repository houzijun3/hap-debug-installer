const {test} = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const {loadEts} = require('./load_ets.cjs');
const {cf,kit} = require('./identity_crypto.cjs');
const scope = JSON.stringify(['CN','u','t']);
const password = 'fixture backup password';
const id = 'A'.repeat(64);
const local = {scope,certId:'22',generation:2,certificate:'Y2VydA==',fingerprint:'B'.repeat(64),
  key:'-----BEGIN PRIVATE KEY-----fixture'};
const cryptoFramework = {...cf,createMd:alg=>{
  assert.equal(alg,'SHA256');
  const md=crypto.createHash('sha256');
  return {update:async blob=>md.update(blob.data),digest:async()=>({data:md.digest()})};
}};
const platform = {'@kit.ArkTS':kit,'@kit.CryptoArchitectureKit':{cryptoFramework}};
const envelope = loadEts('data/IdentityEnvelope',platform);

function fixture() {
  const files = new Map();
  const server = {files,requests:[],seq:0};
  const request = async (path,opts) => {
    server.requests.push({path,opts});
    assert.equal(opts.maxRedirects,0);
    assert.equal(opts.usingCache,false);
    const h=opts.header, old=files.get(path);
    const result = (responseCode,body='',etag='')=>({responseCode,result:body,header:{ETag:etag}});
    if (server.drop) throw Error('network');
    if (server.denied) return result(401);
    if (opts.method==='HEAD') return result(200);
    if (opts.method==='GET') return old ? result(200,old.body,(server.weak?'W/':'')+old.tag) : result(404);
    if (opts.method==='DELETE') { files.delete(path); return result(204); }
    assert.equal(opts.method,'PUT');
    if(!server.broken && ((h['If-None-Match']==='*' && old) ||
        (h['If-Match'] && old?.tag!==h['If-Match']))) return result(412);
    files.set(path,{tag:'"'+(++server.seq)+'"',body:opts.extraData});
    if (server.lose) {server.lose=false;throw Error('response lost');}
    return result(201);
  };
  const http={createHttp:()=>({request,destroy(){}}),HttpDataType:{STRING:1},
    RequestMethod:{PUT:'PUT',HEAD:'HEAD',GET:'GET',DELETE:'DELETE'}};
  const dav=loadEts('data/WebDavIdentityBackup',{...platform,'@kit.NetworkKit':{http},'./IdentityEnvelope':envelope});
  const config=Object.assign(new dav.DavSettings(),{server:'https://dav.example.invalid',username:'user',enabled:true,writable:true});
  const file=new dav.WebDavIdentityBackup(config,'login','demo');
  function device(primary=false) {
    const keys=crypto.generateKeyPairSync('ec',{namedCurve:'prime256v1'});
    const pub=keys.publicKey.export({format:'der',type:'spki'}).toString('base64');
    const state=new Map([['shared:'+scope,!primary],['dav:'+scope,JSON.stringify(config)]]);
    if(!primary)state.set('shared-source:'+scope,'import');
    if(primary)state.set('created:'+scope,JSON.stringify({[local.certId]:local.fingerprint}));
    const store={get:async(k,d)=>state.get(k)??d,put:async(k,v)=>state.set(k,v),delete:async k=>state.delete(k),flush:async()=>{}};
    const secrets=new Map([['-user','user'],['-login','login'],['-backup',password]]);
    const vault={device:async()=>pub,sign:async(_,data)=>crypto.sign('sha256',Buffer.from(data),keys.privateKey).toString('base64'),
      verify:async(signer,body,sig)=>assert.ok(crypto.verify('sha256',Buffer.from(body),
        {key:Buffer.from(signer,'base64'),format:'der',type:'spki'},Buffer.from(sig,'base64'))),
      get:async key=>secrets.get(key.slice(68)),put:async(k,v)=>secrets.set(k.slice(68),v),
      clear:async k=>secrets.delete(k.slice(68))};
    const mocks={'./WebDavIdentityBackup':dav,'./IdentityEnvelope':envelope,'./IdentityVault':{IdentityVault:vault}};
    const remote=loadEts('data/IdentityRemote',mocks);
    const {IdentityAuthority:A}=loadEts('data/IdentityAuthority',{...mocks,'./IdentityRemote':remote});
    return {store,state,A,authority:new A(store,scope,id),remote:()=>remote.IdentityRemote.open(store,scope),secrets,
      configure:(cfg)=>remote.IdentityRemote.configure(store,scope,cfg,'login',password)};
  }
  return {server,config,file,dav,device};
}

test('HTTPS only; DAV probe detects weak ETags, ignored preconditions and cleans up',async()=>{
  const {dav,config,file,server}=fixture();
  for (const server of ['http://example.invalid','https://user:pass@example.invalid','https://test.invalid/#demo']) {
    assert.throws(()=>new dav.WebDavIdentityBackup({...config,server},'secret','x'));
  }
  assert.ok(await file.test());
  assert.equal(server.files.size,0);
  for (const option of ['weak','broken']) {
    server[option]=true;
    assert.equal(await file.test(),false);
    assert.equal(server.files.size,0);
    server[option]=false;
  }
  server.denied=true;
  await assert.rejects(file.test(),/密码/);
  server.denied=false;server.drop=true;
  await assert.rejects(file.read(),/网络/);
});

test('DAV recovers a lost PUT response by GET, rejects stale revision and read-only writes',async()=>{
  const {dav,config,file,server}=fixture();
  server.lose=true;
  const rev=await file.write('HDI1.one','');
  assert.equal(server.requests.filter(r=>r.opts.method==='PUT').length,1);
  await file.write('HDI1.two',rev);
  await assert.rejects(file.write('HDI1.three',rev),/变化/);
  assert.equal((await file.read()).encrypted,'HDI1.two');
  const ro=new dav.WebDavIdentityBackup({...config,writable:false},'login','demo');
  await assert.rejects(ro.write('HDI1.old',rev),/仅支持恢复/);
  assert.equal((await ro.read()).encrypted,'HDI1.two');
});

test('encrypted locator bootstraps recovery; no stale overwrite or same-generation conflict',async()=>{
  const {device,server}=fixture();
  const one=await device(true).remote(), two=await device().remote();
  assert.equal(await two.sync(id,local,false),2);
  assert.equal(server.files.size,0);
  await one.sync(id,local,true);
  const saved=await two.restore();
  assert.deepEqual({...await envelope.IdentityEnvelope.open(saved,password,scope)},local);
  await assert.rejects(envelope.IdentityEnvelope.open(saved,password,'other team'),/团队/);
  assert.equal(await two.sync(id,{...local,generation:1},false),2);
  for(const generation of [1,2])await assert.rejects(one.sync(id,{...local,generation,certId:'1'},true),/核对/);
  await assert.rejects(two.sync('D'.repeat(64),local,false),/不同/);
  assert.equal(await two.restore(),saved);
  await one.sync(id,{...local,generation:3,certId:'23'},true);
  assert.equal((await envelope.IdentityEnvelope.open(await two.restore(),password,scope)).certId,'23');
  for(const [name,value] of server.files) {
    assert.ok(!name.includes('user')&&!name.includes(scope));
    assert.ok(value.body.startsWith('HDI1.')&&!value.body.includes(local.key));
  }
});
const code='a'.repeat(48), next='b'.repeat(48);
const yes=async()=>true;
test('encrypted offline exchange demotes before output, resumes and binds one recipient once',async()=>{
  const {device}=fixture();
  const a=device(true),b=device(),c=device();
  const req=await b.authority.request(password,false);
  await assert.rejects(a.authority.transfer(local,password,req,async()=>false),/取消/);
  assert.equal(a.state.get('shared:'+scope),false);
  await a.authority.transfer(local,password,req,yes);
  assert.equal(a.state.get('shared:'+scope),true);
  const resumed=await new a.A(a.store,scope,id).resume(password);
  await assert.rejects(c.authority.receive(local,password,resumed),/请求/);
  await b.authority.receive(local,password,resumed);
  await assert.rejects(b.authority.receive(local,password,resumed),/请求/);
  assert.equal(b.state.get('shared:'+scope),false);
  await assert.rejects(a.A.reserve(a.store,scope,'delete:22'),/共享/);
});

test('online transfer, lost owner reconnect and independent recovery secret',async()=>{
  const {device}=fixture();
  const a=device(true),b=device(),c=device();
  await assert.rejects(c.authority.manage('recover',local,code,next),/恢复码/);
  await (await a.remote()).sync(id,local,true);
  await a.authority.manage('enable',local,'',code);
  await assert.rejects(a.configure({...fixture().config,enabled:false}),/关闭协调/);
  await b.authority.request('',true);
  await a.authority.transfer(local,'','',yes);
  await b.authority.reconcile(local);
  assert.equal(a.state.get('shared:'+scope),true);
  assert.equal(b.state.get('shared:'+scope),false);
  await assert.rejects(c.authority.manage('recover',local,'wrong',next),/恢复码/);
  await c.authority.manage('recover',local,code,next);
  await assert.rejects(b.A.reserve(b.store,scope,'create:22'),/共享/);
  assert.equal(b.state.get('shared:'+scope),true);
  await assert.rejects(a.authority.manage('recover',local,code,next),/恢复码/);
  await c.authority.manage('disable',local,'','');
  assert.ok(!c.state.get('coord:'+scope));
});

test('concurrent takeovers have one winner; rotation blocks recovery until confirmed',async()=>{
  const {device,server}=fixture();
  const a=device(true),b=device(),c=device();
  await (await a.remote()).sync(id,local,true);
  await a.authority.manage('enable',local,'',code);
  await a.A.reserve(a.store,scope,'delete:22');
  await assert.rejects(b.authority.manage('recover',local,code,next),/换证/);
  server.drop=true;
  await assert.rejects(a.A.reserve(a.store,scope,'create:22'),/网络/);
  server.drop=false;
  a.state.set('issuing:'+scope,'request:22');
  await assert.rejects(a.authority.reconcile(local),/换证/);
  a.state.delete('issuing:'+scope);
  await a.authority.reconcile(local);
  const result=await Promise.allSettled([b,c].map(d=>d.authority.manage('recover',local,code,next)));
  assert.equal(result.filter(r=>r.status==='fulfilled').length,1);
  await a.authority.reconcile(local);
  assert.equal(a.state.get('shared:'+scope),true);
});

test('cold check, foreground interval, manual bypass, lock deferral and logout',async()=>{
  let calls=0,locked=true,account={site:'CN',userId:'u',teamId:'t'};
  const map=new Map();
  const store={get:async(k,d)=>map.get(k)??d,put:async(k,v)=>map.set(k,v),flush:async()=>{}};
  const {IdentitySyncService:S}=loadEts('data/IdentitySyncService',{
    './IdentityVault':{IdentityVault:{unlocked:async()=>{if(locked)throw Error('解锁后同步');}}},
    './SigningIdentity':{EnrollmentOptions:class{},SigningIdentityRecovery:{
      load:async()=>({certId:'22'}),enroll:async(c,a,opt)=>{assert.ok(opt.refreshCertificate&&opt.checkOnly);calls++;},
      commitSync:async(c,a,work)=>work()}},
    './AccountService':{AccountService:{current:async()=>account}},
    './IdentityRemote':{IdentityRemote:{settings:async()=>({enabled:false})}},
    '@kit.ArkData':{preferences:{getPreferences:async()=>store}}
  },{AppStorage:{setOrCreate:(k,v)=>map.set(k,v)}});
  await assert.rejects(S.run({}),/解锁/);
  assert.equal(map.get('identitySyncStatus'),'解锁后同步');
  locked=false;
  await Promise.all([S.run({}),S.run({}),S.run({},true)]);
  await S.run({});
  assert.equal(calls,1);
  await S.run({},true);
  assert.equal(calls,2);
  await S.logout({});
  await S.run({});
  assert.equal(calls,3);
  account={...account,teamId:'other'};
  await S.run({});
  assert.equal(calls,4);
});

test('new registration recovers an interrupted conditional create and blocks offline mutations',async()=>{
  const {device,server}=fixture();
  const a=device(true);
  await (await a.remote()).sync(id,local,true);
  const put=a.store.put;
  a.store.put=async (key,value)=>{
    await put(key,value);
    if(key==='coord-init:'+scope) server.drop=true;
  };
  await assert.rejects(a.authority.manage('enable',local,'',code),/网络/);
  await assert.rejects(a.A.reserve(a.store,scope,'delete:22'),/网络/);
  server.drop=false;
  await new a.A(a.store,scope,id).reconcile(local);
  assert.equal(a.state.get('coord-init:'+scope),undefined);
  assert.equal(a.state.get('coord:'+scope),id);
  const result=await Promise.allSettled([1,2].map(()=>a.A.reserve(a.store,scope,'delete:22')));
  assert.equal(result.filter(r=>r.status==='fulfilled').length,1);
});

test('weak server disables automatic writes and secrets stay outside preferences',async()=>{
  const {device,server,config}=fixture();
  const a=device(true);
  server.weak=true;
  assert.equal(await a.configure(config),false);
  const stored=a.state.get('dav:'+scope);
  assert.equal(JSON.parse(stored).writable,false);
  assert.equal(JSON.parse(stored).username,'');
  for(const secret of ['login',password]) assert.ok(!stored.includes(secret));
  await assert.rejects((await a.remote()).sync(id,local,true),/仅支持恢复/);
  assert.equal(server.files.size,0);
});

test('legacy roles require evidence, explicit local authorization never fabricates creation receipts',async()=>{
  const {device}=fixture(), a=device(true);
  const {IdentityRole:R}=loadEts('data/IdentityRole');
  a.state.delete('dav:'+scope);
  a.state.delete('created:'+scope);
  assert.equal(await R.describe(a.store,scope,local.certId,local.fingerprint),'身份待核对');
  await R.grant(a.store,scope,local.certId,local.fingerprint,'selection');
  assert.equal(await R.describe(a.store,scope,local.certId,local.fingerprint),'主设备');
  assert.equal(a.state.get('created:'+scope),undefined);
  assert.equal(await R.describe(a.store,scope,'other',local.fingerprint),'身份待核对');
  a.state.set('shared:'+scope,true);
  a.state.set('shared-source:'+scope,'import');
  assert.equal(await R.describe(a.store,scope,local.certId,local.fingerprint),'共享设备');
  a.state.set('remote-pending:'+scope,id);
  assert.equal(await R.describe(a.store,scope,local.certId,local.fingerprint),'管理权待核对');
  await assert.rejects(a.A.reserve(a.store,scope,'delete:22'),/共享|管理权/);
});

test('first WebDAV binding elects one owner without requiring a recovery code',async()=>{
  const {device}=fixture(), a=device(true), b=device(true);
  a.state.delete('created:'+scope); b.state.delete('created:'+scope);
  await Promise.all([a.authority.bootstrap(local),b.authority.bootstrap(local)]);
  const owner=[a,b].find(d=>!d.state.get('shared:'+scope));
  const other=[a,b].find(d=>d.state.get('shared:'+scope));
  assert.ok(owner && other);
  assert.equal(owner.state.get('coord:'+scope),id);
  assert.equal(other.state.get('remote-bound:'+scope),id);
  for(const d of [a,b]) assert.equal(d.state.get('created:'+scope),undefined);
  await assert.rejects(other.A.reserve(other.store,scope,'create:new'),/共享/);
  await owner.A.reserve(owner.store,scope,'create:new');
  await owner.authority.reconcile(local);
  await owner.authority.manage('renew',local,'',code);
});

test('first binding pins the account index and cannot elect a different key or imported owner',async()=>{
  const {device}=fixture(), a=device(true), b=device(true), shared=device();
  await a.authority.bootstrap(local);
  await assert.rejects(new b.A(b.store,scope,'D'.repeat(64)).bootstrap(local),/不同/);
  await assert.rejects(b.A.reserve(b.store,scope,'delete:22'),/管理权/);
  await shared.authority.bootstrap(local);
  assert.equal(shared.state.get('shared:'+scope),true);
  const separate=fixture(), imported=separate.device();
  await assert.rejects(imported.authority.bootstrap(local),/转移/);
  await assert.rejects(imported.A.reserve(imported.store,scope,'create:new'),/共享/);
});

test('missing registered control, offline retries and endpoint changes retain the mutation guard',async()=>{
  const {device,server,config}=fixture(), a=device(true);
  server.drop=true;
  await assert.rejects(a.authority.bootstrap(local),/网络/);
  await assert.rejects(a.A.reserve(a.store,scope,'delete:22'),/管理权/);
  await assert.rejects(a.configure({...config,server:'https://other.invalid'}),/关闭协调/);
  server.drop=false;
  await a.authority.reconcile(local);
  for(const key of server.files.keys()) if(key.endsWith('.authority')) server.files.delete(key);
  await assert.rejects(a.authority.reconcile(local),/管理记录缺失/);
  await assert.rejects(a.A.reserve(a.store,scope,'delete:22'),/管理记录缺失/);
});

test('a lost first-owner PUT response is recovered without issuing a second owner record',async()=>{
  const {device,server}=fixture(), a=device(true);
  await (await a.remote()).claim(id);
  server.lose=true;
  await a.authority.bootstrap(local);
  assert.equal(a.state.get('shared:'+scope),false);
  assert.equal(server.requests.filter(r=>r.path.endsWith('.authority') && r.opts.method==='PUT').length,1);
});

test('legacy inferred shared flags require verification, imported and transferred evidence stays shared',async()=>{
  const {device}=fixture(),a=device(true);
  a.state.delete('dav:'+scope);a.state.delete('created:'+scope);
  a.state.set('shared:'+scope,true);
  const {IdentityRole:R}=loadEts('data/IdentityRole');
  assert.equal(await R.shared(a.store,scope),false);
  assert.equal(await R.describe(a.store,scope,local.certId,local.fingerprint),'身份待核对');
  a.state.set('import-scope',scope);
  assert.equal(await R.shared(a.store,scope),true);
  a.state.delete('import-scope');a.state.set('epoch:'+scope,1);
  assert.equal(await R.shared(a.store,scope),true);
});

test('a registered owner cannot recreate a missing account locator',async()=>{
  const {device,server}=fixture(),a=device(true);
  await a.authority.bootstrap(local);
  for(const key of server.files.keys()) if(key.endsWith('.index'))server.files.delete(key);
  const puts=server.requests.filter(r=>r.opts.method==='PUT').length;
  await assert.rejects(a.authority.bootstrap(local),/记录已变化/);
  await assert.rejects(a.A.reserve(a.store,scope,'delete:22'),/管理权/);
  assert.equal(server.requests.filter(r=>r.opts.method==='PUT').length,puts);
});
