import { IdentitySyncService } from '../data/IdentitySyncService';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { localDate } from '../data/LocalDate';
import { UpdateFlow } from '../updates/UpdateFlow';
import { Updates } from '../updates/Updates';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { SELF_BUNDLE, PERIOD } from '../updates/Policy';
import { JobStore } from '../jobs/JobStore';
import { InstallStage } from '../jobs/InstallJob';
import { InstallCoordinator } from '../jobs/InstallCoordinator';
import { common } from '@kit.AbilityKit';
import { AccountService } from '../data/AccountService';
import { AccountSession, DeveloperAccount } from '../data/DeveloperAccount';
import { DevEcoLogin } from '../data/DevEcoLogin';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { InstallAccountRecovery } from '../jobs/InstallAccountRecovery';
import { LinkFeedback, LinkPhase } from '../jobs/LinkFeedback';
import { FixedDebugPort } from '../jobs/FixedDebugPort';
import { HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { JobScheduler } from '../jobs/JobScheduler';
import { InstallationHistory } from './InstallationHistory';
import { RenewalService } from './RenewalService';
import { SelfRenewal } from './SelfRenewal';

export class InstallerSetup {
  private static loginTask?: Promise<DeveloperAccount>;
  private static preparing?: Promise<void>;
  private static preparedFor: string = '';
  static async resume(context: common.UIAbilityContext, restored: boolean = false): Promise<void> {
    if (RenewalService.paused()) return;
    await HdcDeviceBridge.withHostWork(() => InstallerSetup.resumeTasks(context, restored));
  }
  private static async resumeTasks(context: common.UIAbilityContext, restored: boolean): Promise<void> {
    await RenewalService.recoverFailures(context).catch(() => {
      AppStorage.setOrCreate<string>('selfStatus', '续签记录待核对');
    });
    try {
      const db = new Updates(context);
      try { db.cleanup(); } catch (_) {}
      const id = db.get('selfJob');
      if (id) {
        await InstallCoordinator.recovered(context);
        const job = await (await JobStore.open(context)).get(id);
        if (job?.bundleName === SELF_BUNDLE && job.stage === InstallStage.INSTALLED) {
          await InstallationHistory.installed(context, job);
          db.set('selfJob', '');
        }
      }
      const work = await workScheduler.getWorkStatus(1707).catch(() => undefined);
      if (!work?.workId) workScheduler.startWork({ workId: 1707, abilityName: 'UpdateWorker', bundleName: SELF_BUNDLE,
        networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY, isRepeat: true, isPersisted: true, repeatCycleTime: PERIOD });
    } catch (_) { /* Foreground checks also run when the system defers work. */ }
    try { await InstallerSetup.prepare(context); }
    catch (_) { AppStorage.setOrCreate<string>('identityStatus', '暂时无法读取签名身份'); }
    await IdentitySyncService.run(context, restored).catch(() => {});
    if (!RenewalService.paused()) {
      let updates = Promise.resolve();
      try {
        if (new Updates(context).list().length) {
          updates = RenewalService.updates(() => UpdateFlow.scan(context, false, restored)).catch(() => {});
        }
      } catch (_) { /* Retry when preferences are available. */ }
      await Promise.all([updates, RenewalService.run(context, undefined, updates).catch(() => {
        AppStorage.setOrCreate<string>('selfStatus', '续签检查未完成，请稍后重试');
      })]);
    }
  }
  static async logout(context: common.UIAbilityContext): Promise<void> {
    if (RenewalService.paused() || JobScheduler.runningJobIds().length) throw new Error('请先完成当前任务');
    RenewalService.hold('logout');
    try {
      await RenewalService.waitForCurrent();
      await InstallerSetup.preparing;
      await IdentitySyncService.logout(context);
      await AccountSession.clear(context);
      InstallAccountRecovery.resolved();
      InstallerSetup.reset(false);
    } finally { RenewalService.release('logout'); }
  }
  static reset(signedIn: boolean = true): void {
    InstallerSetup.preparedFor = '';
    AppStorage.setOrCreate<string>('identityStatus', '尚未准备');
    AppStorage.setOrCreate<string>('selfStatus', signedIn ? '等待签名身份' : '等待登录');
    AppStorage.setOrCreate<number>('accountRevision', (AppStorage.get<number>('accountRevision') ?? 0) + 1);
  }
  static login(context: common.UIAbilityContext): Promise<DeveloperAccount> {
    if (InstallerSetup.loginTask) return InstallerSetup.loginTask;
    RenewalService.hold('login');
    InstallerSetup.loginTask = RenewalService.waitForCurrent().then(() => InstallerSetup.preparing).then(() => IdentitySyncService.wait()).then(() => DevEcoLogin.login(context))
      .then((account: DeveloperAccount) => {
        InstallAccountRecovery.resolved();
        InstallerSetup.reset();
        return account;
      }).finally(() => {
        RenewalService.release('login');
        InstallerSetup.loginTask = undefined;
      });
    return InstallerSetup.loginTask;
  }
  static async connect(context: common.UIAbilityContext, port: string = ''): Promise<void> {
    DeviceEnvironment.localType();
    const bridge = new HdcDeviceBridge(context);
    if (port && (!/^\d{4,5}$/.test(port) || Number(port) < 1024 || Number(port) > 65535)) {
      throw new Error('请输入本机调试端口（1024–65535）');
    }
    const feedback = LinkFeedback.current;
    const attempt = feedback?.startSetup() ?? 0;
    let result: LinkPhase = 'idle';
    try {
      if (!(port ? await bridge.connect(Number(port)) : await bridge.connected())) {
        throw new Error(bridge.connectionFailureMessage() || '请开启本机无线调试，并确认系统授权');
      }
      await bridge.udid();
      result = 'connected';
    } catch (error) {
      if (feedback) result = bridge.failurePhase();
      throw error as Error;
    } finally {
      feedback?.finishSetup(attempt, result);
    }
    if (port && (FixedDebugPort.enabled || FixedDebugPort.resetPending)) FixedDebugPort.wake();
  }
  static async waitForPreparation(): Promise<void> { await InstallerSetup.preparing; }
  private static prepare(context: common.UIAbilityContext): Promise<void> {
    if (InstallerSetup.preparing) return InstallerSetup.preparing;
    InstallerSetup.preparing = InstallerSetup.prepareOnce(context).finally(() => { InstallerSetup.preparing = undefined; });
    return InstallerSetup.preparing;
  }
  private static async prepareOnce(context: common.UIAbilityContext): Promise<void> {
    const revision = AppStorage.get<number>('accountRevision') ?? 0;
    const account = await AccountService.current(context);
    if (!account || InstallerSetup.loginTask || RenewalService.paused() || RenewalService.busy()) return;
    const key = JSON.stringify([account.userId, account.teamId]);
    if (key === InstallerSetup.preparedFor) return;
    const active = (): boolean => revision === (AppStorage.get<number>('accountRevision') ?? 0) && !InstallerSetup.loginTask;
    if (!active()) return;
    let signing = true;
    let linking = false;
    try {
      AppStorage.setOrCreate<string>('identityStatus', '正在核对签名身份');
      const identity = await SigningIdentityRecovery.ensureForInstall(context, account);
      if (!active()) return;
      AppStorage.setOrCreate<string>('identityStatus', identity.certExpiry > 0 ?
        '证书有效至 ' + localDate(identity.certExpiry * 1000) : '签名身份已就绪');
      signing = false;
      if (RenewalService.paused()) return;
      AppStorage.setOrCreate<string>('selfStatus', '正在恢复本机连接');
      linking = true;
      await InstallerSetup.connect(context);
      linking = false;
      if (!active() || RenewalService.paused()) return;
      const previous = (await InstallationHistory.list(context)).find(row => row.bundleName === SelfRenewal.BUNDLE);
      if (!active() || RenewalService.paused()) return;
      if (!previous && await InstallationHistory.selfRemoved(context)) {
        AppStorage.setOrCreate<string>('selfStatus', '已移除，可在高级设置导入原包恢复');
        return;
      }
      if (previous && (previous.pendingJobId || !previous.autoRenew || previous.account !== key)) {
        AppStorage.setOrCreate<string>('selfStatus', previous.pendingJobId ? '等待核对上次续签' :
          previous.account !== key ? '签名账号已变化，已暂停自身续签' : previous.lastError || '自动续签已关闭');
        return;
      }
      AppStorage.setOrCreate<string>('selfStatus', '正在核对自身授权');
      const row = await SelfRenewal.prepare(context);
      if (!active()) return;
      InstallerSetup.preparedFor = key;
      AppStorage.setOrCreate<string>('selfStatus', row.lastError || '自身续签已就绪');
    } catch (error) {
      if (active()) AppStorage.setOrCreate<string>(signing ? 'identityStatus' : 'selfStatus',
        linking ? '等待本机连接' : String(error).replace(/^Error: /, ''));
    }
  }
}
