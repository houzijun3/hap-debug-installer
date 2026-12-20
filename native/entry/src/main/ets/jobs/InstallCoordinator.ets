import { SelfInstallRecovery } from './SelfInstallRecovery';
import { InstallReconnect } from './InstallReconnect';
import { InstallConfirmation } from './InstallConfirmation';
import { InstallCertificateSlots } from './InstallCertificateSlots';
import { InstallAccountRecovery } from './InstallAccountRecovery';
import { common } from '@kit.AbilityKit';
import { LocalImport } from './LocalImport';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { AccountService } from '../data/AccountService';
import { InstallJob, InstallStage } from './InstallJob';
import { JobStore } from './JobStore';
import { JobRunner, InstallPhase } from './JobRunner';
import { NativeJobRuntime } from './NativeJobRuntime';
import { HdcDeviceBridge } from './HdcDeviceBridge';
import { JobScheduler } from './JobScheduler';
import { PrivacyConsent } from '../data/PrivacyConsent';
import { I18n } from '../data/I18n';

/** Only run explicit local requests, sharing duplicate submissions by job ID. */
export class InstallCoordinator {
  private static context: common.UIAbilityContext | undefined;

  private static requests: Map<string, Promise<InstallJob>> = new Map();
  static dispose(): void {
    InstallCoordinator.context = undefined;
    JobScheduler.setQueueWakeup(undefined);
  }

  static configure(context: common.UIAbilityContext): void {
    if (!PrivacyConsent.isBusinessAllowed()) return;
    if (!InstallCoordinator.context) {
      try { LocalImport.cleanupOldPreviews(context); } catch (_) {}
    }
    InstallCoordinator.context = context;

  }

  static async recovered(context: common.UIAbilityContext): Promise<void> {
    if (!PrivacyConsent.isBusinessAllowed()) return;
    await SelfInstallRecovery.reconcile(await JobStore.open(context));
  }

  static run(context: common.UIAbilityContext, id: string): Promise<InstallJob> {
    return InstallCoordinator.execute(context, id, 'renew');
  }
  static prepare(context: common.UIAbilityContext, id: string, retryCertificate: boolean = false): Promise<InstallJob> {
    return InstallCoordinator.execute(context, id, 'prepare', undefined, retryCertificate);
  }
  static confirm(context: common.UIAbilityContext, approval: InstallApproval): Promise<InstallJob> {
    if (!approval.consume()) return Promise.reject(new Error('本次安装已提交或已取消'));
    return InstallCoordinator.execute(context, approval.id, 'confirm', approval);
  }
  private static execute(context: common.UIAbilityContext, id: string, phase: InstallPhase,
    approval?: InstallApproval, retryCertificate: boolean = false): Promise<InstallJob> {
    if (!PrivacyConsent.isBusinessAllowed()) return Promise.reject(new Error(I18n.t('请先阅读并同意隐私声明')));
    InstallCoordinator.configure(context);
    const pending = InstallCoordinator.requests.get(id);
    if (pending !== undefined) return phase === 'renew' ? pending : Promise.reject(new Error('当前安装包正在处理'));
    const task = HdcDeviceBridge.withHostWork(async (): Promise<InstallJob> => {
      PrivacyConsent.assertBusinessAllowed();
      const store = await JobStore.open(context);
      const saved = await store.get(id);
      PrivacyConsent.assertBusinessAllowed();
      if (!saved || saved.sourceUrl !== 'local' || saved.installTarget || saved.allowDataLoss || saved.stagedTicket) {
        throw new Error('仅接受本机确认的安装任务');
      }
      if ((phase === 'renew') !== (saved.renewalRequestedAt > 0)) throw new Error('任务类型不一致');
      if (approval && !approval.matches(saved)) throw new Error('安装包已变化，请重新检查');
      const account = await AccountService.current(context);
      if (saved.stage === InstallStage.WAITING_CERTIFICATE) {
        if (!retryCertificate || phase !== 'prepare' || !account) return saved;
        await SigningIdentityRecovery.retryCertificate(context, account);
        InstallCertificateSlots.clear(id);
      }
      PrivacyConsent.assertBusinessAllowed();
      const result = await new JobRunner(store, new NativeJobRuntime(context, store, account,
        new HdcDeviceBridge(context, undefined, phase !== 'confirm'))).run(id, phase,
          approval ? () => approval.current() && !!account : undefined);
      if (result.stage === InstallStage.INSTALLED || result.stage === InstallStage.SKIPPED) {
        try {
          if ((result.stagedTicket ?? '').length > 0 &&
            await new HdcDeviceBridge(context).discardStaged(result.stagedTicket)) {
            result.stagedTicket = ''; await store.save(result);
          }
          if (result.sourceUrl !== 'local') await store.pruneCompleted(context);
        } catch (_) {}
      }
      if (result.stage === InstallStage.WAITING_DEVICE) InstallReconnect.request(id);
      if (result.stage === InstallStage.WAITING_CONFIRMATION) InstallConfirmation.request(id);
      if (result.stage === InstallStage.WAITING_CERTIFICATE) InstallCertificateSlots.request(id,
        account ? JSON.stringify([account.userId, account.teamId]) : '');
      if (result.stage === InstallStage.WAITING_ACCOUNT && InstallAccountRecovery.requiresLogin(result.lastError)) {
        InstallAccountRecovery.request(id, account ? JSON.stringify([account.userId, account.teamId]) : '');
      }
      return result;
    });
    InstallCoordinator.requests.set(id, task);
    task.finally(() => {
      InstallCoordinator.requests.delete(id);
    }).catch(() => {});
    return task;
  }

  // Reconnection can clean cancelled files, but only a confirmed request or a
  // checked history record can start an install. Never replay the old queue.
  static async conditionReady(context: common.UIAbilityContext, stage: InstallStage): Promise<void> {
    if (stage === InstallStage.WAITING_DEVICE && PrivacyConsent.isBusinessAllowed()) {
      const store = await JobStore.open(context);
      await store.cleanupCancelled(context);
    }
  }
}

/** One-use permission owned by the visible installer. Never written to the job journal. */
export class InstallApproval {
  readonly id: string;
  private readonly binding: string;
  private readonly revision: number;
  private readonly linkRevision: number = AppStorage.get<number>('wirelessLinkRevision') ?? 0;
  private used: boolean = false;
  private cancelled: boolean = false;
  private readonly authorized?: () => boolean;
  constructor(job: InstallJob, revision: number, authorized?: () => boolean) {
    this.authorized = authorized;
    if (job.stage !== InstallStage.SIGNATURE_VERIFIED || job.renewalRequestedAt > 0) throw new Error('签名尚未核实');
    this.id = job.id;
    this.binding = InstallApproval.key(job);
    this.revision = revision;
  }
  private static key(job: InstallJob): string {
    return JSON.stringify([job.id, job.expectedSha256, job.bundleName, job.versionCode, job.deviceUdid,
      job.profileSha256, job.signedProfileSha256, job.signingCertId, job.cachePath, job.signedPath]);
  }
  matches(job: InstallJob): boolean { return this.binding === InstallApproval.key(job); }
  current(): boolean {
    return (!this.authorized || this.authorized()) && !this.cancelled && this.linkRevision === (AppStorage.get<number>('wirelessLinkRevision') ?? 0) &&
      this.revision === (AppStorage.get<number>('accountRevision') ?? 0) &&
      !AppStorage.get<boolean>('accountReauthRequired');
  }
  cancel(): void { this.cancelled = true; }
  consume(): boolean {
    if (this.used || !this.current()) return false;
    this.used = true;
    return true;
  }
}
