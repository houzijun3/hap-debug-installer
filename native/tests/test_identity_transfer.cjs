const {test}=require('node:test');
const assert=require('node:assert/strict');
const crypto=require('node:crypto');
const {loadEts}=require('./load_ets.cjs');

// Exercise the production envelope against independent Node crypto primitives.
const cf={
  CryptoMode:{DECRYPT_MODE:0,ENCRYPT_MODE:1},
  createRandom:()=>({generateRandom:async n=>({data:crypto.randomBytes(n)})}),
  createKdf:alg=>({generateSecret:async p=>{
    assert.equal(alg,'SCRYPT');
    return {data:crypto.scryptSync(p.passphrase,p.salt,p.keySize,{N:p.n,r:p.r,p:p.p,maxmem:p.maxMemory})};
  }}),
  createSymKeyGenerator:()=>({convertKey:async b=>({data:Buffer.from(b.data),clearMem(){this.data.fill(0);}})}),
  createCipher:alg=>({
    async init(enc,k,p){
      assert.equal(alg,'AES256|GCM|NoPadding');
      this.enc=enc;
      this.c=(enc?crypto.createCipheriv:crypto.createDecipheriv)('aes-256-gcm',k.data,p.iv.data);
      this.c.setAAD(p.aad.data);
      if(!enc)this.c.setAuthTag(p.authTag.data);
    },
    async doFinal(b){
      const c=this.c;
      return {data:Buffer.concat([c.update(b.data),c.final(),...(this.enc?[c.getAuthTag()]:[])])};
    }
  })
};
const kit={util:{
  Base64Helper:class {
    encodeToStringSync(v){return Buffer.from(v).toString('base64');}
    decodeSync(v){return Uint8Array.from(Buffer.from(v,'base64'));}
  },
  TextEncoder:class {encodeInto(s){return Buffer.from(s);}},
  TextDecoder:class {decodeToString(v){return new TextDecoder('utf8',{fatal:true}).decode(v);}}
}};
const account={site:'CN',userId:'u',teamId:'t'};
const scope=JSON.stringify(['CN','u','t']),password='test only passphrase';
const sample={scope,generation:3,certId:'123',fingerprint:'A'.repeat(64),
  key:'-----BEGIN PRIVATE KEY-----fixture',certificate:'Y2VydA=='};
const io={OpenMode:{},openSync:uri=>({fd:uri}),closeSync(){},statSync:file=>({
  ino:1,size:file.data.length,mtime:file.rev,ctime:0}),
  writeSync:(file,data)=>{file.rev++;file.data=data;return data.length;},
  readSync:(file,out)=>{new Uint8Array(out).set(Buffer.from(file.data));return file.data.length;},
  truncateSync(){},fsyncSync(){}};
const envelope=loadEts('data/IdentityEnvelope',{'@kit.ArkTS':kit,'@kit.CryptoArchitectureKit':{cryptoFramework:cf},
  '@kit.CoreFileKit':{fileIo:io}});
const {IdentityEnvelope:E,LocalIdentityBackup:Local}=envelope;
const {IdentityTransfer:T}=loadEts('data/IdentityTransfer',{'@kit.ArkTS':kit,'./IdentityEnvelope':envelope});
test('identity round trip, randomized salt/IV, tamper and scope checks',async()=>{
  const text=await E.seal(sample,password),other=await E.seal(sample,password);
  assert.ok(!text.includes(sample.key));
  for(const i of [1,2])assert.notEqual(text.split('.')[i],other.split('.')[i]);
  assert.deepEqual({...await E.open(text,password,scope)},sample);
  await assert.rejects(E.open(text,password+'?',scope),/密码/);
  await assert.rejects(E.open(text,password,'different'),/账号/);
  const parts=text.split('.');
  const altered=Buffer.from(parts[3],'base64');altered[3]^=1;parts[3]=altered.toString('base64');
  await assert.rejects(E.open(parts.join('.'),password,scope),/损坏/);
  await assert.rejects(E.open(await E.seal({...sample,generation:-1},password),password,scope),/无效/);
  await assert.rejects(E.seal(sample,'short'),/12/);
});
test('backup: a stale revision cannot replace an existing identity',async()=>{
  const file={data:'',rev:0}, provider=new Local(file);
  await T.backup(provider,sample,password);
  const initial=await provider.read();
  file.rev++;
  await assert.rejects(provider.write('HDI1.other',initial.revision),/变化/);
  assert.equal(file.data,initial.encrypted);
  assert.deepEqual({...await E.open(file.data,password,scope)},sample);
});
test('backup: failed acknowledgement or changed bytes block identity switch',async()=>{
  for(const conflict of [true,false]){
    let saved;
    const provider={write:async (text,rev)=>{assert.equal(rev,'');saved=text;return 'v1';},
      read:async()=>({revision:conflict?'v2':'v1',encrypted:conflict?saved:saved+'x'})};
    await assert.rejects(T.backup(provider,sample,password),/变化/);
  }
});
