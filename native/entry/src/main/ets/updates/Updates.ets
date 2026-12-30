import { TaskHandle, TaskRegistry } from '../jobs/TaskRegistry';
import { Deadline } from '../jobs/Deadline';
import { UpdateProgress } from './UpdateProgress';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { connection, http } from '@kit.NetworkKit';
import { fileIo, hash } from '@kit.CoreFileKit';
import { Asset, Release, Source, Policy, PERIOD } from './Policy';

interface Repository {
  id: number;
  full_name: string;
  owner: Owner;
}
interface Owner { id: number }
class Cached {
  url: string = '';
  etag: string = '';
  data: string = '';
  time: number = 0;
}
export class Updates {
  private db: preferences.Preferences;
  private cache: preferences.Preferences;
  readonly context: common.Context;
  readonly task?: TaskHandle;
  constructor(context: common.Context, task?: TaskHandle) {
    this.task = task;
    this.context = context;
    this.db = preferences.getPreferencesSync(context, { name: 'hdi-updates' });
    this.cache = preferences.getPreferencesSync(context, { name: 'hdi-http' });
  }
  get(key: string): string { return String(this.db.getSync(key, '')); }
  set(key: string, value: string): void {
    this.db.putSync(key, value);
    this.db.flushSync();
  }
  list(): Source[] {
    const rows = JSON.parse(this.get('sources') || '[]') as Source[];
    for (const row of rows) {
      Policy.migrate(row);
      // 0.1.11 could overwrite the pause reason with the last failed observation.
      if (row.queryRetryAt === undefined &&
        (row.status === '无法核对目标设备上的应用，已保留原应用' || row.status === '目标设备已断开' ||
          row.status === 'The target device is disconnected' ||
          row.status === 'Could not verify the app on the target device; the original app was kept')) {
        row.status = row.paused ? '请重新确认' : '';
        row.queryRetryAt = 1;
        row.retry = 0;
      }
    }
    return rows;
  }
  find(bundle: string): Source | undefined { return this.list().find((s: Source) => s.bundle === bundle); }
  save(row: Source, remove: boolean = false): void {
    const rows = this.list();
    const index = rows.findIndex((s: Source) => s.bundle === row.bundle);
    if ((rows[index]?.revision || '') !== row.revision) throw new Error('订阅已变化，请刷新');
    if (remove) rows.splice(index, 1);
    else {
      row.revision = Date.now() + '-' + Math.random();
      if (index < 0) rows.unshift(row);
      else rows[index] = row;
    }
    this.set('sources', JSON.stringify(rows));
    if (remove) {
      this.set('resume:' + row.bundle, '');
      this.set('submitted:' + row.bundle, '');
      UpdateProgress.clear(row.bundle);
    }
    AppStorage.setOrCreate<number>('updateRevision', (AppStorage.get<number>('updateRevision') ?? 0) + 1);
  }
  defer(bundle: string): void { this.set('resume:' + bundle, String(Date.now() + PERIOD)); }
  deferred(bundle: string): boolean { return Number(this.get('resume:' + bundle)) > Date.now(); }
  async network(): Promise<boolean> {
    const net = await Deadline.wait(async () => connection.getNetCapabilities(await connection.getDefaultNet()),
      3000, '网络状态查询超时', this.task);
    return net.bearerTypes.includes(connection.NetBearType.BEARER_WIFI) ||
      (DeviceEnvironment.desktop() && net.bearerTypes.includes(connection.NetBearType.BEARER_ETHERNET)) ||
      (this.get('mobile') === 'yes' && net.bearerTypes.includes(connection.NetBearType.BEARER_CELLULAR));
  }
  cleanup(): void {
    const dir = this.context.cacheDir;
    for (const name of fileIo.listFileSync(dir)) {
      if (!/^release-[a-f0-9.-]+\.hap(?:\.[0-9.]+\.tmp)?$/.test(name)) continue;
      const path = dir + '/' + name;
      if (Date.now() - fileIo.statSync(path).mtime * 1000 > 86400000) fileIo.unlinkSync(path);
    }
  }
  private async api(path: string): Promise<string> {
    const until = Number(this.get('limit'));
    if (until > Date.now()) throw new Error('GitHub 限流，请在 ' + new Date(until).toLocaleTimeString() + ' 后重试');
    const cached = JSON.parse(String(this.cache.getSync('entries', '[]'))) as Cached[];
    const entry = cached.find((item: Cached) => item.url === path);
    const headers: Record<string, string> = { 'User-Agent': 'HAP-Debug-Installer', 'Accept': 'application/vnd.github+json' };
    if (entry?.etag) headers['If-None-Match'] = entry.etag;
    const client = http.createHttp();
    try {
      const res = await Deadline.wait(() => client.request('https://api.github.com/repos/' + path, {
        header: headers, usingCache: false, expectDataType: http.HttpDataType.STRING,
        readTimeout: 30000, connectTimeout: 12000, maxLimit: 12 * 1024 * 1024
      }), 30000, 'GitHub 请求超时，请重试', this.task);
      const info = res.header as Record<string, string>;
      if (res.responseCode === 304 && entry) return entry.data;
      if (res.responseCode === 403 || res.responseCode === 429) {
        const reset = Number(info['x-ratelimit-reset']) * 1000 || 0;
        const wait = Math.max(60, Number(info['retry-after']) || 60) * 1000;
        this.set('limit', String(Math.max(Date.now() + wait, reset)));
        throw new Error('GitHub 请求受限，稍后自动重试');
      }
      if (res.responseCode !== 200) throw new Error('GitHub 请求失败 ' + res.responseCode);
      const item = new Cached();
      item.data = String(res.result);
      item.url = path;
      item.etag = info['etag'] || '';
      item.time = Date.now();
      if (item.etag && item.data.length < 1500000) {
        const latest = JSON.parse(String(this.cache.getSync('entries', '[]'))) as Cached[];
        this.cache.putSync('entries', JSON.stringify([item].concat(latest.filter((i: Cached) => i.url !== path)).slice(0, 8)));
        this.cache.flushSync();
      }
      return item.data;
    } finally { client.destroy(); }
  }
  async identity(repo: string): Promise<string> {
    const info = JSON.parse(await this.api(Policy.repo(repo))) as Repository;
    if (info.full_name.toLowerCase() !== repo.toLowerCase() || !info.id || !info.owner.id) {
      throw new Error('仓库已转移，请重新添加新地址');
    }
    return info.owner.id + '/' + info.id;
  }
  async release(repo: string, preview: boolean, tag: string = ''): Promise<Release> {
    const endpoint = Policy.repo(repo) + '/releases';
    if (tag) {
      const item = JSON.parse(await this.api(endpoint + '/tags/' + encodeURIComponent(tag))) as Release;
      if (item.tag_name === tag && Policy.newest([item], preview)) return item;
    } else {
      let best: Release | undefined;
      for (let page = 1; ; page++) {
        const items = JSON.parse(await this.api(endpoint + '?per_page=50&page=' + page)) as Release[];
        best = Policy.newest(best ? items.concat([best]) : items, preview);
        if (items.length < 50) break;
      }
      if (best) return best;
    }
    throw new Error('该通道没有可用的 HAP 发布包');
  }
  private assetUrl(repo: string, item: Asset): string {
    const url = item.browser_download_url;
    if (!url.toLowerCase().startsWith('https://github.com/' + repo.toLowerCase() + '/releases/download/')) {
      throw new Error('附件来源与仓库不符');
    }
    return url;
  }
  async digest(repo: string, release: Release, item: Asset): Promise<string> {
    this.assetUrl(repo, item);
    if (item.digest) return Policy.sha(item.digest.replace(/^sha256:/i, ''));
    const sums = release.assets.find((a: Asset) => /^sha256sums?(?:\.txt)?$/i.test(a.name));
    if (!sums) return '';
    const client = http.createHttp();
    try {
      const response = await Deadline.wait(() => client.request(this.assetUrl(repo, sums), { expectDataType: http.HttpDataType.STRING,
        usingCache: false, maxLimit: 1024 * 1024, readTimeout: 20000 }), 20000, '校验清单请求超时', this.task);
      if (response.responseCode !== 200) throw new Error('无法获取校验清单');
      return Policy.manifest(String(response.result), item.name);
    } finally { client.destroy(); }
  }
  async download(url: string, digest: string, size: number = 0, progress?: UpdateProgress): Promise<string> {
    return TaskRegistry.phase('download', 2, this.task, () => this.transfer(url, digest, size, progress));
  }
  private async transfer(url: string, digest: string, size: number, progress?: UpdateProgress): Promise<string> {
    Policy.https(url);
    if (size > 2147483648) throw new Error('文件超出安装上限');
    const key = Policy.sha(digest) || Date.now() + '-' + Math.random();
    const path = this.context.cacheDir + '/release-' + key + '.hap';
    if (digest && fileIo.accessSync(path)) {
      progress?.stage('正在校验');
      const cached = await hash.hash(path, 'sha256');
      this.task?.check();
      if (cached.toLowerCase() === digest) return path;
    }
    progress?.downloaded(0, size);
    const part = path + '.' + Math.random() + '.tmp';
    const client = http.createHttp();
    try {
      const file = fileIo.openSync(part, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      let length = 0;
      let failed = false;
      const deadline = new Deadline();
      try {
        client.on('dataReceive', (data: ArrayBuffer) => {
          if (failed || this.task?.cancelled || !data.byteLength) return;
          deadline.touch();
          length += data.byteLength;
          try {
            if (length > (size || 536870912) || fileIo.writeSync(file.fd, data) !== data.byteLength) failed = true;
          } catch (_) { failed = true; }
          if (failed) client.destroy();
          else progress?.downloaded(length, size);
        });
        const code = await deadline.stream(() => client.requestInStream(url, { usingCache: false, readTimeout: 30000,
          connectTimeout: 15000, maxRedirects: url.startsWith('https://github.com/') ? 4 : 0 }), this.task);
        if (failed || code !== 200 || !length || (size && length !== size)) throw new Error('下载未完成，请检查网络或可用空间');
      } finally {
        failed = true;
        try { client.off('dataReceive'); } catch (_) {}
        fileIo.closeSync(file);
      }
      progress?.stage('正在校验');
      if (digest && (await hash.hash(part, 'sha256')).toLowerCase() !== digest) throw new Error('SHA-256 不匹配，已拒绝安装');
      this.task?.check();
      fileIo.renameSync(part, path);
      return path;
    } finally {
      try { client.destroy(); }
      finally { if (fileIo.accessSync(part)) fileIo.unlinkSync(part); }
    }
  }
}
