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
    let selected = filename ? options.find((a: Asset) => a.name === filename) : Policy.match(options, pattern);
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
    source.pattern = Policy.pattern(selected.name);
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
    progress?: UpdateProgress): Promise<InstallJob> {
    const path = await new Updates(context).download(item.url, item.digest, item.size, progress);
    const rows = await LocalImport.previewsFromUri(context, fileUri.getUriFromPath(path))
      .finally(() => { if (!item.digest && fileIo.accessSync(path)) fileIo.unlinkSync(path); });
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
      source.latest = job.versionName || String(job.versionCode);
      source.title = info.displayName || job.bundleName;
      source.permissions = await PackageArchive.permissions(job.cachePath);
      source.checked = Date.now();
      const current = await new HdcDeviceBridge(context).installedState(job.bundleName);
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
      row.status = '已是最新版本';
    } else {
      row.checked = 0;
      row.status = '有可用更新';
    }
    db.save(row);
  }
  static async automatic(context: common.UIAbilityContext, row: Source, item: Candidate,
    progress?: UpdateProgress): Promise<void> {
    const db = new Updates(context);
    const job = item.job;
    if (!job || !item.digest || item.digest !== job.expectedSha256 || item.version <= 0 ||
      job.versionCode <= item.version || UpdateFlow.reviewPermissions(item) || Policy.changes(row, item.source)) throw new Error('需要手动确认');
    const store = await JobStore.open(context);
    const revision = AppStorage.get<number>('accountRevision') ?? 0;
    const link = AppStorage.get<number>('wirelessLinkRevision') ?? 0;
    const valid = (): boolean => (AppStorage.get<number>('wirelessLinkRevision') ?? 0) === link &&
      !RenewalService.paused() && !row.paused && db.find(row.bundle)?.revision === row.revision;
    if (!valid()) throw new Error('等待安装队列空闲');
    let task = await LocalImport.commitPreview(context, store, job, false, '');
    try {
      const before = await new HdcDeviceBridge(context, undefined, false).installedState(row.bundle);
      if (!valid() || before.versionCode !== item.version || before.fingerprint !== row.fingerprint) {
        throw new Error('安装环境已变化');
      }
      item.baseline = await InstallationHistory.baseline(context, row.bundle, before).catch(() => undefined);
      if (UpdateFlow.reviewPermissions(item)) {
        row.paused = true;
        throw new Error('等待权限确认');
      }
      progress?.stage('正在签名');
      task = await InstallCoordinator.prepare(context, task.id);
      if (task.stage !== InstallStage.SIGNATURE_VERIFIED) throw new Error(task.lastError || '等待恢复安装条件');
      const current = await new HdcDeviceBridge(context, undefined, false).installedState(row.bundle);
      if (!valid() || task.bundleName !== row.bundle || task.expectedSha256 !== item.digest ||
        current.fingerprint !== row.fingerprint || current.versionCode !== item.version || task.versionCode !== job.versionCode ||
        task.allowDataLoss || task.installTarget) throw new Error('安装环境已变化');
      progress?.stage('正在安装');
      task = await InstallCoordinator.confirm(context, new InstallApproval(task, revision, valid));
      if (task.stage !== InstallStage.INSTALLED) throw new Error(task.lastError || '未确认安装成功');
      task.assetName = item.source.title;
      await InstallationHistory.installed(context, task);
      row.fingerprint = task.installedFingerprint;
      row.installedCode = task.versionCode;
      row.current = task.versionName;
      row.permissions = item.source.permissions;
    } finally {
      if (task.stage !== InstallStage.INSTALLED) await JobScheduler.cancel(context, store, task).catch(() => {});
    }
  }
  static async scan(context: common.UIAbilityContext, manual: boolean = false, restored: boolean = false,
    bundle: string = ''): Promise<void> {
    const db = new Updates(context);
    const bridge = new HdcDeviceBridge(context);
    for (const row of db.list()) {
      if (bundle && row.bundle !== bundle) continue;
      if (RenewalService.paused()) break;
      const recovering = !!row.queryRetryAt;
      if (!manual && (recovering ? !restored && row.queryRetryAt > Date.now() : row.retry > Date.now())) continue;
      let progress: UpdateProgress | undefined = manual && !row.paused ? new UpdateProgress(row.bundle) : undefined;
      let installed = false;
      const lastCheck = row.checked;
      let item: Candidate | undefined;
      try {
        const state = await bridge.installedState(row.bundle);
        if (RenewalService.paused() || db.find(row.bundle)?.revision !== row.revision) continue;
        if (state.versionCode === 0) { db.save(row, true); continue; }
        row.queryRetryAt = 0;
        const changed = row.installedCode !== state.versionCode;
        if (changed) row.seen = '';
        row.installedCode = state.versionCode;
        row.current = state.versionName || String(state.versionCode);
        if (!row.paused && state.fingerprint && state.fingerprint !== row.fingerprint) {
          row.paused = true;
          row.status = '身份变化，请重新确认';
          db.save(row);
          continue;
        }
        if (row.paused || (!changed && !manual && !recovering && row.checked + PERIOD > Date.now() && !row.retry)) {
          if (changed || recovering) db.save(row);
          continue;
        }
        if (!progress) progress = new UpdateProgress(row.bundle);
        row.retry = 0;
        row.checked = Date.now();
        item = await UpdateFlow.github(db, row.repo, row.preview, row.pattern);
        row.tag = item.source.tag;
        row.notes = item.source.notes;
        if (!item.digest || row.seen !== item.digest) row.latest = row.tag;
        if (item.source.identity !== row.identity || !row.fingerprint || state.fingerprint !== row.fingerprint) {
          row.paused = true;
          row.status = '身份变化，请重新确认';
        } else if (!item.digest) {
          row.paused = true;
          row.status = '无可信摘要，请手动确认';
        } else if (row.seen === item.digest) {
          row.status = '已是最新版本';
        } else {
          if (!await db.network()) throw new Error(DeviceEnvironment.waitNetwork());
          await UpdateFlow.inspect(context, item, row.bundle, progress);
          row.latest = item.source.latest;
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
              await UpdateFlow.automatic(context, row, item, progress);
              installed = true;
              row.status = '更新成功';
              row.seen = item.digest;
            }
          } else {
            row.seen = item.digest;
            row.status = '已是最新版本';
          }
        }
      } catch (error) {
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
      if (db.find(row.bundle)?.revision === row.revision) db.save(row);
    }
  }
}
