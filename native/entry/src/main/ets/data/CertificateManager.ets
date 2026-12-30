import { IdentityAuthority } from './IdentityAuthority';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { AccountService } from './AccountService';
import { AgcClient } from './AgcClient';
import { DeveloperAccount } from './DeveloperAccount';
import { SigningIdentityRecovery } from './SigningIdentity';
import { ServiceFailure } from './ServiceFailure';
import { FailureKind } from '../jobs/InstallJob';

/** User initiated cloud debug-certificate deletion. All calls are serialized. */
export class CertificateManager {
  private static pending: Promise<void> | undefined;
  private static readonly STORE = 'certificate-management';

  private static scope(account: DeveloperAccount): string {
    return JSON.stringify([account.site, account.userId, account.teamId]);
  }

  private static async store(context: common.UIAbilityContext) {
    return preferences.getPreferences(context, CertificateManager.STORE);
  }

  private static key(account: DeveloperAccount, certId: string): string {
    return 'pending:' + CertificateManager.scope(account) + ':' + certId;
  }

  private static async reconcilePending(context: common.UIAbilityContext,
    account: DeveloperAccount, rows: Array<Record<string, Object>>): Promise<void> {
    const store = await CertificateManager.store(context);
    const prefix = 'pending:' + CertificateManager.scope(account) + ':';
    const all = await store.getAll() as Record<string, Object>;
    for (const key of Object.keys(all)) {
      if (!key.startsWith(prefix)) continue;
      const id = key.substring(prefix.length);
      if (rows.some((row: Record<string, Object>) => String(row['id'] ?? '') === id)) {
        throw new Error('证书删除结果暂时无法确认，请刷新核对后继续安装');
      }
      await store.delete(key);
    }
    await store.flush();
  }

  private static async removeLocked(context: common.UIAbilityContext, certificateId: string, account: DeveloperAccount): Promise<void> {
    if (!/^\d{1,64}$/.test(certificateId)) throw new Error('证书编号无效');
    const first = await AccountService.current(context);
    if (!first || first.userId !== account.userId || first.teamId !== account.teamId) {
      throw new Error('账号已变化，请刷新后重试');
    }
    const agc = new AgcClient(account);
    const rows = await agc.certificates();
    await CertificateManager.reconcilePending(context, account, rows);
    const row = rows.find((item: Record<string, Object>) => String(item['id'] ?? '') === certificateId);
    if (!row || Number(row['certType'] ?? 0) !== 1) {
      throw new Error('该证书不在当前账号下，或不是调试证书');
    }
    const identityBefore = await SigningIdentityRecovery.load(context, account, true);
    const shared = await SigningIdentityRecovery.shared(context, account);
    if (shared && (identityBefore?.certId === certificateId ||
      await SigningIdentityRecovery.protectsShared(context, account, row, identityBefore))) {
      throw new Error('共享证书由主设备管理');
    }
    const authority = await preferences.getPreferences(context, 'signing-identity');
    const scope = JSON.stringify([account.site, account.userId, account.teamId]);
    const coordinated = await authority.get('coord:' + scope, '');
    if (await authority.get('remote-pending:' + scope, '')) throw new Error('请先核对主设备管理权');
    if (!coordinated && await authority.get('remote-bound:' + scope, '') && !shared) {
      throw new Error('请先同步核对管理权');
    }
    if (coordinated && identityBefore?.certId === certificateId) throw new Error('当前证书由主设备统一管理');
    const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
    const wasCurrent = identityBefore?.certId === certificateId &&
      (expiry <= 0 || expiry > Date.now() / 1000);
    if (wasCurrent) {
      const current = await SigningIdentityRecovery.prepareCertificateDeletion(context, account, certificateId);
      if (current?.certId === certificateId) throw new Error('当前证书正在使用，请先准备新的签名身份');
    }
    const active = await AccountService.current(context);
    if (!active || active.userId !== account.userId || active.teamId !== account.teamId) {
      throw new Error('账号已变化，请刷新后重试');
    }
    const latest = await agc.certificates();
    const verified = latest.find((item: Record<string, Object>) =>
      String(item['id'] ?? '') === certificateId && Number(item['certType'] ?? 0) === 1);
    if (!verified || verified['certObjectId'] !== row['certObjectId']) throw new Error('该证书不在当前账号下，或不是调试证书');
    const store = await CertificateManager.store(context);
    const pendingKey = CertificateManager.key(account, certificateId);
    if (await store.get(pendingKey, '') === 'pending') {
      throw new Error('证书删除结果暂时无法确认，请刷新核对后继续安装');
    }
    if (coordinated) await IdentityAuthority.reserve(authority, scope, 'manual:' + certificateId);
    await store.put(pendingKey, 'pending');
    await store.flush();
    await SigningIdentityRecovery.beginCertificateDeletion(context, account, certificateId);
    try {
      await agc.deleteCertificates([certificateId]);
    } catch (error) {
      const kind = (error as ServiceFailure).failureKind;
      if (kind === FailureKind.ACCOUNT || kind === FailureKind.INTERNAL) {
        await SigningIdentityRecovery.cancelCertificateDeletion(context, account, certificateId);
        await store.delete(pendingKey);
        await store.flush();
      }
      throw error as Error;
    }
    const after = await agc.certificates();
    if (after.some((item: Record<string, Object>) => String(item['id'] ?? '') === certificateId)) {
      throw new Error('证书删除结果暂时无法确认，请刷新核对后继续安装');
    }
    await SigningIdentityRecovery.finishCertificateDeletion(context, account, certificateId);
    await store.delete(pendingKey);
    await store.flush();
  }

  static async remove(context: common.UIAbilityContext, certificateId: string): Promise<void> {
    if (CertificateManager.pending) throw new Error('请等待上次删除完成');
    CertificateManager.pending = (async (): Promise<void> => {
      const account = await AccountService.current(context);
      if (!account) throw new Error('请先登录华为开发者账号');
      const refreshed = await AccountService.refresh(account, true);
      await SigningIdentityRecovery.exclusive(context, refreshed, () =>
        CertificateManager.removeLocked(context, certificateId, refreshed));
    })()
      .finally(() => { CertificateManager.pending = undefined; });
    await CertificateManager.pending;
  }
}
