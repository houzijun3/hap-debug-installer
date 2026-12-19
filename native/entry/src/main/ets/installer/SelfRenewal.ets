import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { bundleManager, common } from '@kit.AbilityKit';
import { fileIo, fileUri, hash } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { InstallationHistory, InstallationRecord } from './InstallationHistory';
import { AccountService } from '../data/AccountService';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { AgcProfile } from '../data/AgcProfile';
import { HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { InstallJob } from '../jobs/InstallJob';
import { InstalledSigningExpiry } from '../jobs/InstalledSigningExpiry';
import { LocalBundles } from '../jobs/LocalBundles';
import { PackageArchive } from '../jobs/PackageArchive';

export class SelfRenewal {
  static readonly BUNDLE: string = 'io.github.houzijun3.hapdebuginstaller';
  private static preparing: Promise<InstallationRecord> | undefined;
  static prepare(context: common.UIAbilityContext, importedPath: string = ''): Promise<InstallationRecord> {
    if (SelfRenewal.preparing) return SelfRenewal.preparing;
    SelfRenewal.preparing = SelfRenewal.prepareLocked(context, importedPath)
      .finally(() => { SelfRenewal.preparing = undefined; });
    return SelfRenewal.preparing;
  }
  private static async releaseOriginal(context: common.UIAbilityContext, version: string): Promise<string> {
    if (!/^\d+\.\d+\.\d+$/.test(version)) throw new Error('当前版本没有正式发布原包，请手动导入');
    const client = http.createHttp();
    const path = context.cacheDir + '/self-original-' + version + '.hap';
    try {
      const root = 'https://github.com/houzijun3/hap-debug-installer/releases/download/v' + version + '/';
      const sums = await client.request(root + 'SHA256SUMS', { method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING, readTimeout: 30000, connectTimeout: 15000 });
      if (sums.responseCode !== 200) throw new Error('当前版本发布原包暂不可用，请手动导入');
      const name = 'hap-debug-installer-' + version + '-unsigned.hap';
      const line = String(sums.result).split('\n').find((item: string) => item.trim().endsWith(name));
      const expected = line?.trim().split(/\s+/)[0] ?? '';
      if (!/^[a-fA-F0-9]{64}$/.test(expected)) throw new Error('发布原包校验清单无效');
      const reply = await client.request(root + name, { method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER, maxLimit: 100 * 1024 * 1024,
        readTimeout: 120000, connectTimeout: 15000 });
      if (reply.responseCode !== 200 || !(reply.result instanceof ArrayBuffer)) throw new Error('原包下载失败');
      SigningIdentityRecovery.writeFile(path, reply.result);
      if ((await hash.hash(path, 'sha256')).toLowerCase() !== expected.toLowerCase()) throw new Error('发布原包摘要不匹配');
      return path;
    } catch (error) {
      if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
      throw error as Error;
    } finally { client.destroy(); }
  }
  private static async prepareLocked(context: common.UIAbilityContext, importedPath: string): Promise<InstallationRecord> {
    const account = await AccountService.current(context);
    if (!account) throw new Error('请先在“我的”登录华为开发者账号');
    const own = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_HAP_MODULE |
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_SIGNATURE_INFO);
    const current = LocalBundles.selfInstalledIdentity(SelfRenewal.BUNDLE);
    if (!current || own.name !== SelfRenewal.BUNDLE || !current.fingerprint) throw new Error('无法核对安装器自身身份');
    const previous = (await InstallationHistory.list(context)).find((row: InstallationRecord) => row.bundleName === own.name);
    if (previous?.pendingJobId) throw new Error('请先核对上次自身续签结果');
    if (!importedPath && previous?.autoRenew && previous.versionCode === own.versionCode && previous.installedAt === current.updateTime &&
      previous.fingerprint === current.fingerprint && previous.account === JSON.stringify([account.userId, account.teamId]) &&
      await InstallationHistory.validOriginal(context, previous)) return previous;
    let source = importedPath;
    if (!source) {
      const candidates: string[] = [];
      for (const module of own.hapModulesInfo) {
        candidates.push(module.codePath, module.codePath + '/entry.hap');
      }
      candidates.push(context.bundleCodeDir + '/entry.hap');
      for (const candidate of candidates) {
        try {
          if (!/\.hap$/.test(candidate) || !fileIo.statSync(candidate).isFile()) continue;
          const parsed = await PackageArchive.inspect(candidate);
          if (parsed.bundleName === own.name && parsed.versionCode === own.versionCode) { source = candidate; break; }
        } catch (_) { /* A bundle path may be hidden on this system. */ }
      }
    }
    const downloaded = !source;
    if (!source) source = await SelfRenewal.releaseOriginal(context, own.versionName);
    try {
      const parsed = await PackageArchive.inspect(source);
      DeviceEnvironment.requireCompatible(parsed.deviceTypes ?? []);
      if (parsed.bundleName !== own.name || parsed.versionCode !== own.versionCode) throw new Error('自身续签只接受当前安装版本的原包');
      const digest = (await hash.hash(source, 'sha256')).toLowerCase();
      const archive = await InstallationHistory.archive(context, source, digest);
      let expiry = 0;
      try {
        if (await AgcProfile.signingFingerprint(archive) === current.fingerprint &&
          (!current.appIdentifier || AgcProfile.appIdentifier(archive) === current.appIdentifier)) {
          const proof = new InstallJob(); proof.bundleName = own.name; proof.profilePath = archive; proof.profileSha256 = digest;
          expiry = await InstalledSigningExpiry.profileExpiry(proof);
        }
      } catch (_) { /* Unsigned release originals cannot prove the installed authorization. */ }
      const row = new InstallationRecord();
      row.bundleName = own.name; row.name = 'HAP调测安装器'; row.versionCode = own.versionCode;
      row.permissions = await PackageArchive.permissions(archive);
      row.versionName = own.versionName; row.sha256 = digest; row.originalPath = archive;
      row.account = JSON.stringify([account.userId, account.teamId]); row.installedAt = current.updateTime;
      row.fingerprint = current.fingerprint; row.expiresAt = expiry; row.events = previous?.events ?? [];
      const bridge = new HdcDeviceBridge(context);
      if (!await bridge.connected()) throw new Error('请先连接本机调试，再准备自身续签');
      const identity = await SigningIdentityRecovery.ensureForInstall(context, account);
      const profile = await AgcProfile.ensure(context, account, identity, own.name,
        await bridge.udid(), row.permissions);
      const sameCert = await AgcProfile.signingFingerprint(profile) === current.fingerprint;
      const sameApp = !!current.appIdentifier && AgcProfile.appIdentifier(profile) === current.appIdentifier;
      row.autoRenew = sameCert || sameApp;
      if (!row.autoRenew) row.lastError = '首次签名身份不兼容。请使用同一开发者账号和 AGC 应用身份首次签名，或导入与原签名配对的本机私钥。';
      else if (!expiry) row.lastError = '请核对授权有效期';
      const latest = (await InstallationHistory.list(context)).find((item: InstallationRecord) => item.bundleName === own.name);
      if (latest?.pendingJobId || latest?.installedAt !== previous?.installedAt || latest?.account !== previous?.account ||
        latest?.autoRenew !== previous?.autoRenew || latest?.sha256 !== previous?.sha256) {
        throw new Error('自身安装记录已变化，请重新检查');
      }
      if (latest && !latest.autoRenew) row.autoRenew = false;
      await InstallationHistory.update(context, row);
      return row;
    } finally {
      if (downloaded && fileIo.accessSync(source)) fileIo.unlinkSync(source);
    }
  }
}
