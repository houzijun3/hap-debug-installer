const {test} = require('node:test');
const assert = require('node:assert/strict');
const {loadEts} = require('./load_ets.cjs');

const hint = /中国内地网络/;
const timeout = () => Object.assign(Error('timeout'), {code:2300028});
const response = (status=200, result='{}') => ({responseCode:status, result});
function fixture(direct, proxy, handler = () => response()) {
  const f = {direct, proxy, calls:[], probes:[], network:1, port:proxy === undefined ? 0 : 8000,
    now:100, open:0, allowed:true, pac:'', exclusions:[]};
  const connection = {
    getDefaultNetSync:()=>({netId:f.network}),
    getDefaultHttpProxy:async()=>({host:f.port?'localhost':'',port:f.port,exclusionList:f.exclusions}),
    getPacFileUrl:()=>f.pac,
    findProxyForUrl:url=>f.pacRoute(url)
  };
  const http = {RequestMethod:{GET:'GET', POST:'POST', DELETE:'DELETE'}, HttpDataType:{ARRAY_BUFFER:1},
    createHttp() {
      f.open++;
      return {destroy(){f.open--}, async request(url,options){
        const entry = {url, ...options};
        if (url === 'https://api.country.is/') {
          f.probes.push(entry);
          const source = options.usingProxy ? f.proxy : f.direct;
          if (typeof source === 'function') return source();
          return response(200, JSON.stringify({country:source}));
        }
        f.calls.push(entry);
        return handler(entry, f.calls.length);
      }};
    }};
  const jobs = loadEts('jobs/InstallJob');
  const service = loadEts('data/ServiceFailure',{'../jobs/InstallJob':jobs});
  const deps = {'@kit.ArkTS':{util:{TextDecoder:class {decodeToString(b){return new TextDecoder().decode(b)}}}},
    '@kit.NetworkKit':{http, connection}, './ServiceFailure':service, '../jobs/InstallJob':jobs,
    './PrivacyConsent':{PrivacyConsent:{isBusinessAllowed:()=>f.allowed, assertBusinessAllowed:()=>{
      if (!f.allowed) throw Error('no consent');
    }}}, './CertificateQuota':loadEts('data/CertificateQuota',{'../jobs/InstallJob':jobs,'./ServiceFailure':service})};
  const globals = {setTimeout,clearTimeout,ArrayBuffer,Date:class extends Date {static now(){return f.now}}};
  const module = loadEts('data/HuaweiNetworkRoute',deps,globals);
  deps['./HuaweiNetworkRoute'] = module;
  const {AgcClient} = loadEts('data/AgcClient',deps,globals);
  f.client = new AgcClient({site:'CN',accessToken:'test-only'});
  f.login = loadEts('data/DevEcoLogin',deps,globals).DevEcoLogin;
  f.request = (site='CN') => module.HuaweiNetworkRoute.request(site,'https://example.invalid/path?tempToken=test',
    {method:'GET',header:{private:'test'}},true);
  return f;
}

for (const [direct, proxy, preferred] of [
  ['CN','CN',true], ['US','CN',true], ['CN','HK',false], ['CN','MO',false], ['CN','TW',false],
  ['CN',null,false], ['CN',undefined,false], ['HK','SG',true], [null,null,true]
]) test('direct '+direct+', proxy '+String(proxy)+' selects '+(preferred?'system':'direct'), async()=>{
  const f = fixture(direct,proxy);
  await f.request();
  assert.deepEqual(f.calls.map(c=>c.usingProxy),[preferred]);
  assert.equal(f.probes.length,proxy === undefined ? 1 : 2);
  assert.equal(f.open,0);
  for(const p of f.probes) {
    assert.equal(p.header,undefined);
    assert.equal(p.extraData,undefined);
    assert.equal(p.usingCache,false);
    assert.equal(p.maxRedirects,0);
  }
});

test('concurrent calls share probes; TTL, network and proxy changes invalidate them',async()=>{
  const f = fixture('CN','US');
  await Promise.all([f.request(),f.request(),f.request()]);
  f.now+=599999; await f.request(); assert.equal(f.probes.length,2);
  f.now++; await f.request(); assert.equal(f.probes.length,4);
  f.network++; f.proxy='CN'; await f.request(); assert.equal(f.calls.at(-1).usingProxy,true);
  f.port++; f.proxy='TW'; await f.request(); assert.equal(f.calls.at(-1).usingProxy,false);
  assert.equal(f.probes.length,8);
});

test('unknown does not become foreign; recheck 30 seconds later',async()=>{
  const f = fixture('US',()=>{throw timeout()},()=>{throw timeout()});
  await assert.rejects(f.request(),/timeout/);
  f.now+=29999; await assert.rejects(f.request(),/timeout/);
  assert.equal(f.probes.length,2);
  f.now++; f.proxy='HK'; await assert.rejects(f.request(),hint);
  assert.equal(f.probes.length,4);
  assert.equal(f.open,0);
});

test('one stalled probe does not discard a known mainland direct path',async()=>{
  const f = fixture('CN',()=>new Promise(()=>{}));
  await f.request();
  assert.equal(f.calls[0].usingProxy,false);
  assert.equal(f.open,0);
});

test('safe AGC reads and file downloads can recover on the alternate route',async()=>{
  const f = fixture('US','HK', (call,n)=>{
    if(n%2) throw timeout();
    return response(200,call.expectDataType?new ArrayBuffer(128):'{"certList":[]}');
  });
  await f.client.certificates();
  assert.equal((await f.client.download('https://example.invalid/file')).byteLength,128);
  assert.deepEqual(f.calls.map(c=>c.usingProxy),[true,false,true,false]);
  assert.equal(f.open,0);
});

test('overseas sites do not probe or override system settings',async()=>{
  const f = fixture('CN','HK',()=>response(200,'{"certList":[]}'));
  for(const site of ['SG','RU','DE']) await f.request(site);
  assert.equal(f.probes.length,0);
  assert.ok(f.calls.every(c=>c.usingProxy === undefined));
});

test('no retry after an ambiguous one-time exchange, refresh or cloud mutation',async()=>{
  const f = fixture('HK','US',()=>{throw timeout()});
  const writes = [
    ()=>f.login.authorizeCallback('tempToken=receipt5','CN'),
    ()=>f.login.refresh({site:'CN',jwtToken:'test'}),
    ()=>f.client.registerDevice('fixture'),
    ()=>f.client.createCertificate('-----BEGIN CERTIFICATE REQUEST-----','fixture'),
    ()=>f.client.deleteCertificates(['1']),
    ()=>f.client.createProfile('name','cert',['device'],[],'com.example.app'),
    ()=>f.client.deleteProfile('1'),
    ()=>f.client.createSigningProject()
  ];
  for (const op of writes) {
    const before=f.calls.length;
    await assert.rejects(op,hint);
    assert.equal(f.calls.length,before+1);
  }
  assert.equal(f.open,0);
});

test('only final transport failures on known foreign routes receive the hint',async()=>{
  for (const [direct,proxy,expected] of [['TW',undefined,hint],['US','DE',hint],['CN','US',/timeout/],
      ['ZZ','US',/timeout/],[null,undefined,/timeout/]]) {
    const f = fixture(direct,proxy,()=>{throw timeout()});
    await assert.rejects(f.request(),expected);
    assert.equal(f.calls.length,proxy ? 2 : 1);
  }
});

test('explicit restriction can recover; generic permission, auth, quota and server failures are preserved',async()=>{
  const denied = response(403,'仅限中国内地网络访问');
  const f = fixture('CN','HK',(_,n)=>n===1?denied:response());
  assert.equal((await f.request()).responseCode,200);
  const g = fixture(null,undefined,()=>response(200,'{"ret":{"code":123,"msg":"仅限中国大陆IP"}}'));
  await assert.rejects(g.client.certificates(),hint);
  for(const status of [401,403,429,503]) {
    const h = fixture('HK','TW',()=>response(status,'access denied'));
    assert.equal((await h.request()).responseCode,status);
    assert.equal(h.calls.length,1);
  }
  const quota=fixture('US','HK',()=>response(200,'{"ret":{"code":32,"msg":"证书数量已满"}}'));
  await assert.rejects(quota.client.createCertificate('-----BEGIN CERTIFICATE REQUEST-----','t'),/上限/);
  assert.equal(quota.calls.length,1);
});

test('PAC mismatch, excluded destinations and network changes cannot cause stale warnings',async()=>{
  const f = fixture('US','HK',()=>{throw timeout()});
  f.pac='file'; f.pacRoute=url=>url.includes('country.is')?'DIRECT':'PROXY localhost:8080';
  await assert.rejects(f.request(),/timeout/);
  assert.equal(f.probes.length,1);
  const g = fixture('CN','SG');
  g.exclusions=['example.invalid'];
  await g.request(); assert.equal(g.calls[0].usingProxy,false); assert.equal(g.probes.length,1);
  const h = fixture('US','HK',()=>{h.network++;throw timeout()});
  await assert.rejects(h.request(),/timeout/);
});

test('privacy withdrawal during lookup blocks the subsequent Huawei request',async()=>{
  const f = fixture(()=>{f.allowed=false;return response(200,'{"country":"CN"}')});
  await assert.rejects(f.request(),/no consent/);
  assert.equal(f.calls.length,0);
  assert.equal(f.open,0);
});

test('parallel calls discard an obsolete route if a network changes while probing',async()=>{
  let finish;
  const f=fixture(()=>new Promise(resolve=>{finish=resolve}),'US');
  const jobs=Promise.all([f.request(),f.request()]);
  await new Promise(resolve=>setImmediate(resolve));
  f.network++;
  finish(response(200,'{"country":"CN"}'));
  await jobs;
  assert.ok(f.calls.every(c=>c.usingProxy===undefined));
  f.direct='CN'; await f.request(); assert.equal(f.calls.at(-1).usingProxy,false);
});

test('download rejection pages are classified without decoding a successful binary package',async()=>{
  const f=fixture('CN',undefined,()=>response(403,new TextEncoder().encode('仅支持中国大陆网络').buffer));
  await assert.rejects(f.client.download('https://example.invalid/profile'),hint);
  const g=fixture('CN',undefined,()=>response(200,new TextEncoder().encode('仅支持中国大陆网络'.repeat(20)).buffer));
  assert.ok((await g.client.download('https://example.invalid/profile')).byteLength>=100);
});

test('metadata and TLS errors never trigger a geographic diagnosis or retry',async()=>{
  const f=fixture('US','TW',()=>{throw Object.assign(Error('TLS'),{code:2300060})});
  await assert.rejects(f.request(),/TLS/);
  assert.equal(f.calls.length,1);
  const g=fixture('US','TW',()=>{throw timeout()});
  g.network=0;
  await assert.rejects(g.request(),/timeout/);
  assert.equal(g.probes.length,0);
});
