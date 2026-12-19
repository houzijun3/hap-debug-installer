import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { InstallationHistory, InstallationRecord } from './InstallationHistory';
import { RenewalPolicy, RenewalProof } from './RenewalPolicy';
import { InstallRequests } from './InstallRequests';
import { SelfRenewal } from './SelfRenewal';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { CERTIFICATE_FULL, cleanFailure, isCertificateLimit } from '../data/CertificateQuota';
import { InstalledSigningExpiry } from '../jobs/InstalledSigningExpiry';
import { SelfInstallRecovery } from '../jobs/SelfInstallRecovery';
import { AccountService } from '../data/AccountService';
import { BackgroundInstallTask } from '../jobs/BackgroundInstallTask';
import { HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { InstallCoordinator } from '../jobs/InstallCoordinator';
import { InstallJob, InstallStage } from '../jobs/InstallJob';
import { JobStore } from '../jobs/JobStore';
import { LocalImport } from '../jobs/LocalImport';

export class RenewalService {
  private static pending: Promise<void> | undefined;
  private static holds: Set<string> = new Set();
  static hold(owner: string): void { RenewalService.holds.add(owner); }
  static release(owner: string): void { RenewalService.holds.delete(owner); }
  static paused(): boolean { return RenewalService.holds.size > 0 || InstallRequests.pending() || InstallRequests.localPending(); }
  static busy(): boolean { return RenewalService.pending !== undefined; }
  static async waitForCurrent(): Promise<void> { await RenewalService.pending; }
  static async updates(work: () => Promise<void>): Promise<void> {
    await RenewalService.waitForCurrent();
    if (RenewalService.paused() || RenewalService.pending) throw new Error('请先完成当前安装');
    RenewalService.pending = work().finally(() => { RenewalService.pending = undefined; });
    await RenewalService.pending;
  }
  static run(context: common.UIAbilityContext, forcedBundle: string = ''): Promise<void> {
    if (forcedBundle && (RenewalService.pending || RenewalService.paused())) {
      return Promise.reject(new Error('请等待当前安装任务完成'));
    }
    if (RenewalService.pending) return RenewalService.pending;
    RenewalService.pending = RenewalService.runLocked(context, forcedBundle)
      .finally(() => { RenewalService.pending = undefined; });
    return RenewalService.pending;
  }
  private static matches(row: InstallationRecord, job: InstallJob): boolean {
    return job.bundleName === row.bundleName && job.versionCode === row.versionCode &&
      job.expectedSha256 === row.sha256 && job.renewalRequestedAt > 0 && !job.installTarget;
  }

  private static submitted(job: InstallJob): boolean {
    return job.stage === InstallStage.INSTALLING || job.stage === InstallStage.INSTALLED ||
      job.renewalInstallBaseline > 0 || job.installedUpdateTime > 0 || !!job.stagedTicket ||
      (job.stageHistory ?? []).some(mark => mark.stage === InstallStage.INSTALLING);
  }

  /** Retire the disposable job first. A crash between writes is repaired on the next launch. */
  private static async unlockFailure(context: common.UIAbilityContext, store: JobStore,
    row: InstallationRecord, job: InstallJob): Promise<boolean> {
    if (!RenewalService.matches(row, job) || job.id !== row.pendingJobId ||
      job.sourceUrl !== 'local' || RenewalService.submitted(job)) return false;
    const quota = job.stage === InstallStage.WAITING_CERTIFICATE || isCertificateLimit(job.lastError || row.lastError);
    if (!quota && job.stage !== InstallStage.TERMINAL_ERROR && job.stage !== InstallStage.SKIPPED &&
      !(job.lastError && [InstallStage.RETRYABLE_ERROR, InstallStage.WAITING_ACCOUNT,
        InstallStage.WAITING_NETWORK, InstallStage.WAITING_DEVICE, InstallStage.WAITING_CONFIRMATION,
        InstallStage.WAITING_COMPATIBILITY].includes(job.stage))) return false;
    const message = quota ? CERTIFICATE_FULL : cleanFailure(job.lastError || job.skipReason || '续签失败，请重试');
    if (quota) {
      const account = await AccountService.current(context);
      if (!account || row.account !== JSON.stringify([account.userId, account.teamId])) return false;
      await SigningIdentityRecovery.rememberLimit(context, account);
    }
    job.stage = InstallStage.TERMINAL_ERROR;
    job.lastError = message;
    await store.save(job);
    await InstallationHistory.setRenewalState(context, row, '', message, Date.now() / 1000 + 3600);
    if (row.bundleName === SelfRenewal.BUNDLE) AppStorage.setOrCreate<string>('selfStatus', message);
    // The retained original has its own immutable archive, separate from this job's copy.
    await store.forget(job.id).catch(() => {});
    return true;
  }

  static async recoverFailures(context: common.UIAbilityContext): Promise<void> {
    if (RenewalService.busy() || RenewalService.paused()) return;
    await RenewalService.updates(async () => {
      const store = await JobStore.open(context);
      for (const row of await InstallationHistory.list(context)) {
        if (!row.pendingJobId) continue;
        const job = await store.get(row.pendingJobId);
        if (job) await RenewalService.unlockFailure(context, store, row, job);
      }
    });
  }

  static async checkExpiry(context: common.UIAbilityContext, row: InstallationRecord): Promise<void> {
    await RenewalService.updates(async () => {
      if (row.pendingJobId) throw new Error('请先核对上次续签结果');
      const store = await JobStore.open(context);
      const current = await new HdcDeviceBridge(context).installedSigningIdentity(row.bundleName);
      if (!current || current.versionCode !== row.versionCode || current.updateTime !== row.installedAt ||
        !row.fingerprint || current.fingerprint !== row.fingerprint) throw new Error('暂时无法核实安装身份');
      const expiry = await InstalledSigningExpiry.read(row.bundleName, row.versionCode, await store.listAll(), current);
      if (!expiry) throw new Error('未找到当前版本的授权记录');
      const message = isCertificateLimit(row.lastError) ? CERTIFICATE_FULL : '';
      await InstallationHistory.setRenewalState(context, row, '', message, row.retryAfter, expiry);
      if (row.bundleName === SelfRenewal.BUNDLE) {
        AppStorage.setOrCreate<string>('selfStatus', message || (row.autoRenew ? '自身续签已就绪' : '自动续签已关闭'));
      }
    });
  }

  private static async runLocked(context: common.UIAbilityContext, forcedBundle: string): Promise<void> {
    if (RenewalService.paused()) return;
    await InstallCoordinator.recovered(context);
    const account = await AccountService.current(context);
    if (!account && forcedBundle) throw new Error('请先登录华为开发者账号');
    if (!account && !HdcDeviceBridge.deviceLinked()) return;
    const store = await JobStore.open(context);
    const records = await InstallationHistory.list(context);
    records.sort((a: InstallationRecord, b: InstallationRecord) =>
      Number(a.bundleName === SelfRenewal.BUNDLE) - Number(b.bundleName === SelfRenewal.BUNDLE));
    for (const snapshot of records) {
      if (RenewalService.paused()) break;
      if (forcedBundle && snapshot.bundleName !== forcedBundle) continue;
      const liveAccount = await AccountService.current(context);
      if (liveAccount?.userId !== account?.userId || liveAccount?.teamId !== account?.teamId) break;
      // Never revive a deleted source or an opt-out while awaiting an earlier job.
      const row = (await InstallationHistory.list(context)).find((item: InstallationRecord) => item.bundleName === snapshot.bundleName);
      if (!row || row.sha256 !== snapshot.sha256) continue;
      const bridge = new HdcDeviceBridge(context);
      if (!await bridge.connected()) {
        if (forcedBundle) throw new Error('请先连接本机无线调试');
        break;
      }
      // A missing certificate or failed query is not proof of removal. installedState
      // only returns zero after checking a complete, successful bundle list.
      const current = account ? await bridge.installedSigningIdentity(row.bundleName).catch(() => undefined) : undefined;
      if (row.bundleName !== SelfRenewal.BUNDLE) {
        const state = current ?? await bridge.installedState(row.bundleName).catch(() => undefined);
        if (RenewalService.paused()) break;
        if (state && (state.versionCode === 0 || state.versionCode > row.versionCode)) {
          await InstallationHistory.remove(context, row);
          if (forcedBundle) throw new Error('应用已卸载或升级，已清理旧版本记录');
          continue;
        }
        if (!current) {
          if (forcedBundle) throw new Error('无法核实本机安装身份，请稍后重试');
          continue;
        }
      }
      if (!account || (!row.autoRenew && row.bundleName !== forcedBundle)) continue;
      const proof = new RenewalProof(); proof.enabled = row.autoRenew;
      proof.account = row.account; proof.currentAccount = JSON.stringify([account.userId, account.teamId]);
      proof.version = row.versionCode; proof.installedVersion = current?.versionCode ?? 0;
      proof.installedAt = row.installedAt; proof.currentInstalledAt = current?.updateTime ?? 0;
      proof.fingerprint = row.fingerprint; proof.currentFingerprint = current?.fingerprint ?? '';
      proof.expiresAt = row.expiresAt; proof.retryAfter = row.retryAfter;
      const manual = row.bundleName === forcedBundle;
      if (manual) { proof.enabled = true; proof.retryAfter = 0; proof.expiresAt = 1; }
      // A saved pending submission can be reconciled even after the real install changed its baseline.
      const pending = row.pendingJobId ? await store.get(row.pendingJobId) : undefined;
      if (row.pendingJobId && !pending) {
        if (manual) throw new Error('缺少上次续签记录，原应用已保留');
        continue;
      }
      if (pending && await RenewalService.unlockFailure(context, store, row, pending)) continue;
      if (pending && pending.stage !== InstallStage.INSTALLED && RenewalService.submitted(pending)) {
        if (!RenewalService.matches(row, pending) || proof.account !== proof.currentAccount ||
          !current || pending.renewalInstallBaseline !== row.installedAt ||
          !await SelfInstallRecovery.confirmed(pending, current)) {
          if (manual) throw new Error('上次续签结果尚未确认，原应用已保留');
          continue;
        }
        pending.stage = InstallStage.INSTALLED; pending.lastError = ''; pending.reinstallRequired = false;
        pending.installedUpdateTime = current.updateTime; pending.installedFingerprint = current.fingerprint;
        pending.authorizationExpiresAt = pending.renewalExpiresAt;
        await store.save(pending);
      }
      const completed = pending?.stage === InstallStage.INSTALLED;
      let reason = RenewalPolicy.reason(proof, Date.now() / 1000);
      if (pending) {
        if (!RenewalService.matches(row, pending)) {
          reason = '待处理任务与原包不一致';
        } else if (completed && proof.account === proof.currentAccount && current &&
          current.versionCode === row.versionCode && current.updateTime > row.installedAt &&
          current.updateTime === pending.installedUpdateTime && current.fingerprint &&
          current.fingerprint === pending.installedFingerprint) {
          reason = '';
        } else if (completed) reason = '无法确认上次续签结果';
      }
      if (reason) {
        if (manual) throw new Error(reason + '，原应用已保留');
        continue;
      }
      if (!manual && !pending && isCertificateLimit(row.lastError) &&
        await SigningIdentityRecovery.unchangedLimit(context, account).catch(() => true)) continue;
      if (!await InstallationHistory.validOriginal(context, row)) {
        row.lastError = '保留的原包缺失或摘要不匹配，已暂停续签'; row.autoRenew = false;
        await InstallationHistory.update(context, row); continue;
      }
      if (RenewalService.paused()) break;
      await BackgroundInstallTask.acquire('renewal-batch');
      const task = RenewalService.renew(context, row, pending, manual);
      try { await task; }
      finally {
        await BackgroundInstallTask.release('renewal-batch');
      }
    }
  }
  private static async renew(context: common.UIAbilityContext, row: InstallationRecord, pending: InstallJob | undefined, manual: boolean): Promise<void> {
    const store = await JobStore.open(context);
    try {
      let job = pending;
      if (!job) {
        const previews = await LocalImport.previewsFromUri(context, fileUri.getUriFromPath(row.originalPath));
        try {
          if (previews.length !== 1 || previews[0].bundleName !== row.bundleName || previews[0].versionCode !== row.versionCode) {
            throw new Error('续签原包身份不一致');
          }
          job = await LocalImport.commitPreview(context, store, previews[0], true, '');
        } finally { previews.forEach((preview: InstallJob) => LocalImport.discardPreview(context, preview)); }
        job.renewalPreviousExpiry = row.expiresAt;
        await store.save(job);
        await InstallationHistory.setRenewalState(context, row, job.id, '', 0);
        row.pendingJobId = job.id; row.lastError = '';
      }
      if (job.stage !== InstallStage.INSTALLED) {
        const account = await AccountService.current(context);
        if (!account || row.account !== JSON.stringify([account.userId, account.teamId])) throw new Error('签名账号已变化');
        if (RenewalService.paused()) return;
        if (manual && !pending) await SigningIdentityRecovery.retryCertificate(context, account);
        job = await InstallCoordinator.run(context, job.id);
        if (await RenewalService.unlockFailure(context, store, row, job)) return;
      }
      if (job.stage !== InstallStage.INSTALLED) throw new Error(job.lastError || '续签未完成，等待下次恢复');
      await InstallationHistory.installed(context, job, true);
    } catch (error) {
      await InstallationHistory.setRenewalState(context, row, row.pendingJobId,
        cleanFailure(String(error)), Date.now() / 1000 + 3600);
    }
  }
}
