import { SelfInstallRecovery } from '../jobs/SelfInstallRecovery';
import { InstalledSigningIdentity } from '../jobs/InstalledAppRegistry';
import { TaskHandle, TaskOwner, TaskRegistry } from '../jobs/TaskRegistry';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileUri, fileIo } from '@kit.CoreFileKit';
import { AccountService } from '../data/AccountService';
import { AppQueryError, HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { InstallDeviceCompatibility } from '../jobs/InstallDeviceCompatibility';
import { InstallJob, InstallStage } from '../jobs/InstallJob';
import { LocalImport } from '../jobs/LocalImport';
import { PackageArchive } from '../jobs/PackageArchive';
import { InstallApproval, InstallCoordinator } from '../jobs/InstallCoordinator';
import { JobStore } from '../jobs/JobStore';
import { JobScheduler } from '../jobs/JobScheduler';
import { InstallationHistory } from '../installer/InstallationHistory';
import { RenewalService } from '../installer/RenewalService';
import { Asset, Policy, Source, PERIOD, SELF_BUNDLE, SELF_REPO } from './Policy';
import { UpdateProgress } from './UpdateProgress';
import { Updates } from './Updates';

export class Candidate {
  source: Source = new Source();
  notes: string = '';
  url: string = '';
  size: number = 0;
  digest: string = '';
  asset: string = '';
  version: number = 0;
  baseline?: string[];
  subscribe: boolean = false;
  warning: string = '';
  job?: InstallJob;
}
export class UpdateFlow {
  static async github(db: Updates, repo: string, preview: boolean, pattern: string = '',
    ui?: UIContext, tag: string = '', filename: string = ''): Promise<Candidate> {
    return TaskRegistry.phase('check', 3, db.task, () =>
      UpdateFlow.resolveRelease(db, repo, preview, pattern, ui, tag, filename));
  }
  private static async resolveRelease(db: Updates, repo: string, preview: boolean, pattern: string,
    ui: UIContext | undefined, tag: string, filename: string): Promise<Candidate> {
    const result = new Candidate();
    const source = result.source;
    source.repo = Policy.repo(repo);
    source.identity = await db.identity(source.repo);
    source.preview = preview;
    const release = await db.release(source.repo, preview, tag);
    source.tag = release.tag_name;
    result.notes = (release.body || '作者未提供更新说明').slice(0, 12000);
    source.notes = result.notes.slice(0, 2000);
    const options = Policy.haps(release);
    let selected = filename ? options.find((a: Asset) => a.name === filename) : Policy.match(options, pattern, source.tag);
    if (!selected && !filename && ui) {
      let offset = 0;
      while (!selected) {
        const page = options.slice(offset, offset + 5);
        const next = offset + page.length < options.length;
        const buttons = page.map((a: Asset): promptAction.Button => {
          return { text: a.name, color: '#397DEB' };
        });
        if (next) buttons.push({ text: '下一页', color: '#397DEB' });
        const choice = await ui.getPromptAction().showActionMenu({ title: '选择要安装的 HAP', buttons: buttons as [promptAction.Button, promptAction.Button?, promptAction.Button?, promptAction.Button?, promptAction.Button?, promptAction.Button?] });
        if (choice.index < 0 || choice.index >= buttons.length) throw new Error('已取消选择');
        selected = page[choice.index];
        offset += page.length;
      }
    }
    if (!selected) throw new Error('请手动选择 HAP 文件');
    source.pattern = Policy.pattern(selected.name, source.tag);
    result.digest = await db.digest(source.repo, release, selected);
    result.size = selected.size;
    result.url = selected.browser_download_url;
    result.asset = selected.name;
    return result;
  }
  static async link(db: Updates, ui: UIContext, url: string, notes: string, digest: string): Promise<Candidate> {
    const host = Policy.https(url);
    const parts = /^https:\/\/github\.com\/([^/]+\/[^/]+)\/releases\/(latest|tag|download)(?:\/([^/?]+))?(?:\/([^/?]+))?\/?(?:\?.*)?$/i.exec(url);
    let item = new Candidate();
    if (parts) {
      if ((parts[2] !== 'latest' && !parts[3]) || (parts[2] === 'download' && !parts[4])) throw new Error('无效的 Release 地址');
      item = await UpdateFlow.github(db, parts[1], parts[2] !== 'latest', '', ui,
        decodeURIComponent(parts[3] || ''), decodeURIComponent(parts[4] || ''));
    } else {
      if (host === 'github.com') throw new Error('请提供 Release 页面或 HAP 附件链接');
      item.url = url;
      item.source.repo = host;
      item.notes = '调用应用提供的说明\n' + (notes || '暂无说明');
    }
    if (digest && item.digest && Policy.sha(digest) !== item.digest) throw new Error('调用方摘要与 GitHub 不一致');
    item.digest = item.digest || Policy.sha(digest);
    return item;
  }
  static async inspect(context: common.UIAbilityContext, item: Candidate, expected: string = '',
    progress?: UpdateProgress, handle?: TaskHandle): Promise<InstallJob> {
    const path = await new Updates(context, handle).download(item.url, item.digest, item.size, progress);
    try {
      return await TaskRegistry.phase('inspect', 2, handle, () => UpdateFlow.parse(context, item, path, expected, handle));
    } finally {
      if (!item.digest && fileIo.accessSync(path)) fileIo.unlinkSync(path);
    }
  }
  private static async parse(context: common.UIAbilityContext, item: Candidate, path: string, expected: string,
    handle?: TaskHandle): Promise<InstallJob> {
    const rows = await LocalImport.previewsFromUri(context, fileUri.getUriFromPath(path));
    try {
      const job = rows[0];
      if (rows.length !== 1 || (expected && job.bundleName !== expected) ||
        (job.bundleName === SELF_BUNDLE && item.source.repo !== SELF_REPO)) throw new Error('安装包与目标应用不一致');
      if (item.digest && item.digest !== job.expectedSha256) throw new Error('文件校验失败');
      const info = await PackageArchive.inspect(job.cachePath);
      DeviceEnvironment.requireSystem(info);
      await InstallDeviceCompatibility.confirmPackage(job, info.deviceTypes, info.displayName);
      const source = item.source;
      source.bundle = job.bundleName;
      source.latestCode = job.versionCode;
      source.latest = job.versionName || String(job.versionCode);
      source.title = info.displayName || job.bundleName;
      source.permissions = await PackageArchive.permissions(job.cachePath);
      source.checked = Date.now();
      handle?.check();
      const current = await new HdcDeviceBridge(context).installedState(job.bundleName, handle);
      item.version = current.versionCode;
      if (item.version > 0) {
        item.baseline = await InstallationHistory.baseline(context, job.bundleName, current).catch(() => undefined);
      }
      source.installedCode = current.versionCode;
      source.current = current.versionName || String(current.versionCode);
      source.fingerprint = current.fingerprint;
      const account = await AccountService.current(context);
      if (account) source.account = JSON.stringify([account.userId, account.teamId]);
      if (expected && !item.version) throw new Error('目标应用已卸载');
      if (!item.digest) item.warning = '缺少可信摘要，仅可手动确认安装';
      handle?.check();
      item.job = job;
      return job;
    } catch (error) {
      rows.forEach((row: InstallJob) => LocalImport.discardPreview(context, row));
      throw error as Error;
    }
  }
  static async trust(ui: UIContext, item: Candidate, previous?: Source, external: boolean = false): Promise<boolean> {
    const source = item.source;
    if (!previous || !Policy.trusted(previous, source)) {
      const result = await ui.getPromptAction().showDialog({ title: '⚠️ 自动更新具有较高风险',
        message: (item.warning ? item.warning + '\n\n' : '') + Policy.warning(source),
        buttons: [{ text: '取消', color: '#85888D' }, { text: '信任并启用', color: '#D94842' }] }).catch(() => undefined);
      return result?.index === 1;
    }
    const changes = Policy.signingChanges(previous, source);
    if (previous.preview !== source.preview) {
      changes.push('更新通道：' + (source.preview ? '包含预发布版' : '仅正式版'));
    }
    if (previous.pattern !== source.pattern && (external || !!previous.pattern)) {
      changes.push('安装包：' + item.asset);
    }
    if (!changes.length) return true;
    const result = await ui.getPromptAction().showDialog({ title: '确认订阅变更',
      message: source.title + ' · ' + source.repo + '\n' + changes.join('\n'),
      buttons: [{ text: '取消', color: '#85888D' }, { text: '确认', color: '#397DEB' }] }).catch(() => undefined);
    return result?.index === 1;
  }
  static reviewPermissions(item: Candidate): boolean {
    if (!item.job || !item.version || item.job.versionCode <= item.version) return false;
    const old = item.baseline;
    return old === undefined || item.source.permissions.some((key: string) => !old.includes(key));
  }
  static bind(db: Updates, item: Candidate, installed?: InstallJob, keepPaused: boolean = false): void {
    const row = item.source;
    if (!row.bundle || row.bundle === SELF_BUNDLE) throw new Error('安装器仅支持官方渠道');
    if (installed) {
      if (installed.bundleName !== row.bundle || installed.stage !== InstallStage.INSTALLED) throw new Error('安装结果不匹配');
      // Removal or a newer choice in another window takes precedence over this result.
      if ((db.find(row.bundle)?.revision || '') !== row.revision) return;
      row.installedCode = installed.versionCode;
      row.current = installed.versionName;
      row.fingerprint = installed.installedFingerprint;
    }
    const needsReview = !installed && UpdateFlow.reviewPermissions(item);
    if (!installed) row.permissions = item.baseline?.slice() ?? [];
    if (keepPaused && !installed) {
      row.paused = true;
      row.status = '';
    } else if (needsReview) {
      row.paused = true;
      row.status = '等待权限确认';
    } else if (!installed && !item.digest && item.job && item.job.versionCode > item.version) {
      row.paused = true;
      row.status = '无可信摘要，请手动确认';
    } else if (installed || item.version >= (item.job?.versionCode || 0)) {
      row.paused = false;
      row.seen = item.digest;
      row.status = Policy.packageStatus(row);
    } else {
      row.checked = 0;
      row.status = '有可用更新';
    }
    db.save(row);
    db.set('submitted:' + row.bundle, '');
    db.set('resume:' + row.bundle, '');
  }
  static async automatic(context: common.UIAbilityContext, row: Source, item: Candidate,
    progress: UpdateProgress | undefined, handle: TaskHandle): Promise<void> {
    const db = new Updates(context);
    const job = item.job;
    if (!job || !item.digest || item.digest !== job.expectedSha256 || item.version <= 0 ||
      job.versionCode <= item.version || UpdateFlow.reviewPermissions(item) || Policy.changes(row, item.source)) throw new Error('需要手动确认');
    const store = await JobStore.open(context);
    const revision = AppStorage.get<number>('accountRevision') ?? 0;
    const link = AppStorage.get<number>('wirelessLinkRevision') ?? 0;
    const valid = (): boolean => handle.active() && (AppStorage.get<number>('wirelessLinkRevision') ?? 0) === link &&
      !RenewalService.paused() && !row.paused && db.find(row.bundle)?.revision === row.revision;
    if (!valid()) throw new Error('等待安装队列空闲');
    let submitted = false;
    let task = await LocalImport.commitPreview(context, store, job, false, '');
    try {
      const before = await new HdcDeviceBridge(context, undefined, false).installedState(row.bundle, handle);
      if (!valid() || before.versionCode !== item.version || before.fingerprint !== row.fingerprint) {
        throw new Error('安装环境已变化');
      }
      item.baseline = await InstallationHistory.baseline(context, row.bundle, before).catch(() => undefined);
      if (UpdateFlow.reviewPermissions(item)) {
        row.paused = true;
        throw new Error('等待权限确认');
      }
      handle.check();
      handle.bind(task.id, () => {
        db.set('submitted:' + row.bundle, task.id);
        submitted = true;
        progress?.stage('正在安装');
      });
      progress?.stage('正在签名');
      task = await InstallCoordinator.prepare(context, task.id);
      if (task.stage !== InstallStage.SIGNATURE_VERIFIED) throw new Error(task.lastError || '等待恢复安装条件');
      const current = await new HdcDeviceBridge(context, undefined, false).installedState(row.bundle, handle);
      if (!valid() || task.bundleName !== row.bundle || task.expectedSha256 !== item.digest ||
        current.fingerprint !== row.fingerprint || current.versionCode !== item.version || task.versionCode !== job.versionCode ||
        task.allowDataLoss || task.installTarget) throw new Error('安装环境已变化');
      task = await InstallCoordinator.confirm(context, new InstallApproval(task, revision, valid));
      if (task.stage !== InstallStage.INSTALLED) throw new Error(task.lastError || '未确认安装成功');
      task.assetName = item.source.title;
      await InstallationHistory.installed(context, task);
      db.set('submitted:' + row.bundle, '');
      row.fingerprint = task.installedFingerprint;
      row.installedCode = task.versionCode;
      row.current = task.versionName;
      row.permissions = item.source.permissions;
    } finally {
      if (!submitted && task.stage !== InstallStage.INSTALLED) await JobScheduler.cancel(context, store, task).catch(() => {});
    }
  }
  // A lost install receipt is reconciled from device evidence, never by submitting again.
  private static async reconcile(db: Updates, context: common.UIAbilityContext, row: Source,
    state: InstalledSigningIdentity, handle: TaskHandle): Promise<boolean> {
    const key = 'submitted:' + row.bundle;
    const id = db.get(key);
    if (!id) return false;
    const store = await JobStore.open(context);
    const job = await store.get(id);
    handle.check();
    if (JobScheduler.isRunning(id)) return true;
    if (job && job.bundleName === row.bundle && !job.installTarget && job.sourceUrl === 'local' &&
      job.versionCode === state.versionCode && !!state.fingerprint && state.fingerprint === row.fingerprint &&
      ((job.stage === InstallStage.INSTALLED && job.installedUpdateTime === state.updateTime &&
        job.installedFingerprint === state.fingerprint) || await SelfInstallRecovery.confirmed(job, state))) {
      handle.check();
      job.installedFingerprint = state.fingerprint;
      job.installedUpdateTime = state.updateTime;
      job.stage = InstallStage.INSTALLED;
      job.reinstallRequired = false;
      job.lastError = '';
      job.assetName = row.title;
      await store.save(job);
      const previous = (await InstallationHistory.list(context)).find(record => record.bundleName === row.bundle);
      if (previous?.installedAt !== state.updateTime) await InstallationHistory.installed(context, job);
      handle.check();
      row.current = state.versionName || String(state.versionCode);
      row.installedCode = state.versionCode;
      row.latest = row.current;
      row.latestCode = job.versionCode;
      row.seen = job.expectedSha256;
      row.status = '更新成功';
      row.retry = 0;
      db.save(row);
      db.set(key, '');
    } else {
      row.paused = true;
      row.status = '安装结果待确认，请手动检查';
      db.save(row);
    }
    return true;
  }
  static cancel(context: common.Context, bundle: string, id: string): void {
    const handle = TaskRegistry.get('app:' + bundle);
    if (!handle || handle.id !== id || !handle.cancel()) return;
    UpdateProgress.cancelling(bundle);
    new Updates(context).defer(bundle);
  }
  static async scan(context: common.UIAbilityContext, manual: boolean = false, restored: boolean = false,
    bundle: string = '', owner?: TaskOwner): Promise<void> {
    const db = new Updates(context);
    const work: Promise<void>[] = [];
    for (const row of db.list()) {
      if (bundle && row.bundle !== bundle) continue;
      if ((!manual && RenewalService.paused()) || owner?.stopped) break;
      const recovering = !!row.queryRetryAt;
      if (!manual && (db.deferred(row.bundle) ||
        (recovering ? !restored && row.queryRetryAt > Date.now() : row.retry > Date.now()))) continue;
      const handle = TaskRegistry.begin('app:' + row.bundle, owner);
      if (!handle) continue;
      work.push(UpdateFlow.scanOne(context, row, manual, recovering, handle)
        .finally(() => handle.finish()));
    }
    let failure = '';
    await Promise.all(work.map((entry: Promise<void>) => entry.catch((error: Error) => { failure = String(error); })));
    if (failure) throw new Error(failure);
  }
  private static async scanOne(context: common.UIAbilityContext, row: Source, manual: boolean,
    recovering: boolean, handle: TaskHandle): Promise<void> {
    const db = new Updates(context, handle);
    const bridge = new HdcDeviceBridge(context);
    if (manual && db.deferred(row.bundle)) db.set('resume:' + row.bundle, '');
    const due = manual || recovering || !!row.retry || row.checked + PERIOD <= Date.now();
    let progress = !row.paused && due ? new UpdateProgress(row.bundle, handle.id) : undefined;
    let installed = false;
    const lastCheck = row.checked;
    let item: Candidate | undefined;
    try {
      const state = await TaskRegistry.phase('check', 3, handle, () => bridge.installedState(row.bundle, handle));
      handle.check();
      if ((!manual && RenewalService.paused()) || db.find(row.bundle)?.revision !== row.revision) return;
      if (state.versionCode === 0) { db.save(row, true); return; }
      row.queryRetryAt = 0;
      if (await UpdateFlow.reconcile(db, context, row, state, handle)) return;
      handle.check();
      const changed = row.installedCode !== state.versionCode;
      if (changed) row.seen = '';
      row.installedCode = state.versionCode;
      row.current = state.versionName || String(state.versionCode);
      if (!row.paused && state.fingerprint && state.fingerprint !== row.fingerprint) {
        row.paused = true;
        row.status = '身份变化，请重新确认';
        db.save(row);
        return;
      }
      if (row.paused || (!changed && !manual && !recovering && row.checked + PERIOD > Date.now() && !row.retry)) {
        if (changed || recovering) db.save(row);
        return;
      }
      if (!progress) progress = new UpdateProgress(row.bundle, handle.id);
      row.retry = 0;
      row.checked = Date.now();
      item = await UpdateFlow.github(db, row.repo, row.preview, row.pattern);
      handle.check();
      row.tag = item.source.tag;
      row.notes = item.source.notes;
      if (!item.digest || row.seen !== item.digest) {
        row.seen = '';
        row.latestCode = 0;
        row.latest = '';
      }
      if (item.source.identity !== row.identity || !row.fingerprint || state.fingerprint !== row.fingerprint) {
        row.paused = true;
        row.status = '身份变化，请重新确认';
      } else if (!item.digest) {
        row.paused = true;
        row.status = '无可信摘要，请手动确认';
      } else if (row.seen === item.digest) {
        row.status = Policy.packageStatus(row);
      } else {
        if (!await db.network()) throw new Error(DeviceEnvironment.waitNetwork());
        await UpdateFlow.inspect(context, item, row.bundle, progress, handle);
        handle.check();
        row.latest = item.source.latest;
        row.latestCode = item.source.latestCode;
        row.pattern = item.source.pattern;
        if (item.baseline !== undefined) row.permissions = item.baseline.slice();
        const reason = Policy.changes(row, item.source);
        if (UpdateFlow.reviewPermissions(item)) {
          row.paused = true;
          row.status = '等待权限确认';
        } else if (reason) {
          row.paused = true;
          row.status = reason + '，请重新确认';
        } else if (item.job && item.job.versionCode > item.version) {
          if (manual) {
            row.status = '有可用更新';
            row.retry = Date.now() + 60000;
          } else {
            await UpdateFlow.automatic(context, row, item, progress, handle);
            installed = true;
            row.status = '更新成功';
            row.seen = item.digest;
          }
        } else {
          row.seen = item.digest;
          row.status = Policy.packageStatus(row);
        }
      }
    } catch (error) {
      if (!handle.active()) return;
      if (error instanceof AppQueryError) {
        row.checked = lastCheck;
        row.queryRetryAt = Date.now() + 60000;
      } else {
        row.status = String(error).replace(/^Error: /, '').slice(0, 240);
        if (/请选择|手动选择|仓库已转移/.test(row.status)) row.paused = true;
        row.retry = Date.now() + 60000;
      }
    } finally {
      progress?.end(installed);
      if (item?.job) LocalImport.discardPreview(context, item.job);
    }
    if (handle.active() && db.find(row.bundle)?.revision === row.revision) db.save(row);
  }
}
