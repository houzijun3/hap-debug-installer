export const SELF_REPO = 'houzijun3/hap-debug-installer';
export const SELF_BUNDLE = 'io.github.houzijun3.hapdebuginstaller';
export const PERIOD = 21600000;

export interface Asset {
  id: number;
  name: string;
  size: number;
  state: string;
  browser_download_url: string;
  digest?: string;
}
export interface Release {
  tag_name: string;
  published_at: string;
  body: string;
  draft: boolean;
  prerelease: boolean;
  assets: Asset[];
}
export class Source {
  repo: string = '';
  identity: string = '';
  preview: boolean = false;
  pattern: string = '';
  bundle: string = '';
  title: string = '';
  fingerprint: string = '';
  account: string = '';
  permissions: string[] = [];
  current: string = '';
  installedCode: number = 0;
  latest: string = '';
  tag: string = '';
  notes: string = '';
  checked: number = 0;
  retry: number = 0;
  queryRetryAt: number = 0;
  paused: boolean = false;
  status: string = '';
  seen: string = '';
  revision: string = '';
}
export class Policy {
  static repo(input: string): string {
    const value = input.trim().replace(/^https:\/\/github\.com\//i, '').replace(/\/$/, '').replace(/\.git$/i, '');
    if (!/^[a-z0-9][a-z0-9-]{0,38}\/[a-z0-9_.-]{1,100}$/i.test(value) || /^\.{1,2}$/.test(value.split('/')[1])) {
      throw new Error('请输入 GitHub 仓库网址或 owner/repo');
    }
    return value;
  }
  static haps(release: Release): Asset[] {
    return release.assets.filter((item: Asset) => item.state === 'uploaded' && item.size > 0 && /\.hap$/i.test(item.name));
  }
  static newest(items: Release[], preview: boolean): Release | undefined {
    return items.filter((item: Release) => !item.draft && (preview || !item.prerelease) &&
      Number.isFinite(Date.parse(item.published_at)) && Policy.haps(item).length > 0)
      .sort((a: Release, b: Release) => Date.parse(b.published_at) - Date.parse(a.published_at))[0];
  }
  static pattern(name: string): string {
    return name.replace(/\d+(?:[._-]\d+)+/g, '#');
  }
  static match(items: Asset[], pattern: string): Asset | undefined {
    const matches = pattern ? items.filter((item: Asset) => Policy.pattern(item.name) === pattern) : items;
    return matches.length === 1 ? matches[0] : undefined;
  }
  static sha(input: string): string {
    if (!input) return '';
    if (!/^[0-9a-f]{64}$/i.test(input)) throw new Error('SHA-256 格式错误');
    return input.toLowerCase();
  }
  static manifest(text: string, name: string): string {
    let found = '';
    for (const line of text.split(/\r?\n/)) {
      const parts = /^(\S+)\s+\*?(.+)$/.exec(line.trim());
      if (parts && parts[2] === name) {
        if (found) throw new Error('校验清单存在重复文件');
        found = Policy.sha(parts[1]);
      }
    }
    return found;
  }
  static https(input: string): string {
    const match = /^https:\/\/([a-z0-9.-]+)(?::443)?\/[^\s\\#]+$/i.exec(input);
    if (!match || !/\.[a-z]{2,}$/i.test(match[1]) || /(^|\.)(localhost|local|internal)$/i.test(match[1])) {
      throw new Error('仅支持公开 HTTPS 下载地址');
    }
    return match[1].toLowerCase();
  }
  static trusted(old: Source | undefined, next: Source): boolean {
    return !!old && !!next.identity && old.bundle === next.bundle && old.identity === next.identity;
  }
  static sameSettings(old: Source, next: Source): boolean {
    return Policy.trusted(old, next) && old.preview === next.preview && old.pattern === next.pattern;
  }
  static signingChanges(old: Source, next: Source): string[] {
    const reasons: string[] = [];
    if (!next.fingerprint || old.fingerprint !== next.fingerprint) reasons.push('应用签名身份已变化');
    if (!next.account || old.account !== next.account) reasons.push('签名账号已变化');
    return reasons;
  }
  static changes(old: Source, next: Source): string {
    if (old.bundle !== next.bundle || next.bundle === SELF_BUNDLE) throw new Error('安装包与目标应用不一致');
    const added = next.permissions.filter((name: string) => !old.permissions.includes(name));
    const reasons = Policy.signingChanges(old, next);
    if (!Policy.trusted(old, next)) reasons.unshift('仓库身份已变化');
    if (added.length) reasons.push('新增权限：' + added.join('、'));
    return reasons.join('\n');
  }
  static higher(tag: string, version: string): boolean {
    if (!/^v?\d+\.\d+\.\d+$/.test(tag) || !/^\d+\.\d+\.\d+$/.test(version)) return false;
    const left = tag.replace(/^v/, '').split('.');
    const right = version.split('.');
    for (let i = 0; i < 3; i++) {
      if (Number(left[i]) !== Number(right[i])) return Number(left[i]) > Number(right[i]);
    }
    return false;
  }
  static remind(tag: string, current: string, ignored: string, manual: boolean): boolean {
    return Policy.higher(tag, current) && (manual || ignored !== tag);
  }
  static warning(row: Source): string {
    return '所有者：' + row.repo.split('/')[0] + '\n仓库：' + row.repo.split('/')[1] +
      '\n应用：' + row.title + '\n包名：' + row.bundle + '\n通道：' + (row.preview ? '包含预发布版' : '仅正式版') +
      '\n\n启用后，安装器将从指定 GitHub 仓库下载新版本，并使用你的开发者签名自动更新应用，无需逐次确认。' +
      '\n\n如果仓库遭到入侵、转让或发布恶意版本，可能导致隐私泄露、数据损失等安全问题。SHA-256 校验用于核对文件完整性。\n\n请仅添加你信任的仓库。';
  }
}
