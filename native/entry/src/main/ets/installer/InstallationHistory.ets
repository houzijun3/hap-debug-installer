import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo, hash } from '@kit.CoreFileKit';
import { InstallJob, InstallStage } from '../jobs/InstallJob';
import { JobStore } from '../jobs/JobStore';
import { InstalledSigningExpiry } from '../jobs/InstalledSigningExpiry';
import { PackageArchive } from '../jobs/PackageArchive';
import { InstalledSigningIdentity } from '../jobs/InstalledAppRegistry';
import { StorageBudget } from '../jobs/StorageBudget';
import { LocalBundles } from '../jobs/LocalBundles';
import { HistoryIcons } from './HistoryIcons';
import { AccountService } from '../data/AccountService';

export class InstallationEvent {
  at: number = 0;
  versionName: string = '';
  renewal: boolean = false;
}
export class InstallationRecord {
  permissions?: string[];
  bundleName: string = '';
  name: string = '';
  mainAbility: string = '';
  versionCode: number = 0;
  versionName: string = '';
  account: string = '';
  originalPath: string = '';
  sha256: string = '';
  autoRenew: boolean = false;
  expiresAt: number = 0;
  installedAt: number = 0;
  fingerprint: string = '';
  events: InstallationEvent[] = [];
  pendingJobId: string = '';
  lastError: string = '';
  retryAfter: number = 0;
}

/** Separate durable original packages from disposable install-job working files. */
export class InstallationHistory {
  private static tail: Promise<void> = Promise.resolve();
  private static async serial<T>(body: () => Promise<T>): Promise<T> {
    const previous = InstallationHistory.tail;
    let release: () => void = () => {};
    InstallationHistory.tail = new Promise<void>((resolve) => { release = resolve; });
    await previous;
    try { return await body(); } finally { release(); }
  }
  static async list(context: common.UIAbilityContext): Promise<InstallationRecord[]> {
    const store = await preferences.getPreferences(context, 'hap-install-history');
    const rows = JSON.parse(await store.get('records', '[]') as string) as InstallationRecord[];
    if (!Array.isArray(rows)) throw new Error('安装历史格式无效');
    for (const row of rows) {
      if (LocalBundles.isSelfBundle(row.bundleName)) row.name = 'HAP调测安装器';
      row.events = row.events.filter((event: InstallationEvent) => event.versionName === row.versionName);
    }
    return rows.filter((row: InstallationRecord) => /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$/.test(row.bundleName));
  }
  private static async save(context: common.UIAbilityContext, rows: InstallationRecord[]): Promise<void> {
    const store = await preferences.getPreferences(context, 'hap-install-history');
    if (rows.some((row: InstallationRecord) => LocalBundles.isSelfBundle(row.bundleName))) {
      await store.put('selfRemoved', false);
    }
    await store.put('records', JSON.stringify(rows));
    await store.flush();
    AppStorage.setOrCreate<number>('installationHistoryRevision', (AppStorage.get<number>('installationHistoryRevision') ?? 0) + 1);
  }
  static async update(context: common.UIAbilityContext, row: InstallationRecord): Promise<void> {
    await InstallationHistory.serial(async () => {
      const rows = await InstallationHistory.list(context);
      const index = rows.findIndex((item: InstallationRecord) => item.bundleName === row.bundleName);
      const previous = rows[index];
      if (previous && previous.versionCode !== row.versionCode) row.events = [];
      if (index >= 0) rows[index] = row; else rows.unshift(row);
      await InstallationHistory.save(context, rows);
      if (previous && previous.versionCode !== row.versionCode) HistoryIcons.remove(context, previous.bundleName, previous.versionCode);
      if (previous?.originalPath && previous.originalPath !== row.originalPath) {
        await InstallationHistory.removeUnused(context, previous, rows);
      }
    });
  }
  static defaultRetention(context: common.UIAbilityContext): boolean {
    return preferences.getPreferencesSync(context, { name: 'installer-display' }).getSync('retainAndRenew', false) === true;
  }
  static async setDefaultRetention(context: common.UIAbilityContext, enabled: boolean): Promise<void> {
    const store = preferences.getPreferencesSync(context, { name: 'installer-display' });
    const previous = store.getSync('retainAndRenew', false);
    store.putSync('retainAndRenew', enabled);
    try { await store.flush(); }
    catch (error) {
      // A failed flush still leaves the new preference visible to readers in this process.
      if (store.getSync('retainAndRenew', false) === enabled) store.putSync('retainAndRenew', previous);
      throw error as Error;
    }
  }
  static async selfRemoved(context: common.UIAbilityContext): Promise<boolean> {
    const store = await preferences.getPreferences(context, 'hap-install-history');
    return await store.get('selfRemoved', false) === true;
  }
  static async remove(context: common.UIAbilityContext, expected: InstallationRecord, manual: boolean = false): Promise<void> {
    await InstallationHistory.serial(async () => {
      const rows = await InstallationHistory.list(context);
      const row = rows.find((item: InstallationRecord) => item.bundleName === expected.bundleName);
      if (!row || row.installedAt !== expected.installedAt || row.sha256 !== expected.sha256 ||
        row.fingerprint !== expected.fingerprint || row.account !== expected.account || row.versionCode !== expected.versionCode ||
        row.pendingJobId !== expected.pendingJobId || row.autoRenew !== expected.autoRenew || row.originalPath !== expected.originalPath) {
        if (manual) throw new Error('安装记录已更新，请重新确认');
        return;
      }
      if (LocalBundles.isSelfBundle(row.bundleName)) {
        if (!manual) return;
        const store = await preferences.getPreferences(context, 'hap-install-history');
        await store.put('selfRemoved', true);
      }
      const remaining = rows.filter((item: InstallationRecord) => item.bundleName !== row.bundleName);
      await InstallationHistory.removeUnused(context, row, remaining);
      await InstallationHistory.save(context, remaining);
      HistoryIcons.remove(context, row.bundleName, row.versionCode);
    });
  }
  /** Late results must never overwrite a replacement install or a user's changes. */
  static async setRenewalState(context: common.UIAbilityContext, expected: InstallationRecord,
    pending: string, message: string, retry: number, expiry: number = expected.expiresAt): Promise<void> {
    await InstallationHistory.serial(async () => {
      const rows = await InstallationHistory.list(context);
      const row = rows.find((item: InstallationRecord) => item.bundleName === expected.bundleName);
      if (!row || row.pendingJobId !== expected.pendingJobId || row.versionCode !== expected.versionCode ||
        row.installedAt !== expected.installedAt || row.fingerprint !== expected.fingerprint ||
        row.sha256 !== expected.sha256 || row.account !== expected.account || row.autoRenew !== expected.autoRenew ||
        row.originalPath !== expected.originalPath || row.expiresAt !== expected.expiresAt) {
        throw new Error('安装记录已更新，请重新确认');
      }
      row.pendingJobId = pending; row.lastError = message; row.retryAfter = retry; row.expiresAt = expiry;
      await InstallationHistory.save(context, rows);
    });
  }

  static async setAutoRenew(context: common.UIAbilityContext, expected: InstallationRecord, enabled: boolean): Promise<void> {
    await InstallationHistory.serial(async () => {
      const rows = await InstallationHistory.list(context);
      const row = rows.find((item: InstallationRecord) => item.bundleName === expected.bundleName);
      if (!row || row.pendingJobId || row.installedAt !== expected.installedAt || row.sha256 !== expected.sha256 ||
        row.account !== expected.account || row.fingerprint !== expected.fingerprint) {
        throw new Error('安装记录已更新，请重新确认');
      }
      row.autoRenew = enabled;
      row.retryAfter = 0;
      if (!enabled) row.lastError = '';
      await InstallationHistory.save(context, rows);
    });
  }

  /** Clear a failed renewal receipt without deleting the installation history or retained package. */
  static async clearRenewalFailure(context: common.UIAbilityContext, expected: InstallationRecord,
    clearPending: boolean = false): Promise<void> {
    await InstallationHistory.serial(async () => {
      const rows = await InstallationHistory.list(context);
      const row = rows.find((item: InstallationRecord) => item.bundleName === expected.bundleName);
      if (!row || row.versionCode !== expected.versionCode || row.installedAt !== expected.installedAt ||
        row.fingerprint !== expected.fingerprint || row.sha256 !== expected.sha256 ||
        row.account !== expected.account || row.autoRenew !== expected.autoRenew ||
        row.originalPath !== expected.originalPath || row.pendingJobId !== expected.pendingJobId) {
        throw new Error('安装记录已更新，请重新确认');
      }
      if (!clearPending && row.pendingJobId) throw new Error('请先核对当前续签任务');
      row.lastError = '';
      row.retryAfter = 0;
      if (clearPending) row.pendingJobId = '';
      await InstallationHistory.save(context, rows);
    });
  }
  static async archive(context: common.UIAbilityContext, source: string, digest: string): Promise<string> {
    if (!/^[a-f0-9]{64}$/.test(digest) || (await hash.hash(source, 'sha256')).toLowerCase() !== digest) {
      throw new Error('原始安装包摘要不匹配');
    }
    const dir = context.filesDir + '/retained-haps';
    if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
    const destination = dir + '/' + digest + (/\.app$/i.test(source) ? '.app' : '.hap');
    if (fileIo.accessSync(destination) && (await hash.hash(destination, 'sha256')).toLowerCase() === digest) return destination;
    await StorageBudget.require(context.filesDir, fileIo.statSync(source).size);
    const part = destination + '.part';
    try {
      await fileIo.copyFile(source, part);
      if ((await hash.hash(part, 'sha256')).toLowerCase() !== digest) throw new Error('原包复制校验失败');
      fileIo.renameSync(part, destination);
      return destination;
    } finally { if (fileIo.accessSync(part)) fileIo.unlinkSync(part); }
  }
  static async validOriginal(context: common.UIAbilityContext, row: InstallationRecord): Promise<boolean> {
    const path = context.filesDir + '/retained-haps/' + row.sha256;
    if (!/^[a-f0-9]{64}$/.test(row.sha256) ||
      (row.originalPath !== path + '.hap' && row.originalPath !== path + '.app')) return false;
    try { return (await hash.hash(row.originalPath, 'sha256')).toLowerCase() === row.sha256; }
    catch (_) { return false; }
  }
  static async baseline(context: common.UIAbilityContext, bundle: string, state: InstalledSigningIdentity): Promise<string[] | undefined> {
    if (state.requested !== undefined) return state.requested;
    if (!state.fingerprint || !state.updateTime || !state.versionCode) return undefined;
    const row = (await InstallationHistory.list(context)).find((item: InstallationRecord) =>
      item.bundleName === bundle && item.versionCode === state.versionCode &&
      item.fingerprint === state.fingerprint && item.installedAt === state.updateTime);
    if (!row) return undefined;
    if (Array.isArray(row.permissions) && row.permissions.every((key: string) => typeof key === 'string')) return row.permissions;
    if (!await InstallationHistory.validOriginal(context, row)) return undefined;
    try { return await PackageArchive.permissions(row.originalPath); }
    finally { PackageArchive.release(row.originalPath); }
  }
  static async installed(context: common.UIAbilityContext, job: InstallJob, keep?: boolean): Promise<InstallationRecord> {
    if (job.stage !== InstallStage.INSTALLED) throw new Error('安装结果尚未确认');
    const own = LocalBundles.isSelfBundle(job.bundleName);
    const account = await AccountService.current(context);
    let result = new InstallationRecord();
    await InstallationHistory.serial(async () => {
      const rows = await InstallationHistory.list(context);
      const old = rows.find((item: InstallationRecord) => item.bundleName === job.bundleName);
      const previous = old && (old.versionCode !== job.versionCode || job.renewalRequestedAt > 0) ? old : undefined;
      const retained = own || (keep ?? (previous ? !!previous.originalPath : InstallationHistory.defaultRetention(context)));
      const archive = retained ? await InstallationHistory.archive(context, job.cachePath, job.expectedSha256) : '';
      result.bundleName = job.bundleName;
      result.name = own ? 'HAP调测安装器' : job.renewalRequestedAt > 0 && old ? old.name : job.assetName.replace(/\.(hap|app)$/i, '');
      result.mainAbility = job.mainAbility || old?.mainAbility || '';
      result.versionCode = job.versionCode; result.versionName = job.versionName;
      result.account = account ? JSON.stringify([account.userId, account.teamId]) : '';
      result.originalPath = archive; result.sha256 = retained ? job.expectedSha256 : '';
      result.autoRenew = previous?.autoRenew ?? retained;
      result.expiresAt = await InstalledSigningExpiry.read(job.bundleName, job.versionCode, [job]);
      if (retained && !result.expiresAt) result.lastError = '请核对授权有效期';
      try {
        if (job.expectedSha256 && (await hash.hash(job.cachePath, 'sha256')).toLowerCase() === job.expectedSha256) {
          await HistoryIcons.capture(context, job.bundleName, job.versionCode, job.cachePath, job.renewalRequestedAt > 0)
            .catch(() => {});
          if (job.installedFingerprint && job.installedUpdateTime) {
            result.permissions = await PackageArchive.permissions(job.cachePath);
          }
        }
      } catch (_) { /* Keep the installation receipt even if the source is no longer available. */ }
      result.installedAt = job.installedUpdateTime; result.fingerprint = job.installedFingerprint;
      const event = new InstallationEvent(); event.at = job.installedUpdateTime || Date.now();
      event.versionName = job.versionName; event.renewal = job.renewalRequestedAt > 0;
      result.events = old && old.versionCode === job.versionCode ? old.events : [];
      if (!result.events.some((item: InstallationEvent) => item.at === event.at)) result.events.push(event);
      const next = rows.filter((item: InstallationRecord) => item.bundleName !== job.bundleName);
      next.unshift(result);
      await InstallationHistory.save(context, next);
      if (old && old.versionCode !== result.versionCode) HistoryIcons.remove(context, old.bundleName, old.versionCode);
      if (old?.originalPath && old.originalPath !== archive) await InstallationHistory.removeUnused(context, old, next);
    });
    const store = await JobStore.open(context);
    await store.pruneCompleted(context, job.id);
    return result;
  }
  private static async removeUnused(context: common.UIAbilityContext, row: InstallationRecord,
    rows: InstallationRecord[]): Promise<void> {
    if (rows.some((item: InstallationRecord) => item.originalPath === row.originalPath)) return;
    const path = context.filesDir + '/retained-haps/' + row.sha256;
    if (!/^[a-f0-9]{64}$/.test(row.sha256) ||
      (row.originalPath !== path + '.hap' && row.originalPath !== path + '.app')) return;
    if (fileIo.accessSync(row.originalPath)) fileIo.unlinkSync(row.originalPath);
  }
  static async forgetOriginal(context: common.UIAbilityContext, bundleName: string): Promise<void> {
    await InstallationHistory.serial(async () => {
      const rows = await InstallationHistory.list(context);
      const row = rows.find((item: InstallationRecord) => item.bundleName === bundleName);
      if (!row) return;
      if (row.pendingJobId) throw new Error('请等待当前续签任务结束');
      const previous = JSON.parse(JSON.stringify(row)) as InstallationRecord;
      row.originalPath = ''; row.sha256 = ''; row.autoRenew = false;
      await InstallationHistory.save(context, rows);
      await InstallationHistory.removeUnused(context, previous, rows);
    });
  }
}
