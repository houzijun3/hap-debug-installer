import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';

export class IdentityPayload {
  scope: string = '';
  generation: number = 0;
  certId: string = '';
  fingerprint: string = '';
  key: string = '';
  certificate: string = '';
}

const LIMIT = 65536;
const MAGIC = 'HDI1';
const codec = new util.Base64Helper();

export class IdentityEnvelope {
  private static async cipher(password: string, salt: Uint8Array, iv: Uint8Array,
    tag?: Uint8Array): Promise<cryptoFramework.Cipher> {
    const params: cryptoFramework.ScryptSpec = {
      algName: 'SCRYPT', passphrase: password, salt: salt, n: 65536, r: 8, p: 1,
      keySize: 32, maxMemory: 96 * 1024 * 1024
    };
    const derived = await cryptoFramework.createKdf('SCRYPT').generateSecret(params);
    try {
      const key = await cryptoFramework.createSymKeyGenerator('AES256').convertKey(derived);
      try {
        const spec: cryptoFramework.GcmParamsSpec = {
          algName: 'GcmParamsSpec', iv: { data: iv }, authTag: { data: tag ?? new Uint8Array(16) },
          aad: { data: new util.TextEncoder().encodeInto(MAGIC) }
        };
        const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
        await cipher.init(tag ? cryptoFramework.CryptoMode.DECRYPT_MODE : cryptoFramework.CryptoMode.ENCRYPT_MODE,
          key, spec);
        return cipher;
      } finally { key.clearMem(); }
    } finally { derived.data.fill(0); }
  }

  static async seal(value: IdentityPayload, password: string): Promise<string> {
    return IdentityEnvelope.encrypt(JSON.stringify(value), password);
  }

  static async encrypt(data: string, password: string): Promise<string> {
    if (password.length < 12 || password.length > 128 || !password.trim()) throw new Error('请设置 12 至 128 位迁移密码');
    const random = cryptoFramework.createRandom();
    const salt = (await random.generateRandom(16)).data;
    const iv = (await random.generateRandom(12)).data;
    const cipher = await IdentityEnvelope.cipher(password, salt, iv);
    const plain = new util.TextEncoder().encodeInto(data);
    try {
      const encrypted = (await cipher.doFinal({ data: plain })).data;
      return [MAGIC, codec.encodeToStringSync(salt), codec.encodeToStringSync(iv),
        codec.encodeToStringSync(encrypted)].join('.');
    } finally { plain.fill(0); }
  }

  static async decrypt(text: string, password: string): Promise<string> {
    if (text.length > LIMIT || password.length < 12 || password.length > 128) throw new Error('签名身份文件或密码无效');
    const fields = text.split('.');
    if (fields.length !== 4 || fields[0] !== MAGIC) {
      throw new Error('不支持的签名身份文件');
    }
    try {
      const salt = codec.decodeSync(fields[1]);
      const iv = codec.decodeSync(fields[2]);
      const data = codec.decodeSync(fields[3]);
      if (codec.encodeToStringSync(salt) !== fields[1] || codec.encodeToStringSync(iv) !== fields[2] ||
        codec.encodeToStringSync(data) !== fields[3]) throw new Error();
      if (salt.length !== 16 || iv.length !== 12 || data.length <= 16) throw new Error();
      const cipher = await IdentityEnvelope.cipher(password, salt, iv, data.slice(-16));
      const plain = (await cipher.doFinal({ data: data.slice(0, -16) })).data;
      try {
        return new util.TextDecoder('utf-8', { fatal: true }).decodeToString(plain);
      } finally { plain.fill(0); }
    } catch (_) { throw new Error('迁移密码错误或文件已损坏'); }
  }

  static async open(text: string, password: string, scope: string): Promise<IdentityPayload> {
    const payload = JSON.parse(await IdentityEnvelope.decrypt(text, password)) as IdentityPayload;
    if (payload.scope !== scope) throw new Error('请使用相同的华为账号和团队');
    if (typeof payload.key !== 'string' || typeof payload.certId !== 'string' ||
      typeof payload.fingerprint !== 'string' || typeof payload.certificate !== 'string' ||
      !Number.isSafeInteger(payload.generation) || payload.generation < 0 ||
      !/^\d{1,64}$/.test(payload.certId) || !/^[A-F0-9]{64}$/.test(payload.fingerprint) ||
      !/^-----BEGIN PRIVATE KEY-----/.test(payload.key) || payload.key.length > 4096 ||
      !payload.certificate || payload.certificate.length > 32768) throw new Error('签名身份文件无效');
    return payload;
  }
}

export class BackupObject {
  encrypted: string = '';
  revision: string = '';
}

// Provider receives only ciphertext and an opaque revision, never the password.
export interface IdentityBackupProvider {
  read(): Promise<BackupObject>;
  write(encrypted: string, expectedRevision: string): Promise<string>;
}

export class LocalIdentityBackup implements IdentityBackupProvider {
  private uri: string;
  constructor(uri: string) { this.uri = uri; }

  private revision(stat: fileIo.Stat): string {
    return [stat.ino, stat.size, stat.mtime, stat.ctime].join(':');
  }

  async read(): Promise<BackupObject> {
    const file = fileIo.openSync(this.uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = fileIo.statSync(file.fd);
      if (stat.size <= 0 || stat.size > LIMIT) throw new Error('签名身份文件大小异常');
      const bytes = new ArrayBuffer(stat.size);
      if (fileIo.readSync(file.fd, bytes) !== stat.size) throw new Error('文件读取不完整');
      const result = new BackupObject();
      result.revision = this.revision(stat);
      result.encrypted = new util.TextDecoder().decodeToString(new Uint8Array(bytes));
      return result;
    } finally { fileIo.closeSync(file); }
  }

  async write(encrypted: string, expectedRevision: string): Promise<string> {
    if (encrypted.length > LIMIT || !encrypted.startsWith(MAGIC + '.')) throw new Error('备份格式异常');
    const file = fileIo.openSync(this.uri, fileIo.OpenMode.READ_WRITE);
    try {
      const stat = fileIo.statSync(file.fd);
      if ((stat.size ? this.revision(stat) : '') !== expectedRevision) throw new Error('文件已存在或已变化，请另存为新文件');
      if (fileIo.writeSync(file.fd, encrypted) !== encrypted.length) throw new Error('写入备份失败');
      fileIo.truncateSync(file.fd, encrypted.length);
      fileIo.fsyncSync(file.fd);
      return this.revision(fileIo.statSync(file.fd));
    } finally { fileIo.closeSync(file); }
  }
}
