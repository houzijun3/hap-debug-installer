import { TaskHandle, TaskRegistry, TaskOwner } from '../jobs/TaskRegistry';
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
  private static work: Set<Promise<void>> = new Set();
  static paused(): boolean {
    return RenewalService.holds.size > 0 || InstallRequests.pending() || InstallRequests.localPending();
  }
  static exclusive(): boolean {
    return Array.from(RenewalService.holds).some((key: string) => !key.startsWith('interactive-') && key !== 'file-picker');
  }
  static busy(): boolean { return !!RenewalService.pending || RenewalService.work.size > 0; }
  static async waitForCurrent(): Promise<void> {
    const entries = Array.from(RenewalService.work);
    if (RenewalService.pending) entries.push(RenewalService.pending);
    await Promise.all(entries.map((entry: Promise<void>) => entry.catch(() => {})));
  }
  static async updates(work: () => Promise<void>): Promise<void> {
    if (RenewalService.exclusive()) throw new Error('签名身份正在调整，请稍后重试');
    const task = HdcDeviceBridge.withHostWork(work);
    RenewalService.work.add(task);
    try { await task; } finally { RenewalService.work.delete(task); }
  }
  static async checkResult(context: common.UIAbilityContext, bundle: string): Promise<void> {
    await RenewalService.updates(async () => {
      const row = (await InstallationHistory.list(context)).find((item: InstallationRecord) => item.bundleName === bundle);
      if (!row?.pendingJobId) throw new Error('没有待核对的续签记录');
      const account = await AccountService.current(context);
      const store = await JobStore.open(context);
      const job = await store.get(row.pendingJobId);
      if (!account || row.account !== JSON.stringify([account.userId, account.teamId]) ||
        !job || !RenewalService.matches(row, job) || !RenewalService.submitted(job)) {
        throw new Error('上次续签尚未提交或身份已变化，原应用已保留');
      }
      const current = await new HdcDeviceBridge(context).installedSigningIdentity(bundle);
      if (!current || current.versionCode !== row.versionCode || current.updateTime <= row.installedAt ||
        job.renewalInstallBaseline !== row.installedAt ||
        (job.installedUpdateTime > 0 && job.installedUpdateTime !== current.updateTime) ||
        (job.installedFingerprint && job.installedFingerprint !== current.fingerprint) ||
        !await SelfInstallRecovery.confirmed(job, current)) {
        throw new Error('上次续签结果尚未确认，原应用已保留');
      }
      const active = await AccountService.current(context);
      if (active?.userId !== account.userId || active?.teamId !== account.teamId) throw new Error('签名账号已变化');
      job.stage = InstallStage.INSTALLED; job.lastError = ''; job.reinstallRequired = false;
      job.installedUpdateTime = current.updateTime; job.installedFingerprint = current.fingerprint;
      job.authorizationExpiresAt = job.renewalExpiresAt;
      await store.save(job);
      await InstallationHistory.installed(context, job, true);
    });
  }

  /**
   * Clear a pending renewal only after its job has been checked and proven to be
   * missing or terminal before submission. Submitted installs remain protected.
   */
  static async clearUnrecoverable(context: common.UIAbilityContext, bundle: string,
    expected: InstallationRecord): Promise<void> {
    await RenewalService.updates(async () => {
      const row = (await InstallationHistory.list(context)).find((item: InstallationRecord) => item.bundleName === bundle);
      if (!row) throw new Error('请先安装并保留原包');
      if (row.versionCode !== expected.versionCode || row.installedAt !== expected.installedAt ||
        row.fingerprint !== expected.fingerprint || row.sha256 !== expected.sha256 ||
        row.account !== expected.account || row.autoRenew !== expected.autoRenew ||
        row.originalPath !== expected.originalPath || row.pendingJobId !== expected.pendingJobId) {
        throw new Error('安装记录已更新，请重新确认');
      }
      if (!row.pendingJobId) {
        await InstallationHistory.clearRenewalFailure(context, row);
        return;
      }
      const store = await JobStore.open(context);
      const job = await store.get(row.pendingJobId);
      if (!job) {
        await InstallationHistory.clearRenewalFailure(context, row, true);
        return;
      }
      if (RenewalService.submitted(job)) throw new Error('上次续签任务仍可能恢复，请稍后核对');
      const clearable = job.stage === InstallStage.TERMINAL_ERROR || job.stage === InstallStage.SKIPPED ||
        (!!job.lastError && [InstallStage.RETRYABLE_ERROR, InstallStage.WAITING_ACCOUNT,
          InstallStage.WAITING_NETWORK, InstallStage.WAITING_DEVICE, InstallStage.WAITING_CONFIRMATION,
          InstallStage.WAITING_COMPATIBILITY].includes(job.stage));
      if (!clearable) throw new Error('续签任务状态未确认，暂时无法清除');
      await store.forget(job.id).catch(() => {});
      await InstallationHistory.clearRenewalFailure(context, row, true);
    });
  }

  /** Disable renewal after reconciling any outstanding task. */
  static async disableAutoRenew(context: common.UIAbilityContext, expected: InstallationRecord): Promise<void> {
    const current = (await InstallationHistory.list(context)).find((item: InstallationRecord) =>
      item.bundleName === expected.bundleName);
    if (!current) throw new Error('安装记录已移除，请重新打开');
    if (current.pendingJobId) {
      try {
        await RenewalService.checkResult(context, current.bundleName);
      } catch (_) {
        await RenewalService.clearUnrecoverable(context, current.bundleName, current);
      }
    }
    const latest = (await InstallationHistory.list(context)).find((item: InstallationRecord) =>
      item.bundleName === expected.bundleName);
    if (!latest) throw new Error('安装记录已移除，请重新打开');
    if (latest.pendingJobId) throw new Error('上次续签仍在处理中，请稍后核对');
    await InstallationHistory.setAutoRenew(context, latest, false);
  }

  static run(context: common.UIAbilityContext, owner?: TaskOwner, updates?: Promise<void>): Promise<void> {
    if (RenewalService.pending) return RenewalService.pending;
    RenewalService.pending = HdcDeviceBridge.withHostWork(() => RenewalService.runLocked(context, owner, updates))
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
        const lease = TaskRegistry.begin('app:' + row.bundleName);
        if (!lease) continue;
        try {
          const job = await store.get(row.pendingJobId);
          if (job) await RenewalService.unlockFailure(context, store, row, job);
        } finally { lease.finish(); }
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

  private static async runLocked(context: common.UIAbilityContext, owner?: TaskOwner, updates?: Promise<void>): Promise<void> {
    if (RenewalService.paused()) return;
    await InstallCoordinator.recovered(context);
    const account = await AccountService.current(context);
    if (!account && !HdcDeviceBridge.deviceLinked()) return;
    const store = await JobStore.open(context);
    const records = await InstallationHistory.list(context);
    let leaves = account ? await SigningIdentityRecovery.rotatedLeaves(context, account) : [];
    records.sort((a: InstallationRecord, b: InstallationRecord) =>
      Number(a.bundleName === SelfRenewal.BUNDLE) - Number(b.bundleName === SelfRenewal.BUNDLE));
    // Renew unrelated apps while updates are running. Re-read overlapping records afterwards.
    const deferred: InstallationRecord[] = [];
    const ready = records.filter((record: InstallationRecord) => {
      if (!updates || (!TaskRegistry.get('app:' + record.bundleName) && record.bundleName !== SelfRenewal.BUNDLE)) return true;
      deferred.push(record);
      return false;
    });
    const queue = ready.concat(deferred);
    for (let pos = 0; pos < queue.length; pos++) {
      const snapshot = queue[pos];
      if (snapshot === deferred[0]) await updates;
      if (owner?.stopped) break;
      const lease = TaskRegistry.begin('app:' + snapshot.bundleName, owner);
      if (!lease) continue;
      try {
        if (owner?.stopped || RenewalService.paused()) break;
        const liveAccount = await AccountService.current(context);
        if (liveAccount?.userId !== account?.userId || liveAccount?.teamId !== account?.teamId) break;
        // Never revive a deleted source or an opt-out while awaiting an earlier job.
        const row = (await InstallationHistory.list(context)).find((item: InstallationRecord) => item.bundleName === snapshot.bundleName);
        if (!row || row.sha256 !== snapshot.sha256) continue;
        const bridge = new HdcDeviceBridge(context);
        if (!await bridge.connected()) {
          break;
        }
        // A missing certificate or failed query is not proof of removal. installedState
        // only returns zero after checking a complete, successful bundle list.
        const current = account ? await bridge.installedSigningIdentity(row.bundleName).catch(() => undefined) : undefined;
        if (row.bundleName !== SelfRenewal.BUNDLE) {
          const state = current ?? await bridge.installedState(row.bundleName).catch(() => undefined);
          if (owner?.stopped || RenewalService.paused()) break;
          if (state && (state.versionCode === 0 || state.versionCode > row.versionCode)) {
            await InstallationHistory.remove(context, row);
            continue;
          }
          if (!current) {
            continue;
          }
        }
        if (!account || !row.autoRenew) continue;
        const proof = new RenewalProof(); proof.enabled = row.autoRenew;
        proof.account = row.account; proof.currentAccount = JSON.stringify([account.userId, account.teamId]);
        proof.version = row.versionCode; proof.installedVersion = current?.versionCode ?? 0;
        proof.installedAt = row.installedAt; proof.currentInstalledAt = current?.updateTime ?? 0;
        proof.fingerprint = row.fingerprint; proof.currentFingerprint = current?.fingerprint ?? '';
        proof.expiresAt = row.expiresAt; proof.retryAfter = row.retryAfter;
        proof.developer = account.developerVerified === true;
        proof.certificateReplaced = leaves.includes(row.fingerprint);
        // A saved pending submission can be reconciled even after the real install changed its baseline.
        const pending = row.pendingJobId ? await store.get(row.pendingJobId) : undefined;
        if (row.pendingJobId && !pending) {
          continue;
        }
        if (pending && await RenewalService.unlockFailure(context, store, row, pending)) continue;
        if (pending && pending.stage !== InstallStage.INSTALLED && RenewalService.submitted(pending)) {
          if (!RenewalService.matches(row, pending) || proof.account !== proof.currentAccount ||
            !current || pending.renewalInstallBaseline !== row.installedAt ||
            !await SelfInstallRecovery.confirmed(pending, current)) {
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
          continue;
        }
        if (!pending && isCertificateLimit(row.lastError) &&
          await SigningIdentityRecovery.unchangedLimit(context, account).catch(() => true)) continue;
        if (!await InstallationHistory.validOriginal(context, row)) {
          row.lastError = '保留的原包缺失或摘要不匹配，已暂停续签'; row.autoRenew = false;
          await InstallationHistory.update(context, row); continue;
        }
        if (owner?.stopped || RenewalService.paused()) break;
        try {
          await BackgroundInstallTask.acquire('renewal-batch');
          if (lease.active()) await RenewalService.renew(context, row, pending, lease);
          const refreshed = await SigningIdentityRecovery.rotatedLeaves(context, account);
          const added = refreshed.filter(fp => !leaves.includes(fp));
          if (added.length) {
            // Revisit only apps already passed before this rotation, ahead of self.
            const revisit = queue.slice(0, pos).filter(item => item.autoRenew && added.includes(item.fingerprint));
            queue.splice(pos + 1, 0, ...revisit);
          }
          leaves = refreshed;
        }
        finally {
          await BackgroundInstallTask.release('renewal-batch');
        }
      } finally { lease.finish(); }
    }
  }
  private static async renew(context: common.UIAbilityContext, row: InstallationRecord, pending: InstallJob | undefined, lease: TaskHandle): Promise<void> {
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
        if (!lease.active() || RenewalService.paused()) return;
        lease.bind(job.id);
        job = await InstallCoordinator.run(context, job.id);
        if (await RenewalService.unlockFailure(context, store, row, job)) return;
      }
      if (job.stage !== InstallStage.INSTALLED) throw new Error(job.lastError || '续签未完成，等待下次恢复');
      await InstallationHistory.installed(context, job, true);
    } catch (error) {
      if (lease.cancelled) return;
      await InstallationHistory.setRenewalState(context, row, row.pendingJobId,
        cleanFailure(String(error)), Date.now() / 1000 + 3600);
    }
  }
}
