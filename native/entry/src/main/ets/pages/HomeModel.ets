import type { LinkPhase } from '../jobs/LinkFeedback';
import type { InstallationRecord } from '../installer/InstallationHistory';
import type { Source } from '../updates/Policy';

export class HomeApp {
  bundle: string = '';
  record?: InstallationRecord;
  source?: Source;
  get name(): string { return this.record?.name || this.source?.title || this.bundle; }
  get version(): string {
    if (this.source?.current && this.source.installedCode >= (this.record?.versionCode || 0)) return this.source.current;
    return this.record?.versionName || String(this.record?.versionCode || '未知版本');
  }
}

export class HomeModel {
  static app(bundle: string, records: InstallationRecord[], sources: Source[]): HomeApp {
    const app = new HomeApp();
    app.bundle = bundle;
    app.record = records.find((r: InstallationRecord) => r.bundleName === bundle);
    app.source = sources.find((s: Source) => s.bundle === bundle);
    return app;
  }

  static problem(row: InstallationRecord): boolean {
    return !!row.pendingJobId || (!!row.originalPath && !!row.lastError);
  }

  static records(rows: InstallationRecord[], search: string, filter: number): InstallationRecord[] {
    const query = search.trim().toLowerCase();
    return rows.filter((row: InstallationRecord) => {
      if (filter === 1 && !row.originalPath || filter === 2 && !row.autoRenew) return false;
      return row.name.toLowerCase().includes(query) || row.bundleName.toLowerCase().includes(query);
    }).sort((a: InstallationRecord, b: InstallationRecord) =>
      Number(HomeModel.problem(b)) - Number(HomeModel.problem(a)) || b.installedAt - a.installedAt);
  }

  static retention(row: InstallationRecord): string {
    if (row.pendingJobId) return '待核对';
    if (HomeModel.problem(row)) return '续签待处理';
    if (row.autoRenew) return '自动续签';
    return row.originalPath ? '已保留' : '仅记录';
  }

  static days(row: InstallationRecord): number {
    return Math.ceil((row.expiresAt - Date.now() / 1000) / 86400);
  }

  static remaining(row: InstallationRecord): string {
    if (!row.expiresAt) return '期限待核对';
    const days = HomeModel.days(row);
    return days > 0 ? '剩余 ' + days + ' 天' : '授权已到期';
  }

  static group(row: Source): string {
    if (row.queryRetryAt) return '需要处理';
    if (row.paused) return row.status ? '需要处理' : '已暂停';
    if (row.status === '有可用更新') return '可用更新';
    if (row.checked && (row.status === '已是最新版本' || row.status === '更新成功' ||
      row.status === '本机安装包版本更高' || row.status.startsWith('原生安装包已是最新'))) return '已是最新';
    return '需要处理';
  }

  static shortcut(row: Source): string {
    if (row.status === '等待权限确认') return '查看权限';
    if (row.paused) return row.status ? '重新确认' : '恢复';
    if (row.queryRetryAt) return '重试';
    if (row.status === '有可用更新') return '立即更新';
    if (HomeModel.group(row) === '已是最新') return '';
    return row.status ? '重试' : '检查';
  }

  static status(row: Source): string {
    if (row.queryRetryAt) return '暂时无法获取应用信息';
    return row.status || (row.paused ? '已暂停' : '尚未检查');
  }

  static issue(signedIn: boolean, reauth: boolean, identity: string, link: LinkPhase,
    self: string, records: InstallationRecord[]): string {
    if (reauth || !signedIn) return '账号';
    if (/^(等待登录|尚未准备|正在核对)/.test(identity)) return '';
    if (!/^(证书有效至|签名身份已就绪)/.test(identity)) return '签名身份';
    if (link === 'authorization' || link === 'failed') return '无线调试';
    if (records.some((r: InstallationRecord) => HomeModel.problem(r))) return '应用详情';
    return /^(等待|正在|自身续签已就绪|自动续签已关闭|已移除|自身原包已核对)/.test(self) ? '' : '自身续签';
  }
}
