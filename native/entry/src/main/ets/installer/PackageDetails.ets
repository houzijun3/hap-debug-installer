import { fileIo } from '@kit.CoreFileKit';
import { readModuleJson, readNativeAbis } from 'libhap_core.so';
import { PackageArchive } from '../jobs/PackageArchive';
import type { PackageIdentity } from '../jobs/PackageInspector';
import type { InstallJob } from '../jobs/InstallJob';
import { DeviceSupportDisplay } from '../data/DeviceSupportDisplay';

type Fields = Record<string, Object>;

function text(value: Object | undefined): string {
  return typeof value === 'string' ? value.trim() : '';
}

function flag(value: Object | undefined): string {
  return value === true ? '是' : value === false ? '否' : '';
}

function api(app: Fields, prefix: string): string {
  const field = app[prefix + 'APIVersion'];
  const raw = typeof field === 'number' ? field : Number(text(field));
  if (!Number.isSafeInteger(raw) || raw <= 0 || raw % 1000 === 0) return '';
  const part = (key: string): number => {
    const value = app[prefix + key + 'APIVersion'];
    const n = typeof value === 'number' ? value : Number(text(value));
    return Number.isSafeInteger(n) && n > 0 ? n : 0;
  };
  const minor = part('Minor');
  const patch = part('Patch');
  return 'API ' + raw % 1000 + (minor || patch ? '.' + minor + '.' + patch : '');
}

function fileSize(path: string): string {
  try {
    const bytes = fileIo.statSync(path).size;
    if (bytes < 1024) return bytes + ' B';
    if (bytes < 1048576) return (bytes / 1024).toFixed(1) + ' KB';
    return (bytes / 1048576).toFixed(2) + ' MB';
  } catch (_) { return ''; }
}

export class DetailField {
  label: string;
  value: string;
  copy: boolean;
  constructor(label: string, value: string, copy: boolean = false) {
    this.label = label;
    this.value = value || '未声明';
    this.copy = copy && !!value;
  }
}

export class DetailGroup {
  title: string;
  rows: DetailField[];
  constructor(title: string, rows: DetailField[]) {
    this.title = title;
    this.rows = rows;
  }
}

class ModuleInfo {
  app: Fields = {};
  module: Fields = {};
  constructor(path: string) {
    try {
      const manifest = JSON.parse(readModuleJson(path)) as Fields;
      this.app = (manifest['app'] as Fields) ?? {};
      this.module = (manifest['module'] as Fields) ?? {};
    } catch (_) { /* Optional metadata must not prevent installation. */ }
  }
}

// A read-only preview snapshot: no file handles, sandbox paths or signed output.
export class PackageDetails {
  version: string = '';
  devices: string[] = [];
  groups: DetailGroup[] = [];

  static visible(stage: string, summary: string): boolean {
    return stage === 'ready' && !!summary;
  }

  static fileName(localName: string, asset: string, url: string): string {
    if (asset) return asset;
    if (!url) return localName;
    try {
      const path = url.split(/[?#]/)[0];
      const name = decodeURIComponent(path.substring(path.lastIndexOf('/') + 1));
      if (/^[^/\\]+\.(hap|app)$/i.test(name)) return name;
    } catch (_) {}
    return '';
  }

  static async capture(job: InstallJob, identity: PackageIdentity, name: string): Promise<PackageDetails> {
    const snapshot = new PackageDetails();
    snapshot.version = identity.versionName || String(identity.versionCode);
    const order = ['phone', 'tablet', '2in1', 'wearable', 'tv', 'car'];
    const rank = (t: string): number => order.includes(t) ? order.indexOf(t) : order.length;
    snapshot.devices = DeviceSupportDisplay.normalize(identity.deviceTypes)
      .sort((a: string, b: string) => rank(a) - rank(b));
    const path = job.cachePath;
    const paths = await PackageArchive.modulePaths(path).catch((): string[] => []);
    const modules = paths.map((p: string) => new ModuleInfo(p));
    const primary = modules.find((m: ModuleInfo) => m.module['name'] === identity.moduleName) ?? modules[0];
    const app: Fields = primary?.app ?? {};
    const abis: string[] = [];
    for (const p of paths) {
      try {
        for (const abi of readNativeAbis(p).split(',')) {
          if (abi && !abis.includes(abi)) abis.push(abi);
        }
      } catch (_) {}
    }
    snapshot.groups.push(new DetailGroup('基本信息', [
      new DetailField('包名', identity.bundleName, true),
      new DetailField('版本名称', identity.versionName),
      new DetailField('内部版本号', String(identity.versionCode)),
      new DetailField('开发者声明', text(app['vendor'])),
      new DetailField('应用类型', text(app['bundleType'])),
      new DetailField('安装包格式', PackageArchive.extension(path) === '.app' ? 'APP' : 'HAP'),
      new DetailField('原包大小', fileSize(path))
    ]));
    const targets = modules.filter((m: ModuleInfo) => m.module['type'] === 'entry');
    const sources = targets.length ? targets : modules;
    const levels = (prefix: string): string => {
      const values: string[] = [];
      for (const source of sources) {
        const value = api(source.app, prefix) || '未声明';
        if (!values.includes(value)) values.push(value);
      }
      return values.join('、');
    };
    snapshot.groups.push(new DetailGroup('SDK 信息', [
      new DetailField('最低 API', levels('min')),
      new DetailField('目标 API', levels('target')),
      new DetailField('编译 SDK', text(app['compileSdkVersion'])),
      new DetailField('SDK 类型', text(app['compileSdkType'])),
      new DetailField('API 发布类型', text(app['apiReleaseType']))
    ]));
    snapshot.groups.push(new DetailGroup('构建信息', [
      new DetailField('构建模式', text(app['buildMode'])),
      new DetailField('允许调试', flag(app['debug'])),
      new DetailField('原生库架构', abis.sort().join('、'))
    ]));
    modules.forEach((item: ModuleInfo, index: number) => {
      const mod = item.module;
      const rows = [
        new DetailField('模块名称', text(mod['name'])),
        new DetailField('模块类型', text(mod['type'])),
        new DetailField('入口能力', text(mod['mainElement'])),
        new DetailField('编译模式', text(mod['compileMode'])),
        new DetailField('运行时', text(mod['virtualMachine'])),
        new DetailField('随安装分发', flag(mod['deliveryWithInstall'])),
        new DetailField('免安装', flag(mod['installationFree']))
      ];
      if (modules.length > 1) {
        rows.push(new DetailField('声明终端', DeviceSupportDisplay.labels(DeviceSupportDisplay.normalize(mod['deviceTypes'])).join('、')));
        rows.push(new DetailField('最低 API', api(item.app, 'min')));
        rows.push(new DetailField('目标 API', api(item.app, 'target')));
      }
      snapshot.groups.push(new DetailGroup(modules.length > 1 ? '模块 ' + (index + 1) : '模块信息', rows));
    });
    snapshot.groups.push(new DetailGroup('文件信息', [
      new DetailField('原始文件名', name),
      new DetailField('SHA-256', job.expectedSha256, true)
    ]));
    return snapshot;
  }
}
