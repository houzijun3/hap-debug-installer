import { IdentityAuthority } from './IdentityAuthority';
import { IdentityRole } from './IdentityRole';
import { IdentitySyncService } from './IdentitySyncService';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { certificateFingerprint, keyMatchesCertificate } from 'libhap_core.so';
import { DeveloperAccount } from './DeveloperAccount';
import { CERTIFICATE_FULL, debugInventory } from './CertificateQuota';
import { AgcClient } from './AgcClient';
import { DeviceIdentity, DeviceKeyMaterial } from './DeviceIdentity';
import { ServiceFailure, ClassifiedFailure } from './ServiceFailure';
import { FailureKind } from '../jobs/InstallJob';
import { I18n } from './I18n';

const INDEX_NAME = 'signing-identity';

export class LocalSigningIdentity {
  teamId: string = '';
  accountId: string = '';
  certId: string = '';
  privateKeyPath: string = '';
  certificatePath: string = '';
  /** AGC 侧证书名；仅用于人工核对，删除/复用一律以密钥配对为准。 */
  certName: string = '';
  /** 证书到期时间（epoch 秒）；0 表示 AGC 未给出。 */
  certExpiry: number = 0;
}

export enum EnrollmentOutcome {
  RESTORED = 'restored',
  CREATED = 'created'
}

export class EnrollmentResult {
  outcome: EnrollmentOutcome = EnrollmentOutcome.RESTORED;
  identity: LocalSigningIdentity = new LocalSigningIdentity();
}

export class RotationCertificate {
  id: string = '';
  name: string = '';
  expiry: number = 0;
  fingerprint: string = '';
}

type RotationGuard = (certId: string, fingerprint: string) => Promise<boolean>;

export class EnrollmentOptions {
  checkOnly: boolean = false;
  guard?: RotationGuard;
  /** 重置时核对 AGC，不能把已被远端删除的本机证书当成可复用身份。 */
  refreshCertificate: boolean = false;
  /** 自动续期时，跳过此时间之前到期的证书。 */
  renewBeforeSeconds: number = 0;
  /** AGC 签发明确拒绝的证书；核对列表后才能恢复，不能再次直接复用。 */
  rejectedCertId: string = '';
}

// Login only restores material; an installation or manual enrollment can prepare a certificate.
export class SigningIdentityRecovery {
  private static transferring: boolean = false;
  private static syncCommit?: Promise<void>;

  // Synchronizing a verified snapshot is brief and does not involve a
  // picker. New install/renewal requests may wait for it, unlike a user
  // initiated key replacement where the selected signing key could change.
  static async commitSync(context: common.UIAbilityContext, account: DeveloperAccount,
    operation: () => Promise<void>): Promise<void> {
    if (SigningIdentityRecovery.syncCommit) throw new Error('正在同步');
    const pending = SigningIdentityRecovery.exclusive(context, account, operation);
    SigningIdentityRecovery.syncCommit = pending;
    try { await pending; }
    finally { SigningIdentityRecovery.syncCommit = undefined; }
  }

  static async exclusive(context: common.UIAbilityContext, account: DeveloperAccount,
    operation: () => Promise<void>): Promise<void> {
    if (SigningIdentityRecovery.transferring || SigningIdentityRecovery.enrollment ||
      SigningIdentityRecovery.restorations.size) throw new Error('正在核对签名身份，请稍后重试');
    SigningIdentityRecovery.transferring = true;
    try {
      const index = await preferences.getPreferences(context, INDEX_NAME);
      const scope = SigningIdentityRecovery.scope(account);
      if (await index.get('rotation:' + scope, '') || await index.get('issuing:' + scope, '') ||
        String(await index.get('deleting-cert', '')).startsWith('pending:')) throw new Error('请先核对证书变更结果');
      await operation();
    } finally { SigningIdentityRecovery.transferring = false; }
  }

  static async useShared(context: common.UIAbilityContext, account: DeveloperAccount,
    target: LocalSigningIdentity, pem: string, certificate: ArrayBuffer, generation: number,
    different: boolean): Promise<void> {
    if (!SigningIdentityRecovery.transferring) throw new Error('请通过迁移入口导入签名身份');
    const scope = SigningIdentityRecovery.scope(account);
    const dir = SigningIdentityRecovery.materialDir(context);
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const current = await SigningIdentityRecovery.load(context, account, true);
    const existing = Number(await store.get('generation:' + scope, 0));
    if (current && !different && current.certId === target.certId) return;
    if (!different && existing > generation && current?.certId !== target.certId) throw new Error('请选择较新的签名身份备份');
    if (!current && await store.get('identity', '')) throw new Error('请先核对原签名账号和材料');
    if (different && await store.get('coord:' + scope, '')) throw new Error('请先转移主设备管理权');
    if (different) {
      await store.delete('request:' + scope);
      await store.delete('grant:' + scope);
      await store.delete('epoch:' + scope);
    }
    const key = dir + '/identity.pem.new';
    const leaf = dir + '/identity.cer.import';
    target.accountId = account.userId;
    target.teamId = account.teamId;
    target.privateKeyPath = dir + '/identity.pem';
    target.certificatePath = dir + '/identity.cer';
    SigningIdentityRecovery.writeFile(key, pem);
    SigningIdentityRecovery.writeFile(leaf, certificate);
    if (!keyMatchesCertificate(key, leaf)) throw new Error('迁移材料校验失败');
    SigningIdentityRecovery.writeFile(dir + '/cert-' + target.certId + '.cer', certificate);
    // Commit intent before either rename. A restart can safely finish both.
    await store.put('shared:' + scope, true);
    await store.put('shared-source:' + scope, 'import');
    await store.put('generation:' + scope, generation);
    await store.put('shared-cert:' + scope, target.certId);
    await store.put('import-scope', scope);
    await store.put('import-target', JSON.stringify(target));
    await store.flush();
    await SigningIdentityRecovery.finishImport(context, account);
    SigningIdentityRecovery.notifyChanged();
  }

  private static async finishImport(context: common.UIAbilityContext, account: DeveloperAccount): Promise<void> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const raw = await store.get('import-target', '') as string;
    if (!raw) return;
    const dir = SigningIdentityRecovery.materialDir(context);
    const target = JSON.parse(raw) as LocalSigningIdentity;
    if (await store.get('import-scope', '') !== SigningIdentityRecovery.scope(account) ||
      target.privateKeyPath !== dir + '/identity.pem' || target.certificatePath !== dir + '/identity.cer' ||
      !/^\d{1,64}$/.test(target.certId)) throw new Error('请使用原账号完成签名身份迁移');
    const key = dir + '/identity.pem.new';
    const leaf = dir + '/identity.cer.import';
    const candidate = fileIo.accessSync(leaf) ? leaf : target.certificatePath;
    if (!keyMatchesCertificate(fileIo.accessSync(key) ? key : target.privateKeyPath, candidate) ||
      certificateFingerprint(candidate) !== certificateFingerprint(dir + '/cert-' + target.certId + '.cer')) {
      throw new Error('签名身份迁移未完成，请核对备份');
    }
    if (fileIo.accessSync(key)) fileIo.renameSync(key, target.privateKeyPath);
    if (fileIo.accessSync(leaf)) fileIo.renameSync(leaf, target.certificatePath);
    await store.put('identity', raw);
    await store.delete('import-target');
    await store.flush();
  }

  private static deletingCert: string = '';
  private static restorations: Map<string, Promise<LocalSigningIdentity | undefined>> = new Map();
  private static freshRestorations: Set<string> = new Set();

  private static notifyChanged(): void {
    AppStorage.setOrCreate<number>('signingIdentityRevision',
      (AppStorage.get<number>('signingIdentityRevision') ?? 0) + 1);
  }
  private static materialDir(context: common.UIAbilityContext): string {
    const dir = context.filesDir + '/signing-identity';
    if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
    return dir;
  }

  /// 材料仅写入应用沙箱；openSync 的第二参数是打开标志，不是 Unix 权限。
  static writeFile(path: string, bytes: ArrayBuffer | string): void {
    const file = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY |
      fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, bytes);
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** First setup only. Existing keys are immutable and are never replaced by an import. */
  static async importInitialKey(context: common.UIAbilityContext, pem: string): Promise<void> {
    if (SigningIdentityRecovery.transferring) throw new Error('正在迁移签名身份');
    if (SigningIdentityRecovery.enrollment) await SigningIdentityRecovery.enrollment;
    const task = (async (): Promise<EnrollmentResult> => {
      const key = SigningIdentityRecovery.materialDir(context) + '/identity.pem';
      if (fileIo.accessSync(key)) throw new Error('已有本机私钥，不能覆盖。原签名材料已保留');
      if (!/^-----BEGIN PRIVATE KEY-----/.test(pem) || pem.length > 4096) throw new Error('请选择未加密的 PKCS#8 EC 私钥 PEM');
      await DeviceIdentity.csrFor(pem);
      if (fileIo.accessSync(key)) throw new Error('本机签名身份已建立，原材料已保留');
      SigningIdentityRecovery.writeFile(key, pem);
      SigningIdentityRecovery.notifyChanged();
      return new EnrollmentResult();
    })();
    SigningIdentityRecovery.enrollment = task; SigningIdentityRecovery.enrollmentScope = 'initial-import';
    try { await task; }
    finally { SigningIdentityRecovery.enrollment = undefined; SigningIdentityRecovery.enrollmentScope = ''; }
  }

  static async load(context: common.UIAbilityContext,
    account: DeveloperAccount, allowExpired: boolean = false): Promise<LocalSigningIdentity | undefined> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    if (await store.get('import-target', '')) await SigningIdentityRecovery.finishImport(context, account);
    const raw = await store.get('identity', '') as string;
    if (raw.length === 0) return undefined;
    try {
      const row = JSON.parse(raw) as Record<string, Object>;
      const identity = new LocalSigningIdentity();
      identity.accountId = String(row['accountId'] ?? '');
      identity.teamId = String(row['teamId'] ?? '');
      if (row['teamId'] && String(row['teamId']) !== account.teamId) return undefined;
      identity.certId = String(row['certId'] ?? '');
      identity.privateKeyPath = String(row['privateKeyPath'] ?? '');
      identity.certificatePath = String(row['certificatePath'] ?? '');
      const name = String(row['certName'] ?? '');
      identity.certName = /^[A-Za-z0-9._-]{1,64}$/.test(name) ? name : '';
      // 删除请求发出前先标记该证书；即使进程在 AGC 已删除、清理本机材料前
      // 退出，也不能把仍在沙箱里的旧证书当作有效身份继续签名。
      const marker = await store.get('deleting-cert', '') as string;
      const identityKey = identity.accountId + ':' + identity.certId;
      if (marker === 'pending:' + identityKey || marker === 'deleted:' + identityKey) {
        return undefined;
      }
      const expiry = Number(row['certExpiry'] ?? 0);
      identity.certExpiry = Number.isFinite(expiry) && expiry > 0 ? Math.floor(expiry) : 0;
      const dir = SigningIdentityRecovery.materialDir(context) + '/';
      if (identity.accountId !== account.userId || !/^\d{1,64}$/.test(identity.certId) ||
        identity.privateKeyPath !== dir + 'identity.pem' || identity.certificatePath !== dir + 'identity.cer' ||
        !fileIo.accessSync(identity.privateKeyPath) ||
        !fileIo.accessSync(identity.certificatePath)) return undefined;
      // 过期证书不能算「可用身份」：过期后签出来的包设备会拒绝安装。
      // 返回 undefined 让调用方走正常流程去找同私钥的另一张证书（续期），
      // 而不是把这张已经没用的证书继续返回给用户。
      const nowSeconds = Math.floor(Date.now() / 1000);
      if (!allowExpired && identity.certExpiry > 0 && identity.certExpiry <= nowSeconds) return undefined;
      return keyMatchesCertificate(identity.privateKeyPath, identity.certificatePath) ?
        identity : undefined;
    } catch (_) {
      return undefined;
    }
  }

  /** 只复用本机保留的私钥；AGC 里有证书但没有对应私钥，不能冒充可覆盖身份。 */
  static async matchingInstalledCertificate(context: common.UIAbilityContext,
    account: DeveloperAccount, fingerprint: string): Promise<LocalSigningIdentity | undefined> {
    if (!/^[0-9A-Fa-f]{64}$/.test(fingerprint)) return undefined;
    const shared = await SigningIdentityRecovery.shared(context, account);
    const current = await SigningIdentityRecovery.restore(context, account, shared);
    if (!current) return undefined;
    const retired = await SigningIdentityRecovery.retired(context, account);
    const wanted = fingerprint.toUpperCase();
    if (certificateFingerprint(current.certificatePath) === wanted) return current;
    if (shared) return undefined;
    const agc = new AgcClient(account);
    const rows = await agc.certificates();
    const dir = SigningIdentityRecovery.materialDir(context);
    const index = await preferences.getPreferences(context, INDEX_NAME);
    const deletion = await index.get('deleting-cert', '') as string;
    const rotating = await index.get('rotation:' + SigningIdentityRecovery.scope(account), '') as string;
    let incomplete = false;
    for (const row of rows) {
      if (Number(row['certType'] ?? 0) !== 1) continue;
      const id = String(row['id'] ?? '');
      if (!/^\d{1,64}$/.test(id) || id === current.certId || id === rotating) continue;
      if (retired.includes(id) || deletion === 'pending:' + account.userId + ':' + id ||
        deletion === 'deleted:' + account.userId + ':' + id) continue;
      const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
      if (expiry > 0 && expiry <= Date.now() / 1000) continue;
      const objectId = String(row['certObjectId'] ?? '');
      if (objectId.length === 0) { incomplete = true; continue; }
      const target = dir + '/cert-' + id + '.cer';
      try {
        // AGC is authoritative for whether a saved certificate still exists.
        // A cached file is useful only after that check and key-pair validation.
        if (!fileIo.accessSync(target) || certificateFingerprint(target) !== wanted) {
          const bytes = await agc.download(await agc.certificateUrl(objectId));
          const temporary = target + '.' + Date.now() + '-' +
            Math.floor(Math.random() * 1000000) + '.part';
          try {
            SigningIdentityRecovery.writeFile(temporary, bytes);
            if (certificateFingerprint(temporary) !== wanted) continue;
            if (!keyMatchesCertificate(current.privateKeyPath, temporary)) return undefined;
            fileIo.renameSync(temporary, target);
          } finally {
            if (fileIo.accessSync(temporary)) fileIo.unlinkSync(temporary);
          }
        }
        if (!keyMatchesCertificate(current.privateKeyPath, target)) return undefined;
        const matched = new LocalSigningIdentity();
        matched.accountId = account.userId;
        matched.certId = id;
        matched.privateKeyPath = current.privateKeyPath;
        matched.certificatePath = target;
        matched.certName = String(row['certName'] ?? '');
        matched.certExpiry = expiry;
        return matched;
      } catch (_) {
        incomplete = true;
      }
    }
    if (incomplete) throw new Error(I18n.t('部分证书暂时无法核实，已暂停更新以保护应用数据'));
    return undefined;
  }

  /** 恢复某个任务选定的本机证书，防止全局证书切换后任务用错材料。 */
  static async forJob(context: common.UIAbilityContext, account: DeveloperAccount,
    certId: string): Promise<LocalSigningIdentity | undefined> {
    const current = await SigningIdentityRecovery.load(context, account);
    if (!current) return undefined;
    if (certId.length === 0) return current;
    if (!/^\d{1,64}$/.test(certId)) return undefined;
    const index = await preferences.getPreferences(context, INDEX_NAME);
    const deletion = await index.get('deleting-cert', '') as string;
    if (await index.get('rotation:' + SigningIdentityRecovery.scope(account), '') === certId ||
      deletion === 'pending:' + account.userId + ':' + certId ||
      deletion === 'deleted:' + account.userId + ':' + certId) return undefined;
    const path = SigningIdentityRecovery.materialDir(context) + '/cert-' + certId + '.cer';
    if (!fileIo.accessSync(path)) return certId === current.certId ? current : undefined;
    if (!keyMatchesCertificate(current.privateKeyPath, path)) return undefined;
    const matched = new LocalSigningIdentity();
    matched.accountId = account.userId;
    matched.certId = certId;
    matched.privateKeyPath = current.privateKeyPath;
    matched.certificatePath = path;
    return matched;
  }

  static async pinForJob(context: common.UIAbilityContext,
    identity: LocalSigningIdentity): Promise<LocalSigningIdentity> {
    if (!/^\d{1,64}$/.test(identity.certId)) throw new Error(I18n.t('签名证书编号无效'));
    const path = SigningIdentityRecovery.materialDir(context) + '/cert-' + identity.certId + '.cer';
    if (identity.certificatePath !== path) {
      const temporary = path + '.' + Date.now() + '-' +
        Math.floor(Math.random() * 1000000) + '.part';
      try {
        await fileIo.copyFile(identity.certificatePath, temporary);
        if (!keyMatchesCertificate(identity.privateKeyPath, temporary)) {
          throw new Error(I18n.t('签名证书与私钥不配对'));
        }
        fileIo.renameSync(temporary, path);
      } finally {
        if (fileIo.accessSync(temporary)) fileIo.unlinkSync(temporary);
      }
    }
    const pinned = new LocalSigningIdentity();
    pinned.accountId = identity.accountId;
    pinned.certId = identity.certId;
    pinned.privateKeyPath = identity.privateKeyPath;
    pinned.certificatePath = path;
    pinned.certName = identity.certName;
    pinned.certExpiry = identity.certExpiry;
    return pinned;
  }

  /**
   * 把当前身份切换到账号下的另一张调试证书。
   *
   * 本机的私钥只有一把，所以能不能用取决于「这张证书是否与本机私钥配对」：
   * 配对成功就把证书换掉并落盘；不配对直接报错，不会静默改坏身份。
   */
  static async activate(context: common.UIAbilityContext, account: DeveloperAccount,
    certId: string): Promise<LocalSigningIdentity> {
    const current = await SigningIdentityRecovery.load(context, account, true);
    if (current === undefined) {
      throw new Error(I18n.t('本机还没有可用的私钥，请先完成一次签名身份核对'));
    }
    const agc = new AgcClient(account);
    const cert = (await agc.certificates()).find((item: Record<string, Object>) =>
      String(item['id'] ?? '') === certId && Number(item['certType'] ?? 0) === 1);
    if (cert === undefined) throw new Error(I18n.t('该证书不在当前账号下，或不是调试证书'));
    const expiry = SigningIdentityRecovery.expirySeconds(cert['expireTime']);
    if (expiry > 0 && expiry <= Date.now() / 1000) throw new Error(I18n.t('该证书已过期'));
    // 材料仅保留在本机；切换前核对私钥与新证书。
    const objectId = String(cert['certObjectId'] ?? '');
    if (objectId.length === 0) throw new Error(I18n.t('AGC 未提供该证书的下载位置'));
    const bytes = await agc.download(await agc.certificateUrl(objectId));
    return SigningIdentityRecovery.switchTo(context, account, current, certId, bytes,
      String(cert['certName'] ?? ''), SigningIdentityRecovery.expirySeconds(cert['expireTime']));
  }

  /**
   * 把本机在用的证书原子地换成 `candidate`。
   *
   * 先落到临时文件并确认与私钥配对，通过后才改名覆盖正式证书 —— 中途任何
   * 失败都不会让本机留下一个「证书与私钥不配对」的坏身份。
   */
  private static async switchTo(context: common.UIAbilityContext, account: DeveloperAccount,
    current: LocalSigningIdentity, certId: string, certificate: ArrayBuffer,
    certName: string, certExpiry: number): Promise<LocalSigningIdentity> {
    const dir = SigningIdentityRecovery.materialDir(context);
    const certTmp = dir + '/identity.cer.switch';
    try {
      SigningIdentityRecovery.writeFile(certTmp, certificate);
      if (!keyMatchesCertificate(current.privateKeyPath, certTmp)) {
        throw new Error(I18n.t('该证书与本机私钥不配对，无法使用'));
      }
      const identity = new LocalSigningIdentity();
      identity.teamId = account.teamId;
      identity.accountId = account.userId;
      identity.certId = certId;
      identity.privateKeyPath = current.privateKeyPath;
      identity.certificatePath = current.certificatePath;
      identity.certName = /^[A-Za-z0-9._-]{1,64}$/.test(certName) ? certName : '';
      identity.certExpiry = certExpiry > 0 ? certExpiry : 0;
      SigningIdentityRecovery.writeFile(dir + '/cert-' + certId + '.cer', certificate);
      fileIo.renameSync(certTmp, identity.certificatePath);
      const store = await preferences.getPreferences(context, INDEX_NAME);
      await store.put('identity', JSON.stringify(identity));
      await store.flush();
      SigningIdentityRecovery.notifyChanged();
      return identity;
    } finally {
      try {
        if (fileIo.accessSync(certTmp)) fileIo.unlinkSync(certTmp);
      } catch (_) {
        // 临时文件清理失败不影响主流程
      }
    }
  }

  /** 查找与保留的私钥配对、未过期的替代证书；查询失败时不猜测替代身份。 */
  static async findReplacement(context: common.UIAbilityContext, account: DeveloperAccount,
    excludeCertId: string): Promise<LocalSigningIdentity | undefined> {
    const privateKeyPath = SigningIdentityRecovery.materialDir(context) + '/identity.pem';
    if (!fileIo.accessSync(privateKeyPath)) return undefined;
    const agc = new AgcClient(account);
    const rows = await agc.certificates();
    const now = Math.floor(Date.now() / 1000);
    const dir = SigningIdentityRecovery.materialDir(context);
    for (const row of rows) {
      if (Number(row['certType'] ?? 0) !== 1) continue;
      const id = String(row['id'] ?? '');
      if (id.length === 0 || id === excludeCertId) continue;
      const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
      if (expiry > 0 && expiry <= now) continue;
      const objectId = String(row['certObjectId'] ?? '');
      if (objectId.length === 0) continue;
      try {
        const bytes = await agc.download(await agc.certificateUrl(objectId));
        if (!SigningIdentityRecovery.pairsWithKey(privateKeyPath, bytes, dir)) continue;
        const replacement = new LocalSigningIdentity();
        replacement.accountId = account.userId;
        replacement.certId = id;
        replacement.privateKeyPath = privateKeyPath;
        replacement.certificatePath = dir + '/identity.cer';
        replacement.certName = String(row['certName'] ?? '');
        replacement.certExpiry = expiry;
        return replacement;
      } catch (_) {
        // 单张下载失败继续看下一张
      }
    }
    return undefined;
  }

  static async protectsShared(context: common.UIAbilityContext, account: DeveloperAccount,
    row: Record<string, Object>, current?: LocalSigningIdentity): Promise<boolean> {
    if (!current || current.certId === String(row['id'])) return true;
    const bytes = await SigningIdentityRecovery.downloadNewCertificate(new AgcClient(account), row);
    return SigningIdentityRecovery.pairsWithKey(current.privateKeyPath, bytes, SigningIdentityRecovery.materialDir(context));
  }

  /** 删除前核对可用的替代证书。 */
  static async prepareCertificateDeletion(context: common.UIAbilityContext,
    account: DeveloperAccount, certId: string): Promise<LocalSigningIdentity | undefined> {
    let current = await SigningIdentityRecovery.load(context, account, true);
    if (current !== undefined && current.certId === certId) {
      const replacement = await SigningIdentityRecovery.findReplacement(context, account, certId);
      if (replacement !== undefined) {
        current = await SigningIdentityRecovery.activate(context, account, replacement.certId);
      }
    }
    return current;
  }

  /** AGC 删除前落盘墓碑；只标记正在使用的证书，不影响删除无关证书。 */
  static async beginCertificateDeletion(context: common.UIAbilityContext,
    account: DeveloperAccount, certId: string): Promise<void> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const raw = await store.get('identity', '') as string;
    if (raw.length === 0) return;
    let row: Record<string, Object>;
    try { row = JSON.parse(raw) as Record<string, Object>; }
    catch (_) { return; }
    if (row === null || typeof row !== 'object') return;
    if (String(row['accountId'] ?? '') !== account.userId ||
      String(row['certId'] ?? '') !== certId) return;
    await store.put('deleting-cert', 'pending:' + account.userId + ':' + certId);
    await store.flush();
    SigningIdentityRecovery.deletingCert = account.userId + ':' + certId;
  }

  /** AGC 明确拒绝删除时撤销墓碑，本机原证书仍可使用。 */
  static async cancelCertificateDeletion(context: common.UIAbilityContext,
    account: DeveloperAccount, certId: string): Promise<void> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    if (await store.get('deleting-cert', '') !==
      'pending:' + account.userId + ':' + certId) return;
    await store.put('deleting-cert', '');
    await store.flush();
    SigningIdentityRecovery.deletingCert = '';
  }

  /** AGC 删除成功后忘记旧证书；私钥留给下一次申请复用。 */
  static async finishCertificateDeletion(context: common.UIAbilityContext,
    account: DeveloperAccount, certId: string): Promise<void> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const raw = await store.get('identity', '') as string;
    SigningIdentityRecovery.deletingCert = '';
    await store.put('deleting-cert', 'deleted:' + account.userId + ':' + certId);
    await store.flush();
    if (/^\d{1,64}$/.test(certId)) {
      const pinned = SigningIdentityRecovery.materialDir(context) + '/cert-' + certId + '.cer';
      try { if (fileIo.accessSync(pinned)) fileIo.unlinkSync(pinned); } catch (_) {}
    }
    if (raw.length === 0) return;
    let row: Record<string, Object>;
    try { row = JSON.parse(raw) as Record<string, Object>; }
    catch (_) { return; }
    if (row === null || typeof row !== 'object') return;
    if (String(row['accountId'] ?? '') === account.userId &&
      String(row['certId'] ?? '') === certId) await store.put('identity', '');
    await store.flush();
    if (String(row['accountId'] ?? '') !== account.userId ||
      String(row['certId'] ?? '') !== certId) return;
    SigningIdentityRecovery.notifyChanged();
    const certificatePath = SigningIdentityRecovery.materialDir(context) + '/identity.cer';
    try {
      if (fileIo.accessSync(certificatePath)) fileIo.unlinkSync(certificatePath);
    } catch (_) {
      // 偏好设置与墓碑已经使旧证书不可用；清理文件失败不影响私钥。
    }
  }

  /** 本机配对身份向 AGC 刷新；始终保留原私钥。 */
  static async reset(context: common.UIAbilityContext,
    account: DeveloperAccount): Promise<void> {
    const options = new EnrollmentOptions();
    options.refreshCertificate = true;
    await SigningIdentityRecovery.enroll(context, account, options);
  }

  private static scope(account: DeveloperAccount): string {
    return JSON.stringify([account.site, account.userId, account.teamId]);
  }

  static async retired(context: common.UIAbilityContext, account: DeveloperAccount): Promise<string[]> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    return JSON.parse(await store.get('retired:' + SigningIdentityRecovery.scope(account), '[]') as string) as string[];
  }

  // Creation receipts are recorded only after a successful add and key match.
  // A name, a restored identity or a matching private key alone never proves ownership.
  private static async owned(context: common.UIAbilityContext, scope: string): Promise<Record<string, string>> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    return JSON.parse(await store.get('created:' + scope, '{}') as string) as Record<string, string>;
  }

  // Retain the previous leaf across process death. A successful installation
  // replaces the receipt fingerprint and automatically leaves this queue.
  static async rotatedLeaves(context: common.UIAbilityContext, account: DeveloperAccount): Promise<string[]> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const scope = SigningIdentityRecovery.scope(account);
    const leaves = JSON.parse(await store.get('rotated:' + scope, '[]') as string) as string[];
    const journal = await store.get('rotation:' + scope, '') as string;
    if (journal) {
      const old = (await IdentityRole.claims(store, scope))[journal.replace(/^released:/, '')];
      if (old && !leaves.includes(old)) leaves.push(old);
    }
    return leaves;
  }

  static async role(context: common.UIAbilityContext, account: DeveloperAccount): Promise<string> {
    const scope = SigningIdentityRecovery.scope(account);
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const identity = await SigningIdentityRecovery.load(context, account, true);
    return IdentityRole.describe(store, scope, identity?.certId ?? '',
      identity ? certificateFingerprint(identity.certificatePath) : '');
  }

  static async shared(context: common.UIAbilityContext, account: DeveloperAccount): Promise<boolean> {
    const store = await preferences.getPreferences(context, INDEX_NAME);
    return IdentityRole.shared(store, SigningIdentityRecovery.scope(account));
  }

  static async rotationCertificates(context: common.UIAbilityContext,
    account: DeveloperAccount): Promise<RotationCertificate[]> {
    const current = await SigningIdentityRecovery.load(context, account, true);
    if (!current) throw new Error('请先恢复签名身份');
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const scope = SigningIdentityRecovery.scope(account);
    if (await IdentityRole.shared(store, scope) || await store.get('remote-bound:' + scope, '') ||
      await store.get('remote-pending:' + scope, '') || await store.get('coord:' + scope, '') ||
      await IdentityRole.needsRegistration(store, scope)) {
      throw new Error('请通过主设备管理核对身份');
    }
    const agc = new AgcClient(account);
    const rows = await agc.certificates();
    const results: RotationCertificate[] = [];
    const probe = SigningIdentityRecovery.materialDir(context) + '/selection.cer.part';
    try {
      for (const row of rows.filter(item => Number(item['certType']) === 1)) {
        if (!/^\d{1,64}$/.test(String(row['id']))) continue;
        const bytes = await SigningIdentityRecovery.downloadNewCertificate(agc, row);
        SigningIdentityRecovery.writeFile(probe, bytes);
        if (!keyMatchesCertificate(current.privateKeyPath, probe)) continue;
        const item = new RotationCertificate();
        item.id = String(row['id']);
        item.name = String(row['certName'] ?? '').trim() || '调试证书 ' + item.id.slice(-6);
        item.expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
        item.fingerprint = certificateFingerprint(probe);
        results.push(item);
      }
    } finally { if (fileIo.accessSync(probe)) fileIo.unlinkSync(probe); }
    if (!results.length) throw new Error('未找到与本机身份匹配的调试证书');
    return results;
  }

  // Called under the same exclusive lock as identity transfer and certificate renewal.
  static async bindRotation(context: common.UIAbilityContext, account: DeveloperAccount,
    selected: RotationCertificate): Promise<void> {
    if (!SigningIdentityRecovery.transferring) throw new Error('请通过主设备管理选择证书');
    const matches = await SigningIdentityRecovery.rotationCertificates(context, account);
    const candidate = matches.find(item => item.id === selected.id && item.fingerprint === selected.fingerprint);
    if (!candidate) throw new Error('证书信息已变化，请重新选择');
    const current = await SigningIdentityRecovery.load(context, account, true);
    if (!current) throw new Error('请先恢复签名身份');
    const agc = new AgcClient(account);
    const rows = await agc.certificates();
    const targets = rows.filter(row => String(row['id']) === candidate.id && Number(row['certType']) === 1);
    if (targets.length !== 1) throw new Error('证书信息已变化，请重新选择');
    const bytes = await SigningIdentityRecovery.downloadNewCertificate(agc, targets[0]);
    const probe = SigningIdentityRecovery.materialDir(context) + '/binding.cer.part';
    try {
      SigningIdentityRecovery.writeFile(probe, bytes);
      if (!keyMatchesCertificate(current.privateKeyPath, probe) || certificateFingerprint(probe) !== candidate.fingerprint) {
        throw new Error('证书信息已变化，请重新选择');
      }
    } finally { if (fileIo.accessSync(probe)) fileIo.unlinkSync(probe); }
    const identity = await SigningIdentityRecovery.switchTo(context, account, current, candidate.id, bytes,
      candidate.name, SigningIdentityRecovery.expirySeconds(targets[0]['expireTime']));
    if (certificateFingerprint(identity.certificatePath) !== candidate.fingerprint) throw new Error('证书信息已变化，请重新选择');
    const store = await preferences.getPreferences(context, INDEX_NAME);
    await IdentityRole.grant(store, SigningIdentityRecovery.scope(account), identity.certId, candidate.fingerprint, 'selection');
    SigningIdentityRecovery.notifyChanged();
  }

  // The binding is the current local certificate plus a creation receipt.
  // Never substitute a retired, older or similarly named certificate.
  private static async releaseBound(context: common.UIAbilityContext, account: DeveloperAccount,
    agc: AgcClient, scope: string, inventory: string, guard: RotationGuard,
    current: LocalSigningIdentity): Promise<void> {
    const index = await preferences.getPreferences(context, INDEX_NAME);
    const journal = 'rotation:' + scope;
    const id = current.certId;
    const fp = (await IdentityRole.claims(index, scope))[id];
    if (!account.userId || !account.teamId || scope !== SigningIdentityRecovery.scope(account) ||
      await index.get(journal, '') || await index.get('shared:' + scope, false) ||
      !/^[A-F0-9]{64}$/.test(fp ?? '') || certificateFingerprint(current.certificatePath) !== fp) {
      throw new Error('请在主设备上更新调试证书');
    }
    const rows = await agc.certificates();
    const candidates = rows.filter((row: Record<string, Object>) => String(row['id']) === id);
    const candidate = candidates[0];
    if (debugInventory(rows) !== inventory || candidates.length !== 1 || Number(candidate['certType']) !== 1 ||
      SigningIdentityRecovery.expirySeconds(candidate['expireTime']) !== current.certExpiry ||
      !current.certExpiry || !candidate['certObjectId']) throw new Error('证书信息已变化，请重新核对');
    const archive = SigningIdentityRecovery.materialDir(context) + '/previous-' + id + '.cer';
    const probe = SigningIdentityRecovery.materialDir(context) + '/rotation.cer.part';
    try {
      const bytes = await SigningIdentityRecovery.downloadNewCertificate(agc, candidate);
      SigningIdentityRecovery.writeFile(probe, bytes);
      if (!keyMatchesCertificate(current.privateKeyPath, probe) || certificateFingerprint(probe) !== fp) {
        throw new Error('证书身份不一致，已暂停换证');
      }
      SigningIdentityRecovery.writeFile(archive, bytes);
    } finally { if (fileIo.accessSync(probe)) fileIo.unlinkSync(probe); }
    if (!await guard(id, fp) || scope !== SigningIdentityRecovery.scope(account) ||
      (await SigningIdentityRecovery.load(context, account, true))?.certId !== id ||
      await index.get('deleting-cert', '') === 'pending:' + account.userId + ':' + id) {
      throw new Error('请先核对关联应用和待处理任务');
    }
    await IdentityAuthority.reserve(index, scope, 'delete:' + id);
    await index.put(journal, id);
    await index.flush();
    await SigningIdentityRecovery.beginCertificateDeletion(context, account, id);
    try { await agc.deleteCertificates([id]); }
    catch (error) {
      const kind = (error as ClassifiedFailure).failureKind;
      if (kind === FailureKind.ACCOUNT || kind === FailureKind.INTERNAL) {
        await SigningIdentityRecovery.cancelCertificateDeletion(context, account, id);
        await index.delete(journal);
        await index.flush();
        throw error as Error;
      }
    }
    const after = await agc.certificates();
    if (scope !== SigningIdentityRecovery.scope(account) ||
      debugInventory(after) !== debugInventory(rows.filter(row => String(row['id']) !== id))) {
      throw new Error('换证结果待核对，请稍后重试');
    }
    await SigningIdentityRecovery.finishCertificateDeletion(context, account, id);
    await index.put(journal, 'released:' + id);
    await index.flush();
  }

  private static quotaKey(account: DeveloperAccount): string {
    return 'quota:' + JSON.stringify([account.userId, account.teamId]);
  }

  static async unchangedLimit(context: common.UIAbilityContext, account: DeveloperAccount): Promise<boolean> {
    const index = await preferences.getPreferences(context, INDEX_NAME);
    const key = SigningIdentityRecovery.quotaKey(account);
    const previous = await index.get(key, '') as string;
    if (!previous) return false;
    const inventory = debugInventory(await new AgcClient(account).certificates());
    if (previous === 'unknown') {
      await index.put(key, inventory);
      await index.flush();
      return true;
    }
    if (previous !== inventory) return false;
    const scope = SigningIdentityRecovery.scope(account);
    const attempted = await index.get('attempt:' + scope, '') as string;
    return attempted === inventory || !!await index.get('rotation:' + scope, '') ||
      !Object.keys(await SigningIdentityRecovery.owned(context, scope)).length;
  }

  static async retryCertificate(context: common.UIAbilityContext, account: DeveloperAccount): Promise<void> {
    const index = await preferences.getPreferences(context, INDEX_NAME);
    await index.delete(SigningIdentityRecovery.quotaKey(account));
    await index.delete('attempt:' + SigningIdentityRecovery.scope(account));
    await index.flush();
  }

  /** Older releases did not persist the rejected inventory. Capture it on the first check. */
  static async rememberLimit(context: common.UIAbilityContext, account: DeveloperAccount): Promise<void> {
    const index = await preferences.getPreferences(context, INDEX_NAME);
    const key = SigningIdentityRecovery.quotaKey(account);
    if (!await index.has(key)) {
      await index.put(key, 'unknown');
      await index.flush();
    }
  }

  /** Restore locally paired material before issuing a certificate with the same key. */
  static async enroll(context: common.UIAbilityContext, account: DeveloperAccount,
    options: EnrollmentOptions = new EnrollmentOptions()): Promise<EnrollmentResult> {
    if (SigningIdentityRecovery.syncCommit) await SigningIdentityRecovery.syncCommit.catch(() => {});
    if (SigningIdentityRecovery.transferring) throw new Error('正在迁移签名身份');
    const scope = JSON.stringify([context.filesDir, account.userId, account.teamId,
      account.site, options.checkOnly, options.renewBeforeSeconds, options.refreshCertificate, options.rejectedCertId, !!options.guard]);
    const pending = SigningIdentityRecovery.enrollment;
    if (pending !== undefined) {
      if (SigningIdentityRecovery.enrollmentScope === scope) return await pending;
      // 自动续期与安装的策略可能不同，先等材料写完，再按各自策略核验。
      try { await pending; } catch (_) {}
      return SigningIdentityRecovery.enroll(context, account, options);
    }
    const preparing = SigningIdentityRecovery.enrollLocked(context, account, options).then(async result => {
      if (result.outcome === EnrollmentOutcome.CREATED) {
        const store = await preferences.getPreferences(context, INDEX_NAME);
        if (await store.get('dav:' + SigningIdentityRecovery.scope(account), '')) {
          await IdentitySyncService.afterRotation(context, account);
        }
      }
      return result;
    });
    SigningIdentityRecovery.enrollment = preparing;
    SigningIdentityRecovery.enrollmentScope = scope;
    try {
      return await preparing;
    } finally {
      SigningIdentityRecovery.enrollment = undefined;
      SigningIdentityRecovery.enrollmentScope = '';
    }
  }

  /** 用户点击安装即准备签名身份；复用优先，确实没有才申请，不要求额外确认槽位。 */
  static async ensureForInstall(context: common.UIAbilityContext,
    account: DeveloperAccount): Promise<LocalSigningIdentity> {
    const options = new EnrollmentOptions();
    const startedAt = Date.now();
    try {
      return (await SigningIdentityRecovery.enroll(context, account, options)).identity;
    } finally {
      console.info('SigningIdentity prepare: elapsedMs=' + (Date.now() - startedAt));
    }
  }

  /** A renewal rotates only when the existing certificate cannot outlive the previous authorization. */
  static async ensureForRenewal(context: common.UIAbilityContext, account: DeveloperAccount,
    minimumExpiry: number, guard?: RotationGuard): Promise<LocalSigningIdentity> {
    const options = new EnrollmentOptions();
    options.refreshCertificate = true;
    options.renewBeforeSeconds = minimumExpiry;
    options.guard = guard;
    return (await SigningIdentityRecovery.enroll(context, account, options)).identity;
  }

  static async recoverRejectedCertificate(context: common.UIAbilityContext,
    account: DeveloperAccount, certId: string, minimumExpiry: number = 0, guard?: RotationGuard): Promise<LocalSigningIdentity> {
    if (!/^\d{1,64}$/.test(certId)) throw new Error(I18n.t('签名证书编号无效'));
    const options = new EnrollmentOptions();
    options.refreshCertificate = true;
    options.rejectedCertId = certId;
    options.renewBeforeSeconds = minimumExpiry;
    options.guard = guard;
    return (await SigningIdentityRecovery.enroll(context, account, options)).identity;
  }

  private static async enrollLocked(context: common.UIAbilityContext,
    account: DeveloperAccount, options: EnrollmentOptions): Promise<EnrollmentResult> {
    // 「确认没有身份」和「暂时核实不了」必须分开：后者接着往下走就会申请新证书，
    // 白占一个团队共享的槽位。所以这里把核实失败直接抛给用户重试。
    const scope = SigningIdentityRecovery.scope(account);
    const index = await preferences.getPreferences(context, INDEX_NAME);
    if (await index.get('import-target', '')) await SigningIdentityRecovery.finishImport(context, account);
    const shared = await SigningIdentityRecovery.shared(context, account);
    const stored = await index.get('identity', '') as string;
    if (!account.userId || !account.teamId) throw new Error('请先核对开发者账号及团队');
    if (stored) {
      const existing = JSON.parse(stored) as LocalSigningIdentity;
      if (existing.accountId !== account.userId || (existing.teamId && existing.teamId !== account.teamId)) {
        throw new Error('请切换回原签名账号和团队');
      }
    }
    const prior = await SigningIdentityRecovery.load(context, account, true);
    if (options.checkOnly && !prior) throw new Error('请先准备签名身份');
    const journal = 'rotation:' + scope;
    const pendingAdd = 'issuing:' + scope;
    const adding = await index.get(pendingAdd, '') as string;
    const rotating = await index.get(journal, '') as string;
    let reusable: LocalSigningIdentity | undefined;
    try {
      reusable = await SigningIdentityRecovery.restore(context, account, options.refreshCertificate || shared || options.renewBeforeSeconds > 0);
    } catch (error) {
      // 网络/登录分类需保留，才能进入原有等待与自动重试流程。
      if ((error as ClassifiedFailure).failureKind !== undefined) throw error as Error;
      throw new Error(I18n.t('暂时无法核实本机签名身份（') + String(error) +
        I18n.t('）。为避免重复占用调试证书槽位，本次不申请新证书，请稍后重试。'));
    }
    if (options.rejectedCertId && reusable?.certId === options.rejectedCertId) {
      throw new ServiceFailure(FailureKind.TRANSIENT,
        I18n.t('AGC 证书列表与签发状态尚未同步，已保留签名材料，稍后自动重试'));
    }
    if (scope !== SigningIdentityRecovery.scope(account)) throw new Error('签名账号已变化');
    if (reusable && options.renewBeforeSeconds > 0 && reusable.certExpiry <= 0) {
      throw new ServiceFailure(FailureKind.TRANSIENT, '暂时无法核实签名证书有效期');
    }
    if (shared && reusable && options.renewBeforeSeconds > 0 && reusable.certExpiry <= options.renewBeforeSeconds) {
      throw new Error('等待主设备换证');
    }
    if (reusable && !adding && !rotating && (options.renewBeforeSeconds <= 0 ||
      reusable.certExpiry > options.renewBeforeSeconds)) {
      const result = new EnrollmentResult();
      result.outcome = EnrollmentOutcome.RESTORED;
      result.identity = reusable;
      return result;
    }

    const dir = SigningIdentityRecovery.materialDir(context);
    const privateKeyPath = dir + '/identity.pem';

    const agc = new AgcClient(account);
    const rows = await agc.certificates();
    const owned = await IdentityRole.claims(index, scope);
    const managed = rows.filter(row => Number(row['certType']) === 1 &&
      (owned[String(row['id'])] || /^(qingqi-debug|hdi-main)(-|$)/i.test(String(row['certName'] ?? ''))));
    if (!fileIo.accessSync(privateKeyPath) && (stored || shared || managed.length || adding || rotating)) {
      throw new Error('请从主设备导入加密签名身份');
    }

    // 私钥在、但没有可用证书：只有当它确实是一把可解析的 EC 私钥时才继续用，
    // 否则重新生成，避免拿一把坏密钥去申请证书白占一个槽位。
    let generated: DeviceKeyMaterial | undefined = undefined;
    if (fileIo.accessSync(privateKeyPath) &&
      !await SigningIdentityRecovery.readablePrivateKey(privateKeyPath)) {
      throw new Error(I18n.t('本机私钥暂无法解析，已保留原文件，本次不申请新证书'));
    }
    if (!fileIo.accessSync(privateKeyPath)) {
      generated = await DeviceIdentity.generate();
      // 私钥只对应用本身可读，避免同机其他进程或备份顺走。
      SigningIdentityRecovery.writeFile(privateKeyPath, generated.privateKeyPem);
    }

    if (options.rejectedCertId && rows.some((row: Record<string, Object>) =>
      String(row['id'] ?? '') === options.rejectedCertId)) {
      throw new ServiceFailure(FailureKind.TRANSIENT,
        I18n.t('AGC 证书列表与签发状态尚未同步，已保留签名材料，稍后自动重试'));
    }
    const valid = SigningIdentityRecovery.validDebugCerts(rows);
    const retired = await SigningIdentityRecovery.retired(context, account);
    if (scope !== SigningIdentityRecovery.scope(account)) throw new Error('签名账号已变化');
    if (rotating && (shared || !/^(released:)?\d{1,64}$/.test(rotating) ||
      !owned[rotating.replace(/^released:/, '')] || (prior && prior.certId !== rotating.replace(/^released:/, '')))) {
      throw new Error('旧换证任务与当前身份不一致，请核对调试证书');
    }
    if (rotating && !rotating.startsWith('released:')) {
      if (rows.some((row: Record<string, Object>) => String(row['id']) === rotating)) {
        throw new ServiceFailure(FailureKind.TRANSIENT, '换证结果待核对，请稍后重试');
      }
      await SigningIdentityRecovery.finishCertificateDeletion(context, account, rotating);
      await index.put(journal, 'released:' + rotating);
      await index.flush();
    }
    let deletion = await index.get('deleting-cert', '') as string;
    const pendingPrefix = 'pending:' + account.userId + ':';
    if (deletion.startsWith(pendingPrefix)) {
      const pendingId = deletion.substring(pendingPrefix.length);
      if (rows.some((row: Record<string, Object>) => String(row['id'] ?? '') === pendingId)) {
        throw new Error('上次证书轮换尚未确认');
      }
      await SigningIdentityRecovery.finishCertificateDeletion(context, account, pendingId);
      deletion = 'deleted:' + account.userId + ':' + pendingId;
    }

    // 先看有没有现成证书能配上这把私钥 —— 配得上就不需要新槽位。
    //
    // 关键：**只有「每一张都确实下载并比对过」才能断定配不上。** 某张证书
    // 因为网络/服务抖动没下下来时，结论是未知，不是没有；此时继续申请新证书
    // 就会在本来能复用的情况下多占一个槽位。所以记下失败次数，最后据此收口。
    const sharedCert = await index.get('shared-cert:' + scope, '') as string;
    let undownloaded = 0;
    let match: Record<string, Object> | undefined;
    let material: ArrayBuffer | undefined;
    const bound = prior && rows.some(row => String(row['id']) === prior.certId) ? prior : undefined;
    if (!prior && stored && !rotating && !adding && !shared && !deletion) {
      throw new Error('本机签名材料不完整，请导入备份');
    }
    const confirmedId = adding.startsWith('id:') ? adding.slice(3) : '';
    const replacing = !!bound && options.renewBeforeSeconds > 0 && bound.certExpiry <= options.renewBeforeSeconds;

    for (const row of valid) {
      if ((replacing && !shared) || (rotating && !adding)) break;
      if (adding.startsWith('request:') && String(row['certName'] ?? '') !== adding.slice(8)) continue;
      if (confirmedId && String(row['id']) !== confirmedId) continue;
      const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
      if ((adding || shared) && !expiry) { undownloaded++; continue; }
      if (options.renewBeforeSeconds > 0 && expiry <= options.renewBeforeSeconds) continue;
      const id = String(row['id'] ?? '');
      if (retired.includes(id) || deletion === 'pending:' + account.userId + ':' + id ||
        deletion === 'deleted:' + account.userId + ':' + id) continue;
      const objectId = String(row['certObjectId'] ?? '');
      if (objectId.length === 0) { undownloaded++; continue; }
      const downloaded = await SigningIdentityRecovery.tryDownloadCertificate(agc, objectId);
      if (downloaded === undefined) {
        undownloaded++;
        continue;
      }
      if (!SigningIdentityRecovery.pairsWithKey(privateKeyPath, downloaded, dir)) continue;
      if (match) throw new Error('存在多个匹配的签名身份，请先核对调试证书');
      match = row;
      material = downloaded;
    }

    if (undownloaded > 0) {
      throw new Error(I18n.t('有 ') + undownloaded +
        ' 张账号证书暂时下载失败，无法确认本机私钥能否与它们配对。' +
        I18n.t('为避免重复占用调试证书槽位，本次不申请新证书，请稍后重试。'));
    }

    if (match && material) {
      if (scope !== SigningIdentityRecovery.scope(account) || !/^\d{1,64}$/.test(String(match['id']))) {
        throw new Error('无法核实签名身份');
      }
      const id = String(match['id']);
      const outcome = confirmedId === id && !shared ? EnrollmentOutcome.CREATED : EnrollmentOutcome.RESTORED;
      // Recovered material alone never establishes a shared-device role or management grant.
      if ((shared && sharedCert !== id) || (prior && prior.certId !== id && !adding && !rotating)) {
        await index.put('shared-cert:' + scope, id);
        await index.put('generation:' + scope, Number(await index.get('generation:' + scope, 0)) + 1);
      }
      const result = await SigningIdentityRecovery.persist(context, account, id, material,
        String(match['certName'] ?? ''), SigningIdentityRecovery.expirySeconds(match['expireTime']), outcome);
      await index.delete(pendingAdd);
      await index.delete(journal);
      await index.flush();
      return result;
    }
    if (adding) throw new Error('上次申请结果待核对，已暂停重复申请');
    if (shared || options.checkOnly) throw new Error('等待主设备换证');
    if (prior && !bound && !rotating &&
      owned[prior.certId] !== certificateFingerprint(prior.certificatePath)) {
      throw new Error('原证书已变化，请从主设备导入签名身份');
    }
    if (bound && !replacing) throw new Error('当前签名身份待核对，已暂停申请');
    const conflicts = managed.filter(row => !retired.includes(String(row['id'])) &&
      !owned[String(row['id'])] && String(row['id']) !== bound?.certId);
    if (conflicts.length || (!replacing && !rotating && managed.some(row => !retired.includes(String(row['id']))))) {
      throw new Error('账号已有安装器证书，请导入加密签名身份或核对原证书');
    }
    const inventory = debugInventory(rows);
    const quotaKey = SigningIdentityRecovery.quotaKey(account);
    const blocked = await index.get(quotaKey, '') as string;
    if (!replacing && (blocked === inventory || blocked === 'unknown')) {
      if (blocked === 'unknown') {
        await index.put(quotaKey, inventory);
        await index.flush();
      }
      throw new ServiceFailure(FailureKind.CERTIFICATE_LIMIT, CERTIFICATE_FULL);
    }
    const keyPem = fileIo.readTextSync(privateKeyPath);
    const csrPem = generated !== undefined ? generated.csrPem :
      await SigningIdentityRecovery.csrForExistingKey(keyPem);
    if (bound && replacing) {
      if (!options.guard) throw new Error('请等待自动续签核对关联应用');
      await SigningIdentityRecovery.releaseBound(context, account, agc, scope, inventory, options.guard, bound);
    }
    // Use a stable name for competing first-time requests; ownership still requires a receipt.
    // The previous ID gives each subsequent generation a stable distinct name.
    const previous = String(await index.get(journal, '')).replace(/^released:/, '');
    const certName = 'hdi-main-' + (previous || prior?.certId || 'initial');
    const before = (await agc.certificates()).slice();
    if (scope !== SigningIdentityRecovery.scope(account) ||
      debugInventory(before) !== debugInventory(rows.filter(row => !replacing || String(row['id']) !== bound?.certId))) {
      throw new Error('云端证书已变化，请重新核对');
    }
    await IdentityAuthority.reserve(index, scope, 'create:' + certName);
    await index.put(pendingAdd, 'request:' + certName);
    await index.flush();
    let created: Record<string, Object>;
    try {
      created = await agc.createCertificate(csrPem, certName);
    } catch (error) {
      const kind = (error as ClassifiedFailure).failureKind;
      if (kind === FailureKind.CERTIFICATE_LIMIT || kind === FailureKind.ACCOUNT || kind === FailureKind.INTERNAL) {
        await index.delete(pendingAdd);
        if (kind === FailureKind.CERTIFICATE_LIMIT) await index.put(quotaKey, debugInventory(before));
        await index.flush();
      }
      throw error as Error;
    }
    const createdId = String(created['id'] ?? '');
    if (!/^\d{1,64}$/.test(createdId) || before.some(row => String(row['id']) === createdId) ||
      scope !== SigningIdentityRecovery.scope(account)) throw new Error('无法核实新证书身份');
    await index.put(pendingAdd, 'id:' + createdId);
    await index.flush();
    const createdBytes = await SigningIdentityRecovery.downloadNewCertificate(agc, created);
    if (!SigningIdentityRecovery.pairsWithKey(privateKeyPath, createdBytes, dir)) {
      // 新证书已经占了槽位但配不上：明确告诉用户删哪一张，不静默留下垃圾。
      throw new Error(I18n.t('新建的证书与本机私钥不配对；请在证书管理中删除「') + certName + I18n.t('」后重试'));
    }
    if (!/^\d{1,64}$/.test(createdId) || scope !== SigningIdentityRecovery.scope(account)) throw new Error('无法核实新证书身份');
    let expiry = SigningIdentityRecovery.expirySeconds(created['expireTime']);
    if (!expiry) {
      const confirmed = (await agc.certificates()).find(row => String(row['id']) === createdId &&
        Number(row['certType']) === 1 && row['certObjectId'] === created['certObjectId']);
      expiry = SigningIdentityRecovery.expirySeconds(confirmed?.['expireTime']);
    }
    if (expiry <= Math.max(options.renewBeforeSeconds, Date.now() / 1000)) {
      throw new Error('新证书有效期不足，原签名材料已保留');
    }
    const result = await SigningIdentityRecovery.persist(context, account, createdId, createdBytes,
      String(created['certName'] ?? certName), expiry, EnrollmentOutcome.CREATED);
    await SigningIdentityRecovery.retryCertificate(context, account);
    return result;
  }

  /**
   * 同一时刻只准备一份材料；相同请求共享结果，其他策略等待后再核验。
   * 避免首次安装和手动申请同时生成私钥、重复占用证书槽位。
   */
  private static enrollment: Promise<EnrollmentResult> | undefined = undefined;
  private static enrollmentScope: string = '';

  /// 把 AGC 的 expireTime 统一成 epoch 秒；0 表示未提供。
  static expirySeconds(raw: Object | undefined): number {
    const value = Number(raw ?? 0);
    if (!Number.isFinite(value) || value <= 0) return 0;
    return value > 100000000000 ? Math.floor(value / 1000) : Math.floor(value);
  }

  /// 账号下仍在有效期内的调试证书（certType 1）。
  private static validDebugCerts(
    rows: Array<Record<string, Object>>): Array<Record<string, Object>> {
    const now = Math.floor(Date.now() / 1000);
    const out: Array<Record<string, Object>> = [];
    for (const row of rows) {
      if (Number(row['certType'] ?? 0) !== 1) continue;
      if (String(row['id'] ?? '').length === 0) continue;
      const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
      if (expiry > 0 && expiry <= now) continue;
      out.push(row);
    }
    return out;
  }

  /// 私钥是否可解析。坏文件不该拿去申请证书。
  private static async readablePrivateKey(path: string): Promise<boolean> {
    try {
      const pem = fileIo.readTextSync(path);
      return /^-----BEGIN PRIVATE KEY-----/.test(pem) && pem.length <= 4096;
    } catch (_) {
      return false;
    }
  }

  /**
   * 从已有私钥补建 CSR。
   *
   * 系统接口只接受密钥数据本身，所以这里把 PEM 交给 `DeviceIdentity`；
   * 私钥已经在沙箱里，不额外复制到别处。
   */
  private static async csrForExistingKey(privateKeyPem: string): Promise<string> {
    return DeviceIdentity.csrFor(privateKeyPem);
  }

  /**
   * 私钥与证书字节是否配对。
   *
   * `keyMatchesCertificate` 只收文件路径，所以证书先落一个临时文件；临时文件
   * 用完即删，正式证书由 `persist` 在校验通过后才改名就位。
   */
  private static pairsWithKey(privateKeyPath: string, certificate: ArrayBuffer,
    dir: string): boolean {
    const probe = dir + '/identity.cer.probe';
    try {
      SigningIdentityRecovery.writeFile(probe, certificate);
      return keyMatchesCertificate(privateKeyPath, probe);
    } finally {
      try {
        if (fileIo.accessSync(probe)) fileIo.unlinkSync(probe);
      } catch (_) {
        // 临时文件删不掉不影响判定结果
      }
    }
  }

  /// 下载某张 AGC 证书；失败返回 undefined（单张失败不该中断整体尝试）。
  private static async tryDownloadCertificate(agc: AgcClient,
    objectId: string): Promise<ArrayBuffer | undefined> {
    try {
      const url = await agc.certificateUrl(objectId);
      if (url.length === 0) return undefined;
      return await agc.download(url);
    } catch (_) {
      return undefined;
    }
  }

  /// 新建证书后必须立刻拿到字节；拿不到就报错，不能让槽位白占。
  private static async downloadNewCertificate(agc: AgcClient,
    row: Record<string, Object>): Promise<ArrayBuffer> {
    const objectId = String(row['certObjectId'] ?? '');
    if (objectId.length === 0) throw new Error(I18n.t('AGC 未提供新证书的下载位置'));
    const url = await agc.certificateUrl(objectId);
    if (url.length === 0) throw new Error(I18n.t('AGC 未返回新证书的下载地址'));
    return await agc.download(url);
  }

  /// 校验并落盘一份新身份，同时写入证书名与到期时间供界面展示。
  private static async persist(context: common.UIAbilityContext, account: DeveloperAccount,
    certId: string, certificate: ArrayBuffer, certName: string, certExpiry: number,
    outcome: EnrollmentOutcome): Promise<EnrollmentResult> {
    const dir = SigningIdentityRecovery.materialDir(context);
    const old = await SigningIdentityRecovery.load(context, account, true);
    const leaves = await SigningIdentityRecovery.rotatedLeaves(context, account);
    if (old && old.certId !== certId) {
      const fp = certificateFingerprint(old.certificatePath);
      if (!leaves.includes(fp)) leaves.push(fp);
    }
    const certTmp = dir + '/identity.cer.new';
    const identity = new LocalSigningIdentity();
    identity.teamId = account.teamId;
    identity.accountId = account.userId;
    identity.certId = certId;
    identity.privateKeyPath = dir + '/identity.pem';
    identity.certificatePath = dir + '/identity.cer';
    identity.certName = /^[A-Za-z0-9._-]{1,64}$/.test(certName) ? certName : '';
    identity.certExpiry = certExpiry > 0 ? certExpiry : 0;
    try {
      SigningIdentityRecovery.writeFile(certTmp, certificate);
      if (!keyMatchesCertificate(identity.privateKeyPath, certTmp)) {
        throw new Error(I18n.t('证书与本机私钥不配对；本机身份未改动'));
      }
      SigningIdentityRecovery.writeFile(dir + '/cert-' + certId + '.cer', certificate);
      fileIo.renameSync(certTmp, identity.certificatePath);
    } finally {
      if (fileIo.accessSync(certTmp)) fileIo.unlinkSync(certTmp);
    }
    const store = await preferences.getPreferences(context, INDEX_NAME);
    const scope = SigningIdentityRecovery.scope(account);
    const retired = await SigningIdentityRecovery.retired(context, account);
    if (old && old.certId !== certId && !retired.includes(old.certId)) retired.push(old.certId);
    await store.put('retired:' + scope, JSON.stringify(retired));
    const activeFingerprint = certificateFingerprint(identity.certificatePath);
    await store.put('rotated:' + scope, JSON.stringify(leaves.filter(fp => fp !== activeFingerprint)));
    if (outcome === EnrollmentOutcome.CREATED) {
      const owned = await SigningIdentityRecovery.owned(context, scope);
      owned[certId] = activeFingerprint;
      await store.put('created:' + scope, JSON.stringify(owned));
      if (await store.get('management:' + scope, '')) {
        await IdentityRole.grant(store, scope, certId, activeFingerprint,
          await store.get('coord:' + scope, '') ? 'remote' : 'selection');
      }
      await store.delete('rotation:' + scope);
      await store.delete('issuing:' + scope);
      await store.put('generation:' + scope, Number(await store.get('generation:' + scope, 0)) + 1);
    }
    await store.put('identity', JSON.stringify(identity));
    await store.put('deleting-cert', '');
    await store.flush();
    SigningIdentityRecovery.notifyChanged();
    const result = new EnrollmentResult();
    result.outcome = outcome;
    result.identity = identity;
    return result;
  }

  static async restore(context: common.UIAbilityContext,
    account: DeveloperAccount, refresh: boolean = false): Promise<LocalSigningIdentity | undefined> {
    if (SigningIdentityRecovery.syncCommit) await SigningIdentityRecovery.syncCommit.catch(() => {});
    if (SigningIdentityRecovery.transferring) throw new Error('正在迁移签名身份');
    const scope = JSON.stringify([context.filesDir, account.site, account.userId, account.teamId]);
    const pending = SigningIdentityRecovery.restorations.get(scope);
    if (pending !== undefined) {
      const fresh = SigningIdentityRecovery.freshRestorations.has(scope);
      const identity = await pending;
      if (!refresh || fresh) return identity;
      return SigningIdentityRecovery.restore(context, account, true);
    }
    const startedAt = Date.now();
    if (refresh) SigningIdentityRecovery.freshRestorations.add(scope);
    const task = SigningIdentityRecovery.restoreLocked(context, account, refresh).finally(() => {
      SigningIdentityRecovery.restorations.delete(scope);
      SigningIdentityRecovery.freshRestorations.delete(scope);
      console.info('SigningIdentity restore: elapsedMs=' + (Date.now() - startedAt));
    });
    SigningIdentityRecovery.restorations.set(scope, task);
    return await task;
  }

  private static async restoreLocked(context: common.UIAbilityContext,
    account: DeveloperAccount, refresh: boolean): Promise<LocalSigningIdentity | undefined> {
    const previous = await SigningIdentityRecovery.load(context, account, refresh);
    if (!previous || !refresh) return previous;
    const agc = new AgcClient(account);
    const row = (await agc.certificates()).find((item: Record<string, Object>) =>
      String(item['id'] ?? '') === previous.certId && Number(item['certType'] ?? 0) === 1);
    if (!row) return undefined;
    const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
    if (expiry > 0 && expiry <= Date.now() / 1000) return undefined;
    const objectId = String(row['certObjectId'] ?? '');
    if (!objectId) throw new Error('AGC 未提供已有证书的下载位置');
    const bytes = await agc.download(await agc.certificateUrl(objectId));
    const probe = SigningIdentityRecovery.materialDir(context) + '/refresh.cer.part';
    try {
      SigningIdentityRecovery.writeFile(probe, bytes);
      if (certificateFingerprint(probe) !== certificateFingerprint(previous.certificatePath)) {
        throw new Error('云端证书指纹已变化');
      }
    } finally { if (fileIo.accessSync(probe)) fileIo.unlinkSync(probe); }
    return SigningIdentityRecovery.switchTo(context, account, previous, previous.certId,
      bytes, String(row['certName'] ?? ''), expiry);
  }

}
