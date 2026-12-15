import { SelfInstallRecovery } from './SelfInstallRecovery';
import { DeviceInstallTarget } from './DeviceInstallTarget';
import { InstallReconnect } from './InstallReconnect';
import { InstallConfirmation } from './InstallConfirmation';
import { InstallCertificateSlots } from './InstallCertificateSlots';
import { InstallAccountRecovery } from './InstallAccountRecovery';
import { common } from '@kit.AbilityKit';
import { LocalImport } from './LocalImport';
import { AccountService } from '../data/AccountService';
import { InstallJob, InstallStage } from './InstallJob';
import { JobStore } from './JobStore';
import { JobRunner } from './JobRunner';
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
    if (!PrivacyConsent.isBusinessAllowed()) return Promise.reject(new Error(I18n.t('请先阅读并同意隐私声明')));
    InstallCoordinator.configure(context);
    const pending = InstallCoordinator.requests.get(id);
    if (pending !== undefined) return pending;
    const task = Promise.resolve().then(async () => {
      PrivacyConsent.assertBusinessAllowed();
      const store = await JobStore.open(context);
      const saved = await store.get(id);
      PrivacyConsent.assertBusinessAllowed();
      if (!saved || saved.sourceUrl !== 'local' || saved.installTarget || saved.allowDataLoss || saved.stagedTicket) {
        throw new Error('仅接受本机确认的安装任务');
      }
      if (saved.stage === InstallStage.WAITING_CERTIFICATE) {
        InstallCertificateSlots.request(id);
        return saved;
      }
      const account = await AccountService.current(context);
      PrivacyConsent.assertBusinessAllowed();
      const result = await new JobRunner(store, new NativeJobRuntime(context, store, account,
        new HdcDeviceBridge(context, saved?.installTarget?DeviceInstallTarget.parse(saved.installTarget):undefined))).run(id);
      if (result.stage === InstallStage.INSTALLED || result.stage === InstallStage.SKIPPED) {
        try {
          if ((result.stagedTicket ?? '').length > 0 &&
            await new HdcDeviceBridge(context,result.installTarget?DeviceInstallTarget.parse(result.installTarget):undefined).discardStaged(result.stagedTicket)) {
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
