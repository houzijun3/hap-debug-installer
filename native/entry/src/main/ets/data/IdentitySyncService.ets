import { commonEventManager } from '@kit.BasicServicesKit';
import { AgcClient } from './AgcClient';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { publicKeyFingerprint } from 'libhap_core.so';
import { DeveloperAccount } from './DeveloperAccount';
import { AccountService } from './AccountService';
import { SigningIdentityRecovery, EnrollmentOptions } from './SigningIdentity';
import { IdentityTransfer } from './IdentityTransfer';
import { IdentityAuthority } from './IdentityAuthority';
import { IdentityRemote } from './IdentityRemote';
import { IdentityVault } from './IdentityVault';
import { localDate } from './LocalDate';

export function identityScope(account: DeveloperAccount): string {
  if (!account.userId || !account.teamId) throw new Error('请先核对开发者账号及团队');
  return JSON.stringify([account.site, account.userId, account.teamId]);
}

export class IdentitySyncService {
  private static pending: Map<string, Promise<void>> = new Map();
  private static checked: Map<string, number> = new Map();

  private static unlock?: commonEventManager.CommonEventSubscriber;
  private static watching: boolean = false;
  private static revision: number = 0;

  static dispose(): void {
    IdentitySyncService.revision++;
    const subscriber = IdentitySyncService.unlock;
    IdentitySyncService.unlock = undefined;
    IdentitySyncService.watching = false;
    if (subscriber) {
      try { commonEventManager.unsubscribe(subscriber); } catch (_) {}
    }
    IdentitySyncService.checked.clear();
  }

  private static async defer(context: common.UIAbilityContext): Promise<void> {
    if (IdentitySyncService.watching) return;
    IdentitySyncService.watching = true;
    const revision = IdentitySyncService.revision;
    try {
      const subscriber = await commonEventManager.createSubscriber({
        events: [commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED]
      });
      if (revision !== IdentitySyncService.revision) return;
      IdentitySyncService.unlock = subscriber;
      commonEventManager.subscribe(subscriber, (err) => {
        if (err || revision !== IdentitySyncService.revision) return;
        IdentitySyncService.dispose();
        IdentitySyncService.run(context, true).catch(() => {});
      });
    } catch (_) { IdentitySyncService.watching = false; }
  }

  static async wait(): Promise<void> {
    for (const task of IdentitySyncService.pending.values()) await task.catch(() => {});
  }

  static async logout(context: common.UIAbilityContext): Promise<void> {
    await IdentitySyncService.wait();
    const account = await AccountService.current(context);
    if (account) {
      const scope = identityScope(account);
      const store = await preferences.getPreferences(context, 'signing-identity');
      if (await store.get('dav:' + scope, '')) await IdentityRemote.forget(scope);
    }
    IdentitySyncService.dispose();
    IdentitySyncService.status('尚未同步');
    AppStorage.setOrCreate<number>('identitySyncTime', 0);
  }

  private static status(message: string): void {
    AppStorage.setOrCreate<string>('identitySyncStatus', message);
  }

  static describe(error: Object): string {
    const message = String(error);
    if (/解锁/.test(message)) return '解锁后同步';
    if (/密码/.test(message)) return '请重新输入密码';
    if (/仅支持恢复/.test(message)) return '仅支持恢复';
    if (/等待主设备|主设备上更新/.test(message)) return '等待主设备换证';
    if (/网络|timeout|连接|下载失败|暂时无法/i.test(message)) return '等待网络';
    return '需要核对签名身份';
  }

  static async run(context: common.UIAbilityContext, force: boolean = false, backup: boolean = false,
    manual: boolean = false): Promise<void> {
    const account = await AccountService.current(context);
    if (!account) return;
    const scope = identityScope(account);
    const pending = IdentitySyncService.pending.get(scope);
    if (pending) {
      if (!backup && !manual) return pending;
      await pending;
      return IdentitySyncService.run(context, true, backup, manual);
    }
    if (!force && Date.now() - (IdentitySyncService.checked.get(scope) ?? 0) < 1800000) return;
    const task = IdentitySyncService.check(context, account, backup, manual).catch((error: Object) => {
      IdentitySyncService.checked.delete(scope);
      const status = IdentitySyncService.describe(error);
      if (status === '解锁后同步') IdentitySyncService.defer(context).catch(() => {});
      IdentitySyncService.status(status);
      throw error as Error;
    }).finally(() => { IdentitySyncService.pending.delete(scope); });
    IdentitySyncService.pending.set(scope, task);
    return task;
  }

  private static async check(context: common.UIAbilityContext, account: DeveloperAccount, backup: boolean,
    manual: boolean = false): Promise<void> {
    await IdentityVault.unlocked();
    if (!await SigningIdentityRecovery.load(context, account, true)) {
      IdentitySyncService.status('尚未准备');
      if (backup) throw new Error('请先准备签名身份');
      return;
    }
    IdentitySyncService.status('正在同步');
    const options = new EnrollmentOptions();
    options.refreshCertificate = true;
    options.checkOnly = true;
    await SigningIdentityRecovery.enroll(context, account, options);
    await SigningIdentityRecovery.commitSync(context, account, () =>
      IdentitySyncService.verified(context, account, backup, manual));
  }

  static async afterRotation(context: common.UIAbilityContext, account: DeveloperAccount): Promise<void> {
    try { await IdentitySyncService.verified(context, account, false); }
    catch (error) {
      IdentitySyncService.checked.delete(identityScope(account));
      IdentitySyncService.status(IdentitySyncService.describe(error as Object));
    }
  }

  private static async verified(context: common.UIAbilityContext, account: DeveloperAccount, backup: boolean,
    manual: boolean = false): Promise<void> {
    const scope = identityScope(account);
    const active = await AccountService.current(context);
    if (!active || identityScope(active) !== scope) throw new Error('账号已变化');
    const identity = await SigningIdentityRecovery.load(context, account);
    if (!identity) throw new Error('请核对签名身份');
    const store = await preferences.getPreferences(context, 'signing-identity');
    const settings = await IdentityRemote.settings(store, scope);
    if (settings.enabled || await store.get('coord:' + scope, '')) {
      await IdentityVault.unlocked();
      const id = publicKeyFingerprint(identity.certificatePath);
      const local = await IdentityTransfer.snapshot(context, account);
      if (await store.get('txn:' + scope, '')) {
        const manual = await preferences.getPreferences(context, 'certificate-management');
        const prefix = 'pending:' + scope + ':';
        const keys = Object.keys(await manual.getAll()).filter(key => key.startsWith(prefix));
        if (keys.length) {
          const rows = await new AgcClient(account).certificates();
          for (const key of keys) {
            if (rows.some(row => String(row['id']) === key.slice(prefix.length))) throw new Error('等待主设备换证');
            await manual.delete(key);
          }
          await manual.flush();
        }
      }
      const control = new IdentityAuthority(store, scope, id);
      await control.reconcile(local);
      const primary = await SigningIdentityRecovery.role(context, account) === '主设备';
      if (backup && !primary) throw new Error('请在主设备备份');
      if (backup || manual || settings.automatic) {
        const remote = await IdentityRemote.open(store, scope);
        const generation = await remote.sync(id, local, primary);
        if (generation > local.generation) await store.put('generation:' + scope, generation);
      }
    } else if (backup) throw new Error('请先配置 WebDAV');
    const now = Date.now();
    await store.put('sync-time:' + scope, now);
    await store.flush();
    IdentitySyncService.checked.set(scope, now);
    AppStorage.setOrCreate<string>('identityStatus', identity.certExpiry ?
      '证书有效至 ' + localDate(identity.certExpiry * 1000) : '签名身份已就绪');
    AppStorage.setOrCreate<number>('identitySyncTime', now);
    IdentitySyncService.status('已同步');
  }
}
