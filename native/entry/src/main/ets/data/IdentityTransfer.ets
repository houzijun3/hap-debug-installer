import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { certificateFingerprint, keyMatchesCertificate } from 'libhap_core.so';
import { IdentityEnvelope, IdentityPayload, LocalIdentityBackup, IdentityBackupProvider } from './IdentityEnvelope';
import { SigningIdentityRecovery, LocalSigningIdentity } from './SigningIdentity';
import { DeveloperAccount } from './DeveloperAccount';
import { AgcClient } from './AgcClient';
import { AccountService } from './AccountService';
import { JobScheduler } from '../jobs/JobScheduler';
import { RenewalService } from '../installer/RenewalService';
import { InstallerSetup } from '../installer/InstallerSetup';

const codec = new util.Base64Helper();
function scope(account: DeveloperAccount): string {
  return JSON.stringify([account.site, account.userId, account.teamId]);
}

export class IdentityTransfer {
  static async snapshot(context: common.UIAbilityContext, account: DeveloperAccount): Promise<IdentityPayload> {
    const local = await SigningIdentityRecovery.load(context, account, true);
    if (!local) throw new Error('请先核对原签名身份');
    const value = new IdentityPayload();
    value.scope = scope(account);
    const store = await preferences.getPreferences(context, 'signing-identity');
    value.generation = Number(await store.get('generation:' + value.scope, 0));
    value.key = fileIo.readTextSync(local.privateKeyPath);
    value.certId = local.certId;
    value.fingerprint = certificateFingerprint(local.certificatePath);
    const file = fileIo.openSync(local.certificatePath, fileIo.OpenMode.READ_ONLY);
    try {
      const bytes = new ArrayBuffer(fileIo.statSync(file.fd).size);
      if (fileIo.readSync(file.fd, bytes) !== bytes.byteLength) throw new Error('证书读取失败');
      value.certificate = codec.encodeToStringSync(new Uint8Array(bytes));
    } finally { fileIo.closeSync(file); }
    return value;
  }

  static async backup(provider: IdentityBackupProvider, value: IdentityPayload, password: string): Promise<void> {
    const text = await IdentityEnvelope.seal(value, password);
    const revision = await provider.write(text, '');
    const saved = await provider.read();
    if (revision !== saved.revision || saved.encrypted !== text) throw new Error('备份文件已变化，请重新导出');
    const verified = await IdentityEnvelope.open(saved.encrypted, password, value.scope);
    if (verified.certId !== value.certId || verified.generation !== value.generation ||
      verified.key !== value.key || verified.certificate !== value.certificate ||
      verified.fingerprint !== value.fingerprint) throw new Error('备份核验失败');
  }

  private static async save(context: common.UIAbilityContext, account: DeveloperAccount, password: string): Promise<void> {
    const value = await IdentityTransfer.snapshot(context, account);
    const dest = await new picker.DocumentViewPicker(context).save({
      newFileNames: ['HAP调测安装器-' + Date.now() + '.hdiidentity']
    });
    if (!dest.length) throw new Error('已取消选择');
    await IdentityTransfer.backup(new LocalIdentityBackup(dest[0]), value, password);
  }

  private static async restore(context: common.UIAbilityContext, account: DeveloperAccount,
    password: string, ui: UIContext, encrypted: string): Promise<void> {
    if (!encrypted) {
      const selected = await new picker.DocumentViewPicker(context).select({
        fileSuffixFilters: ['签名身份|.hdiidentity'], maxSelectNumber: 1
      });
      if (!selected.length) throw new Error('已取消选择');
      encrypted = (await new LocalIdentityBackup(selected[0]).read()).encrypted;
    }
    const value = await IdentityEnvelope.open(encrypted, password, scope(account));
    const dir = context.filesDir + '/signing-identity/';
    if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
    const pem = dir + 'import.pem.part';
    const cer = dir + 'import.cer.part';
    try {
      SigningIdentityRecovery.writeFile(pem, value.key);
      SigningIdentityRecovery.writeFile(cer, codec.decodeSync(value.certificate).buffer);
      if (!keyMatchesCertificate(pem, cer) || certificateFingerprint(cer) !== value.fingerprint) {
        throw new Error('签名身份与证书不匹配');
      }
      const client = new AgcClient(account);
      const rows = await client.certificates();
      const debug = rows.filter(row => Number(row['certType']) === 1);
      const exact = debug.filter(row => String(row['id']) === value.certId &&
        SigningIdentityRecovery.expirySeconds(row['expireTime']) > Date.now() / 1000);
      // A backup predating rotation can recover a successor, but only with proof of key pairing.
      const candidates = exact.length ? exact : debug;
      let found: LocalSigningIdentity | undefined;
      let chosen: ArrayBuffer | undefined;
      for (const row of candidates) {
        const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
        if (!row['certObjectId'] || expiry <= Date.now() / 1000) continue;
        const bytes = await client.download(await client.certificateUrl(String(row['certObjectId'])));
        SigningIdentityRecovery.writeFile(cer, bytes);
        if (!keyMatchesCertificate(pem, cer)) continue;
        if (found || (exact.length && certificateFingerprint(cer) !== value.fingerprint)) {
          throw new Error('云端签名身份冲突，请先核对证书');
        }
        found = new LocalSigningIdentity();
        found.certId = String(row['id']);
        found.certExpiry = expiry;
        found.certName = String(row['certName'] ?? '');
        chosen = bytes;
      }
      if (!found || !chosen || !/^\d{1,64}$/.test(found.certId)) throw new Error('请先在主设备上核对有效证书');
      const old = dir + 'identity.pem';
      const different = fileIo.accessSync(old) && fileIo.readTextSync(old) !== value.key;
      if (different) {
        const start = await ui.getPromptAction().showDialog({ title: '先备份原签名身份',
          message: '原身份将使用本次迁移密码加密保存。请将备份存放在安全位置。',
          buttons: [{ text: '取消', color: '#85888D' }, { text: '保存备份', color: '#2465EB' }] });
        if (start.index !== 1) throw new Error('已取消选择');
        await IdentityTransfer.save(context, account, password);
        const change = await ui.getPromptAction().showDialog({ title: '切换签名身份？',
          message: '原身份已备份。无法使用新身份覆盖的应用将暂停续签。',
          buttons: [{ text: '取消', color: '#85888D' }, { text: '确认切换', color: '#2465EB' }] });
        if (change.index !== 1) throw new Error('已取消选择');
      }
      const active = await AccountService.current(context);
      if (!active || scope(active) !== value.scope || scope(account) !== value.scope || JobScheduler.runningJobIds().length) {
        throw new Error('账号或任务已变化，请重新导入');
      }
      const generation = value.generation + (found.certId === value.certId ? 0 : 1);
      await SigningIdentityRecovery.useShared(context, account, found, value.key, chosen, generation, different);
    } finally {
      for (const path of [pem, cer]) if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
    }
  }

  static async run(context: common.UIAbilityContext, ui: UIContext, password: string, importing: boolean, encrypted: string = ''): Promise<void> {
    if (IdentityTransfer.busy) throw new Error('正在处理签名身份');
    IdentityTransfer.busy = true;
    RenewalService.hold('identity-transfer');
    try {
      await RenewalService.waitForCurrent();
      await InstallerSetup.waitForPreparation();
      const account = await AccountService.current(context);
      if (!account) throw new Error('请先登录华为开发者账号');
      if (JobScheduler.runningJobIds().length) throw new Error('请先完成安装任务');
      await SigningIdentityRecovery.exclusive(context, account, async () => {
        if (importing) await IdentityTransfer.restore(context, account, password, ui, encrypted);
        else await IdentityTransfer.save(context, account, password);
      });
      if (importing) InstallerSetup.reset();
    } finally {
      RenewalService.release('identity-transfer');
      IdentityTransfer.busy = false;
    }
  }
  private static busy: boolean = false;
}
