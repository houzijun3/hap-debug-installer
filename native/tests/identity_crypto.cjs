const assert=require('node:assert/strict');
const crypto=require('node:crypto');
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
module.exports = {cf,kit};
