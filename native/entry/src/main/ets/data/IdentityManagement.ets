import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { picker } from '@kit.CoreFileKit';
import { publicKeyFingerprint } from 'libhap_core.so';
import { AccountService } from './AccountService';
import { IdentitySyncService, identityScope } from './IdentitySyncService';
import { IdentityAuthority } from './IdentityAuthority';
import { IdentityTransfer } from './IdentityTransfer';
import { IdentityRemote } from './IdentityRemote';
import { LocalIdentityBackup } from './IdentityEnvelope';
import { RotationCertificate, SigningIdentityRecovery } from './SigningIdentity';
import { RenewalService } from '../installer/RenewalService';
import { InstallerSetup } from '../installer/InstallerSetup';
import { JobScheduler } from '../jobs/JobScheduler';
import { DavSettings } from './WebDavIdentityBackup';

export class ManagementState {
  scope: string = '';
  config: DavSettings = new DavSettings();
  role: string = '';
  coordinated: boolean = false;
  unfinished: boolean = false;
  token: string = '';
  last: number = 0;
}

export class IdentityManagement {
  static async certificates(context: common.UIAbilityContext): Promise<RotationCertificate[]> {
    const account = await AccountService.current(context);
    if (!account) throw new Error('请先登录');
    let candidates: RotationCertificate[] = [];
    await SigningIdentityRecovery.exclusive(context, account, async () => {
      candidates = await SigningIdentityRecovery.rotationCertificates(context, account);
    });
    return candidates;
  }
  static async state(context: common.UIAbilityContext): Promise<ManagementState> {
    const state = new ManagementState();
    const account = await AccountService.current(context);
    if (!account) throw new Error('请先登录');
    const scope = identityScope(account);
    const store = await preferences.getPreferences(context, 'signing-identity');
    state.scope = scope;
    state.role = await SigningIdentityRecovery.role(context, account);
    state.config = await IdentityRemote.settings(store, scope);
    state.coordinated = !!await store.get('coord:' + scope, '');
    state.unfinished = !!await store.get('grant:' + scope, '');
    state.token = String(await store.get('request:' + scope, '')).slice(0, 8);
    state.last = Number(await store.get('sync-time:' + scope, 0));
    return state;
  }

  private static async select(context: common.UIAbilityContext): Promise<string> {
    const selected = await new picker.DocumentViewPicker(context).select({
      fileSuffixFilters: ['管理权交接|.hditransfer'], maxSelectNumber: 1
    });
    if (!selected.length) throw new Error('已取消');
    return (await new LocalIdentityBackup(selected[0]).read()).encrypted;
  }

  private static async save(context: common.UIAbilityContext, text: string, label: string): Promise<void> {
    const dest = await new picker.DocumentViewPicker(context).save({
      newFileNames: [label + '-' + Date.now() + '.hditransfer']
    });
    if (!dest.length) throw new Error('已取消');
    const provider = new LocalIdentityBackup(dest[0]);
    await provider.write(text, '');
    if ((await provider.read()).encrypted !== text) throw new Error('交接文件保存失败');
  }

  static async execute(ui: UIContext, state: ManagementState, action: string, login: string, password: string,
    code: string, nextCode: string, confirm: (token: string) => Promise<boolean>, selected?: RotationCertificate): Promise<string> {
    const context = ui.getHostContext() as common.UIAbilityContext;
    const account = await AccountService.current(context);
    if (!account || identityScope(account) !== state.scope) throw new Error('账号已变化');
    const store = await preferences.getPreferences(context, 'signing-identity');
    if (action === 'restore') {
      const remote = await IdentityRemote.open(store, state.scope);
      const encrypted = await remote.restore();
      await IdentityTransfer.run(context, ui, remote.password, true, encrypted);
      return '已恢复签名身份';
    }
    if (action === 'backup' || action === 'sync') {
      if (!await SigningIdentityRecovery.load(context, account, true)) throw new Error('请先准备签名身份');
      await IdentitySyncService.run(context, true, action === 'backup', true);
      return action === 'backup' ? '已核对备份' : '已同步';
    }
    if (RenewalService.paused()) throw new Error('请先完成当前操作');
    RenewalService.hold('identity-management');
    let result = '已完成';
    try {
      await RenewalService.waitForCurrent();
      await InstallerSetup.waitForPreparation();
      await IdentitySyncService.wait();
      if (JobScheduler.runningJobIds().length) throw new Error('请先完成安装任务');
      if (action !== 'configure' && action !== 'resume' && action !== 'bind') {
        const verified = await SigningIdentityRecovery.restore(context, account, true);
        if (!verified) throw new Error('请先同步最新证书');
      }
      await SigningIdentityRecovery.exclusive(context, account, async () => {
        if (action === 'configure') {
          const ok = await IdentityRemote.configure(store, state.scope, state.config, login, password);
          if (ok && !await store.get('coord-disabled:' + state.scope, false)) {
            const identity = await SigningIdentityRecovery.load(context, account, true);
            if (identity) {
              const local = await IdentityTransfer.snapshot(context, account);
              await new IdentityAuthority(store, state.scope, publicKeyFingerprint(identity.certificatePath)).bootstrap(local);
            }
          }
          result = !state.config.enabled ? '已关闭 WebDAV' : ok ? '连接正常，设置已保存' : '仅支持恢复';
          return;
        }
        if (action === 'bind') {
          if (!selected || !await confirm('')) throw new Error('已取消');
          const current = await AccountService.current(context);
          if (!current || identityScope(current) !== state.scope) throw new Error('账号已变化');
          await SigningIdentityRecovery.bindRotation(context, account, selected);
          result = '已设置自动轮换证书';
          return;
        }
        const identity = await SigningIdentityRecovery.load(context, account, true);
        if (!identity) throw new Error('请先恢复签名身份');
        const id = publicKeyFingerprint(identity.certificatePath);
        const control = new IdentityAuthority(store, state.scope, id);
        const local = await IdentityTransfer.snapshot(context, account);
        if (action === 'request' || action === 'fileRequest') {
          const text = await control.request(password, action === 'request');
          if (action === 'fileRequest') await IdentityManagement.save(context, text, '接管请求');
          result = '请在主设备核对接管码';
        } else if (action === 'transfer') {
          const input = state.coordinated ? '' : await IdentityManagement.select(context);
          const grant = await control.transfer(local, password, input, confirm);
          if (grant) await IdentityManagement.save(context, grant, '管理权交接');
          result = '已转出管理权';
        } else if (action === 'resume') {
          await IdentityManagement.save(context, await control.resume(password), '管理权交接');
        } else if (action === 'receive') {
          const input = await IdentityManagement.select(context);
          if (!await confirm('')) throw new Error('已取消');
          await control.receive(local, password, input);
        } else if (['enable', 'recover', 'disable', 'renew'].includes(action)) {
          if (!await confirm('')) throw new Error('已取消');
          if (action === 'enable') {
            if (await SigningIdentityRecovery.role(context, account) !== '主设备') throw new Error('请在主设备启用协调');
            await (await IdentityRemote.open(store, state.scope)).sync(id, local, true);
          }
          await control.manage(action, local, code.trim(), nextCode);
        }
      });
      return result;
    } finally { RenewalService.release('identity-management'); }
  }
}
