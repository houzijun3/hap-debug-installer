import { IdentitySyncService } from '../data/IdentitySyncService';
import { Deadline } from './Deadline';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { InstallationHistory } from '../installer/InstallationHistory';
import { AccountService } from '../data/AccountService';
import { ClassifiedFailure } from '../data/ServiceFailure';
import { isMissingCertificate } from '../data/CertificateRejection';
import { StorageBudget } from './StorageBudget';
import { PackageArchive } from './PackageArchive';
import { EditablePackage, PackageEditor } from './PackageEditor';
import { LocalBundles } from './LocalBundles';
import { SelfInstallRecovery } from './SelfInstallRecovery';
import { common } from '@kit.AbilityKit';
import { fileIo, hash } from '@kit.CoreFileKit';
import { hasSigningBlock, signHap, verifyHap } from 'libhap_core.so';
import { AgcProfile, ProfileRefreshOptions } from '../data/AgcProfile';
import { DeveloperAccount } from '../data/DeveloperAccount';
import { LocalSigningIdentity, SigningIdentityRecovery } from '../data/SigningIdentity';
import { PrivacyConsent } from '../data/PrivacyConsent';
import { AssetDownload } from './AssetDownload';
import { FailureKind, InstallJob, InstallStage, RecoveryEvidence } from './InstallJob';
import { JobFailure, JobPaths, JobRuntime, PackageIdentity } from './JobRunner';
import { JobStore } from './JobStore';
import { InstalledAppRegistry, InstalledSigningIdentity } from './InstalledAppRegistry';
import { checkCatalogIdentity, inspectPackage, PackageInspectError, PackageIdentity as InspectedIdentity, requestedPermissions } from './PackageInspector';
import { JobCancellation } from './JobCancellation';
import { InstallTaskState } from './InstallTaskState';
import { InstalledSigningExpiry } from './InstalledSigningExpiry';
import { InstallDeviceCompatibility } from './InstallDeviceCompatibility';
import { InstallPreflight } from './InstallPreflight';
import { UpdatePolicy } from '../data/UpdatePolicy';
import { I18n } from '../data/I18n';

// A concrete adapter must query the device after reconnecting. Installed
// version is the final proof; a successful HDC command alone is insufficient.
export interface NativeDeviceBridge {
  readonly isLocalDevice?: boolean;
  targetSnapshot?():string;
  connected(): Promise<boolean>;
  udid(): Promise<string>;
  installedVersion(bundleName: string): Promise<number>;
  installedState?(bundleName:string):Promise<InstalledSigningIdentity>;
  installedSigningIdentity(bundleName: string): Promise<InstalledSigningIdentity | undefined>;
  install(signedHapPath: string,
    onProgress?: (phase: string, sent: number, total: number) => void): Promise<void>;
  discardStaged(ticket: string): Promise<boolean>;
}

export class NativeJobRuntime implements JobRuntime {
  private context: common.UIAbilityContext;
  private store: JobStore;
  private account: DeveloperAccount | undefined;
  private device: NativeDeviceBridge;
  // These proofs live only for this runner invocation. A resumed job must
  // recheck its files, but the same private HAP need not be read twice here.
  private selectedPackagePath: string = '';
  private selectedPackageKey: string = '';
  private verifiedCachePath: string = '';
  private verifiedCacheSha256: string = '';
  private inspectedSourcePath: string = '';
  private inspectedSourceCacheSha256: string = '';
  private inspectedSourceSha256: string = '';
  private inspectedSourceSelection: string = '';
  private inspectedIdentity: InspectedIdentity | undefined;
  private freshlySignedPath: string = '';
  private freshlySignedProfileSha256: string = '';
  private confirmedSubmission: string = '';
  private confirmedRenewalIdentity: InstalledSigningIdentity | undefined = undefined;

  constructor(context: common.UIAbilityContext, store: JobStore,
    account: DeveloperAccount | undefined, device: NativeDeviceBridge) {
    this.context = context;
    this.store = store;
    this.account = account;
    this.device = device;
  }

  authorizationLane(): string {
    return JSON.stringify([this.context.filesDir, this.account?.userId ?? '', this.account?.teamId ?? '']);
  }

  private async packagePath(job: InstallJob): Promise<string> {
    const entry = job.sourceUrl.includes('#qingqi-package=') ? PackageArchive.selectedEntry(job.sourceUrl) : '';
    const key = JSON.stringify([job.cachePath, (job.expectedSha256 ?? '').toLowerCase(), entry]);
    if (this.selectedPackagePath.length > 0 && this.selectedPackageKey === key) return this.selectedPackagePath;
    let path = job.cachePath;
    if (entry) {
      const output = job.cachePath + '.package' + PackageArchive.extension(entry);
      path = await PackageArchive.extractSelected(job.cachePath, entry, output);
    }
    path = await PackageArchive.installablePath(path, job.cachePath + '.package.app', entry ? '' : job.expectedSha256);
    // The native signer and transport dispatch by canonical extension, too.
    if (path.endsWith('.app') && job.signedPath.length > 0 && !job.signedPath.endsWith('.app')) {
      job.signedPath = job.signedPath.replace(/\.(hap|app)$/i, '') + '.app';
      await this.store.save(job);
    }
    this.selectedPackagePath = path;
    this.selectedPackageKey = key;
    return this.selectedPackagePath;
  }

  private async packageIdentity(path: string): Promise<InspectedIdentity> {
    return path.endsWith('.app') ? PackageArchive.inspect(path) : inspectPackage(path);
  }

  async planPaths(job: InstallJob): Promise<JobPaths> {
    await new AssetDownload(this.context, this.store).planPaths(job);
    const paths = new JobPaths();
    paths.cachePath = job.cachePath;
    paths.signedPath = job.signedPath;
    return paths;
  }

  private async checkVersion(job: InstallJob): Promise<number> {
    let current: number;
    try { current = await this.device.installedVersion(job.bundleName); }
    catch (_) { throw new JobFailure(FailureKind.TRANSIENT, InstallPreflight.versionError(-1, job.versionCode)); }
    const reason = InstallPreflight.versionError(current, job.versionCode);
    if (reason) throw new JobFailure(InstallPreflight.knownVersion(current) ?
      FailureKind.INVALID_PACKAGE : FailureKind.TRANSIENT, reason);
    return current;
  }

  async preflight(job: InstallJob): Promise<string> {
    // Catalog metadata cannot establish the version of the selected bytes.
    if (job.renewalRequestedAt > 0) return '';
    const current = await this.checkVersion(job);
    if (current > 0 && job.appId > 0 && !job.forceInstall) {
      await UpdatePolicy.restore(this.context);
      if (UpdatePolicy.disabled(job.bundleName, InstallPreflight.device(job))) return 'skip-paused';
    }
    return '';
  }

  async inspectEvidence(job: InstallJob): Promise<RecoveryEvidence> {
    const evidence = new RecoveryEvidence();
    if(this.device.isLocalDevice!==false&&!job.installTarget&&SelfInstallRecovery.attemptedAt(job)&&LocalBundles.isSelfBundle(job.bundleName)){
      const own=LocalBundles.selfInstalledIdentity(job.bundleName);
      if(own&&await SelfInstallRecovery.confirmed(job,own)){
        evidence.installedVersionCode=own.versionCode;evidence.replacementConfirmed=true;
        job.installedUpdateTime=own.updateTime;job.installedFingerprint=own.fingerprint;return evidence;
      }
    }
    // The installed bundle is stronger completion evidence than a cached HAP.
    // Reopening an already completed local job need not hash and verify two
    // whole packages before it can show "installed".
    if (job.bundleName.length > 0 && job.versionCode > 0) {
      const local = this.device.isLocalDevice === false ? -1 : LocalBundles.liveInstalledVersion(job.bundleName);
      if (local > 0) evidence.installedVersionCode = local;
      // Only a completed task may reuse the installed version alone. Pending local
      // imports must verify their own package even if another source just installed it.
      if (local === job.versionCode && job.stage === InstallStage.INSTALLED && !job.reinstallRequired) return evidence;
    }
    evidence.verifiedCache = await new AssetDownload(this.context, this.store)
      .verifiedFileExists(job);
    if (evidence.verifiedCache) {
      this.rememberVerifiedCache(job);
      // Recovery can otherwise jump straight to a retained profile/signature.
      // Prompt from the actual source before recovery performs any AGC work.
      await this.inspectPackage(job);
    }
    // An old valid Profile is not proof that this renewal request was prepared.
    if (job.renewalRequestedAt > 0 && job.renewalPreparedAt !== job.renewalRequestedAt) return evidence;
    if (evidence.verifiedCache && this.usesOriginalInstaller(job)) {
      // 兼容旧版已签名制品。未签名制品以及已选本机证书的任务都必须走
      // 下方的 Profile、签名和恢复校验，不能把原包当成已签名。
      try {
        await verifyHap(job.cachePath);
        const original = await this.packageIdentity(await this.packagePath(job));
        evidence.verifiedSignature = original.bundleName === job.bundleName &&
          original.versionCode === job.versionCode;
        evidence.validProfile = evidence.verifiedSignature;
      } catch (_) {}
      if (evidence.verifiedSignature) {
        try { evidence.deviceConnected = await this.device.connected(); }
        catch (_) { evidence.deviceConnected = false; }
      }
      return evidence;
    }
    if (evidence.verifiedCache && this.account && job.profilePath.length > 0 &&
      job.deviceUdid.length > 0 &&
      fileIo.accessSync(job.profilePath)) {
      const identity = await SigningIdentityRecovery.forJob(this.context, this.account,
        job.signingCertId);
      if (identity) {
        const currentHash = (await hash.hash(job.profilePath, 'sha256')).toLowerCase();
        evidence.validProfile = currentHash === job.profileSha256 &&
          AgcProfile.valid(job.profilePath, job.bundleName, job.deviceUdid,
            identity.certificatePath,
            AgcProfile.effectiveAcls(await PackageArchive.permissions(await this.packagePath(job))));
        if (evidence.validProfile && (this.device.isLocalDevice !== false && LocalBundles.isSelfBundle(job.bundleName))) {
          evidence.validProfile = await this.profileMatchesInstalledInstaller(job.profilePath);
        }
        if (evidence.validProfile) await this.assertCompatibleUpdate(job);
      }
    }
    if (evidence.validProfile && job.signedProfileSha256 === job.profileSha256 &&
      job.signedPath.length > 0 && fileIo.accessSync(job.signedPath)) {
      try {
        await verifyHap(job.signedPath);
        const signed = await this.packageIdentity(job.signedPath);
        PackageArchive.release(job.signedPath);
        evidence.verifiedSignature = signed.bundleName === job.bundleName &&
          signed.versionCode === job.versionCode;
      } catch (_) {}
    }
    if (evidence.verifiedSignature || job.stage === InstallStage.INSTALLING ||
      job.stage === InstallStage.INSTALLED) {
      try {
        evidence.deviceConnected = await this.device.connected();
        if (evidence.deviceConnected && job.bundleName.length > 0) {
          evidence.installedVersionCode = await this.device.installedVersion(job.bundleName);
        }
      } catch (_) {
        evidence.deviceConnected = false;
      }
    }
    return evidence;
  }

  async downloadAndVerify(job: InstallJob): Promise<void> {
    PrivacyConsent.assertBusinessAllowed();
    if (job.sourceUrl === 'local') {
      if (!await new AssetDownload(this.context, this.store).verifiedFileExists(job)) {
        throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('本地 HAP 完整性已改变'));
      }
      this.rememberVerifiedCache(job);
      return;
    }
    try {
      await new AssetDownload(this.context, this.store).downloadAndVerify(job, undefined, async () => {
        this.selectedPackagePath = '';
        const identity = await this.packageIdentity(await this.packagePath(job));
        checkCatalogIdentity(job.catalogBundleName, job.catalogVersionCode, identity);
      });
    } catch (error) {
      throw new JobFailure(error instanceof PackageInspectError ? FailureKind.INVALID_PACKAGE :
        (error as ClassifiedFailure).failureKind ?? FailureKind.NETWORK, String(error));
    }
    this.rememberVerifiedCache(job);
  }

  async inspectPackage(job: InstallJob): Promise<PackageIdentity> {
    PrivacyConsent.assertBusinessAllowed();
    try {
      const sourcePath = await this.packagePath(job);
      const parsed = await this.packageIdentity(sourcePath);
      checkCatalogIdentity(job.catalogBundleName, job.catalogVersionCode, parsed);
      JobCancellation.assertActive(job.id);
      const cacheDigest = (job.expectedSha256 ?? '').toLowerCase();
      const selection = sourcePath === job.cachePath ? '' : PackageArchive.selectedEntry(job.sourceUrl);
      let sourceDigest: string;
      if (sourcePath === job.cachePath && /^[a-f0-9]{64}$/.test(cacheDigest)) {
        // The completed download or local import already hashed this exact HAP/APP.
        sourceDigest = cacheDigest;
      } else if (this.inspectedSourcePath === sourcePath &&
        this.inspectedSourceSelection === selection &&
        this.inspectedSourceCacheSha256 === cacheDigest && /^[a-f0-9]{64}$/.test(this.inspectedSourceSha256)) {
        sourceDigest = this.inspectedSourceSha256;
      } else {
        // ZIP digest belongs to its container; hash the extracted HAP/APP itself.
        // An APP stays whole here, never substituting one of its module HAPs.
        sourceDigest = (await hash.hash(sourcePath, 'sha256')).toLowerCase();
      }
      PrivacyConsent.assertBusinessAllowed();
      JobCancellation.assertActive(job.id);
      if (!/^[a-f0-9]{64}$/.test(sourceDigest)) throw new Error(I18n.t('安装原包摘要无效'));
      this.inspectedSourcePath = sourcePath;
      this.inspectedSourceCacheSha256 = cacheDigest;
      this.inspectedSourceSha256 = sourceDigest;
      this.inspectedSourceSelection = selection;
      job.packageSourceSha256 = sourceDigest;
      await this.assertPackageDeviceCompatibility(job, parsed);
      this.inspectedIdentity = parsed;
      const result = new PackageIdentity();
      result.bundleName = parsed.bundleName;
      result.versionCode = parsed.versionCode;
      result.versionName = parsed.versionName;
      result.moduleName = parsed.moduleName;
      result.mainAbility = parsed.mainAbility;
      return result;
    } catch (error) {
      if (error instanceof JobFailure) throw error;
      if (error instanceof PackageInspectError) {
        throw new JobFailure(FailureKind.INVALID_PACKAGE, error.message);
      }
      throw new JobFailure((error as ClassifiedFailure).failureKind ?? FailureKind.INVALID_PACKAGE, String(error));
    }
  }

  async ensureProfile(job: InstallJob): Promise<void> {
    PrivacyConsent.assertBusinessAllowed();
    JobCancellation.assertActive(job.id);
    await this.assertSourceDeviceCompatibility(job);
    if (job.renewalRequestedAt > 0) {
      if (!this.account) throw new JobFailure(FailureKind.ACCOUNT, I18n.t('请先登录华为开发者账号'));
      // Recovery may skip the normal inspection stage for a retained source.
      // Validate actual bytes against the renewal target before any AGC work.
      const parsed = await this.inspectPackage(job);
      if (parsed.bundleName !== job.bundleName || parsed.versionCode !== job.versionCode) {
        throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('续签原包与已安装应用的包名或内部版本号不一致'));
      }
      job.moduleName = parsed.moduleName; job.mainAbility = parsed.mainAbility;
      let installed: InstalledSigningIdentity | undefined;
      try { installed = await this.device.installedSigningIdentity(job.bundleName); }
      catch (error) {
        PrivacyConsent.assertBusinessAllowed();
        throw new JobFailure(FailureKind.DEVICE, I18n.t('请连接无线调试，核对待续签应用后继续：') + String(error));
      }
      this.assertRenewalTarget(job, installed);
      await IdentitySyncService.run(this.context, true).catch(() => {});
      JobCancellation.assertActive(job.id);
      // Resolve the deadline before deciding whether issuance is necessary.
      await this.ensureAccountProfile(job);
      return;
    }
    if ((this.device.isLocalDevice !== false && LocalBundles.isSelfBundle(job.bundleName))) {
      await this.verifyOriginalInstaller(job);
      const installed = LocalBundles.selfSigningFingerprint();
      const appIdentifier = LocalBundles.selfAppIdentifier();
      if (!installed && !appIdentifier) {
        throw new JobFailure(FailureKind.ACCOUNT, '无法读取当前安装器的签名身份，已暂停更新以避免覆盖失败');
      }
      const identity = this.account ?
        job.allowDataLoss || this.unsignedInstallerAsset(job) ?
          await SigningIdentityRecovery.ensureForInstall(this.context, this.account) :
          await SigningIdentityRecovery.restore(this.context, this.account) : undefined;
      if (identity) {
        try {
          await this.ensureAccountProfile(job, identity);
          if (job.allowDataLoss || this.unsignedInstallerAsset(job) ||
            await this.profileMatchesInstalledInstaller(job.profilePath)) return;
        } catch (error) {
          PrivacyConsent.assertBusinessAllowed();
          if (job.allowDataLoss || this.unsignedInstallerAsset(job)) {
            throw error instanceof Error ? error : new Error(String(error));
          }
        }
      }
      if (job.allowDataLoss || this.unsignedInstallerAsset(job)) {
        throw new JobFailure(FailureKind.ACCOUNT,
          I18n.t('未找到可用的本机签名身份，无法安全地准备安装器更新包'));
      }
      // 已签名的旧版制品仍可沿用原签名；系统安装器负责最终核验。
      job.profilePath = '';
      job.profileSha256 = '';
      job.signedProfileSha256 = '';
      await this.store.save(job);
      return;
    }
    if (!this.account) throw new JobFailure(FailureKind.ACCOUNT, I18n.t('请先登录华为开发者账号'));
    const identity = await SigningIdentityRecovery.ensureForInstall(this.context, this.account);
    JobCancellation.assertActive(job.id);
    await this.ensureAccountProfile(job, identity);
  }

  private async canRotate(job: InstallJob, certId: string, fingerprint: string): Promise<boolean> {
    if (!this.account || !job.renewalRequestedAt || job.installTarget || this.device.isLocalDevice === false ||
      !await this.device.connected()) return false;
    const scope = JSON.stringify([this.account.userId, this.account.teamId]);
    const rows = await InstallationHistory.list(this.context);
    const target = rows.find(row => row.bundleName === job.bundleName);
    if (!target?.autoRenew || target.fingerprint !== fingerprint || target.pendingJobId !== job.id || target.account !== scope ||
      target.sha256 !== job.expectedSha256 || target.versionCode !== job.versionCode) return false;
    const self = LocalBundles.selfSigningFingerprint();
    if (!self || (self === fingerprint && !rows.some(row =>
      LocalBundles.isSelfBundle(row.bundleName) && row.fingerprint === self))) return false;
    for (const row of rows) {
      if (row.fingerprint !== fingerprint && row.bundleName !== job.bundleName) continue;
      if (!row.autoRenew || row.account !== scope || (row.pendingJobId && row.pendingJobId !== job.id) ||
        !row.expiresAt || !await InstallationHistory.validOriginal(this.context, row)) return false;
      const current = await this.device.installedSigningIdentity(row.bundleName);
      if (!current?.appIdentifier || current.fingerprint !== row.fingerprint ||
        current.updateTime !== row.installedAt || current.versionCode !== row.versionCode) return false;
    }
    const jobs = await this.store.listAll();
    if (jobs.some(other => other.id !== job.id && other.signingCertId === certId &&
      ![InstallStage.INSTALLED, InstallStage.SKIPPED, InstallStage.TERMINAL_ERROR].includes(other.stage))) return false;
    const active = await AccountService.current(this.context);
    JobCancellation.assertActive(job.id);
    return !!active && active.userId === this.account.userId && active.teamId === this.account.teamId &&
      active.site === this.account.site && active.jwtToken === this.account.jwtToken;
  }

  private async ensureAccountProfile(job: InstallJob, identity?: LocalSigningIdentity): Promise<void> {
    PrivacyConsent.assertBusinessAllowed();
    if (!this.account) throw new JobFailure(FailureKind.ACCOUNT, I18n.t('请先登录华为开发者账号'));
    JobCancellation.assertActive(job.id);
    let udid = '';
    try { udid = await this.device.udid();
      if(job.installTarget&&this.device.targetSnapshot)job.installTarget=this.device.targetSnapshot();
    }
    catch (_) {
      PrivacyConsent.assertBusinessAllowed();
      throw new JobFailure(FailureKind.DEVICE, I18n.t('请重新连接无线调试后继续'));
    }
    if (udid.length === 0) {
      throw new JobFailure(FailureKind.DEVICE, I18n.t('设备 UDID 尚未可用'));
    }
    let selected = identity;
    let renewalInstalled: InstalledSigningIdentity | undefined;
    let fingerprint = (this.device.isLocalDevice !== false && LocalBundles.isSelfBundle(job.bundleName)) ?
      LocalBundles.selfSigningFingerprint() : '';
    try {
      const installed = await this.device.installedSigningIdentity(job.bundleName);
      renewalInstalled = installed;
      if (installed?.fingerprint.length === 64) fingerprint = installed.fingerprint;
    } catch (error) {
      PrivacyConsent.assertBusinessAllowed();
      if (job.renewalRequestedAt > 0) throw new JobFailure(FailureKind.DEVICE,
        I18n.t('请连接无线调试，核对待续签应用后继续：') + String(error));
      /* 普通安装的身份查询失败由系统安装器最终裁决。 */
    }
    if (job.renewalRequestedAt > 0) {
      this.assertRenewalTarget(job, renewalInstalled);
      if (job.renewalPreparedAt !== job.renewalRequestedAt && renewalInstalled) {
        const candidates = [job, ...await this.store.listAll()];
        for (const previous of candidates) {
          if (previous.bundleName !== job.bundleName || previous.versionCode !== job.versionCode ||
            (previous !== job && (previous.stage !== InstallStage.INSTALLED ||
              previous.installedUpdateTime !== renewalInstalled.updateTime ||
              previous.installedFingerprint !== renewalInstalled.fingerprint)) || !previous.profilePath) continue;
          try {
            if (await AgcProfile.signingFingerprint(previous.profilePath) !== renewalInstalled.fingerprint) continue;
            // The leaf certificate may end before the Profile's advertised
            // date. Compare the verified effective deadline, otherwise renewal
            // needlessly rotates a perfectly usable certificate.
            job.renewalPreviousExpiry = Math.max(job.renewalPreviousExpiry,
              await InstalledSigningExpiry.profileExpiry(previous));
          } catch (_) { /* 其他工具的 Profile 可能不可读取，不能虚构原有效期。 */ }
        }
        await this.store.save(job);
      }
    }
    const guard = (id: string, fp: string): Promise<boolean> => this.canRotate(job, id, fp);
    // A revoked leaf no longer grants its advertised remaining lifetime.
    const replaced = job.renewalRequestedAt > 0 && fingerprint.length === 64 &&
      (await SigningIdentityRecovery.rotatedLeaves(this.context, this.account)).includes(fingerprint);
    const minimumExpiry = Math.max(Math.floor(Date.now() / 1000) + 3600,
      replaced ? 0 : job.renewalPreviousExpiry || 0);
    if (fingerprint.length === 64) {
      try {
        const matched = await SigningIdentityRecovery.matchingInstalledCertificate(
          this.context, this.account, fingerprint);
        if (matched && (!(job.renewalRequestedAt > 0) || matched.certExpiry > minimumExpiry)) selected = matched;
      } catch (error) {
        // AGC 列表或下载失败是“未知”，不能当成找不到匹配证书。
        throw new JobFailure((error as ClassifiedFailure).failureKind ?? FailureKind.ACCOUNT,
          I18n.t('暂时无法核实可复用证书，已暂停更新以保护应用数据：') + String(error));
      }
    }
    if (job.renewalRequestedAt > 0 && (!selected || selected.certExpiry <= minimumExpiry)) {
      selected = await SigningIdentityRecovery.ensureForRenewal(this.context, this.account, minimumExpiry, guard);
    }
    if (!selected) throw new JobFailure(FailureKind.ACCOUNT, '请先准备签名身份');
    selected = await SigningIdentityRecovery.pinForJob(this.context, selected);
    JobCancellation.assertActive(job.id);
    job.signingCertId = selected.certId;
    let refresh: ProfileRefreshOptions | undefined;
    if (job.renewalRequestedAt > 0) {
      refresh = new ProfileRefreshOptions();
      refresh.requestId = job.renewalRequestedAt.toString(36);
      refresh.minimumExpiry = minimumExpiry;
    }
    const permissions = await PackageArchive.permissions(await this.packagePath(job));
    try {
      job.profilePath = await AgcProfile.ensure(this.context, this.account, selected,
        job.bundleName, udid, permissions, refresh);
    } catch (error) {
      if (!isMissingCertificate(error as Error)) throw error as Error;
      JobCancellation.assertActive(job.id);
      selected = await SigningIdentityRecovery.recoverRejectedCertificate(this.context, this.account,
        selected.certId, job.renewalRequestedAt > 0 ? minimumExpiry : 0, guard);
      JobCancellation.assertActive(job.id);
      selected = await SigningIdentityRecovery.pinForJob(this.context, selected);
      JobCancellation.assertActive(job.id);
      // 只清除这条任务的派生引用。下载包、旧私钥、其他应用的本地 Profile 均保留。
      job.signingCertId = selected.certId;
      job.profilePath = ''; job.profileSha256 = ''; job.signedProfileSha256 = '';
      job.renewalPreparedAt = 0;
      await this.store.save(job);
      JobCancellation.assertActive(job.id);
      // 每次准备仅恢复一次；再次拒绝交给既有的等待/错误处理，不递归申请。
      job.profilePath = await AgcProfile.ensure(this.context, this.account, selected,
        job.bundleName, udid, permissions, refresh);
    }
    job.deviceUdid = udid;
    job.profileSha256 = (await hash.hash(job.profilePath, 'sha256')).toLowerCase();
    if (job.renewalRequestedAt > 0) {
      job.renewalExpiresAt = AgcProfile.effectiveExpiry(job.profilePath, selected.certExpiry);
      if (!(job.renewalExpiresAt > minimumExpiry)) throw new JobFailure(FailureKind.TRANSIENT, '新授权未延长有效期');
      job.renewalPreparedAt = job.renewalRequestedAt;
    }
    await this.store.save(job);
    await this.assertCompatibleUpdate(job);
  }

  private assertRenewalTarget(job: InstallJob, installed: InstalledSigningIdentity | undefined): void {
    if (!installed || installed.versionCode <= 0) {
      throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('本机未安装该应用，无法续签，请使用普通签装'));
    }
    if (installed.versionCode !== job.versionCode) {
      throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('续签需要与已安装应用相同版本的安装包，请重新选择'));
    }
    if (installed.fingerprint.length !== 64 && !installed.appIdentifier) {
      throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('无法核对已安装应用的签名身份，已保留旧应用'));
    }
    if (!Number.isFinite(installed.updateTime) || installed.updateTime <= 0) {
      throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('无法核对应用安装时间，请刷新应用信息后再续签'));
    }
  }

  private async assertCompatibleUpdate(job: InstallJob): Promise<void> {
    PrivacyConsent.assertBusinessAllowed();
    // 对外部侧载的旧版本也一样：本机证书可覆盖的条件是 appId（同证书）或
    // appIdentifier 相同。提前发现冲突，避免重签、传包后才卡在安装阶段。
    let installed: InstalledSigningIdentity | undefined;
    try { installed = await this.device.installedSigningIdentity(job.bundleName); }
    catch (error) {
      PrivacyConsent.assertBusinessAllowed();
      if (job.renewalRequestedAt > 0) throw new JobFailure(FailureKind.DEVICE,
        I18n.t('无线调试连接不可用，无法核对续签身份：') + String(error));
      /* 普通安装无法读取时仍交给系统安装器作最终校验。 */
    }
    if (installed === undefined && (this.device.isLocalDevice !== false && LocalBundles.isSelfBundle(job.bundleName))) {
      installed = new InstalledSigningIdentity();
      installed.fingerprint = LocalBundles.selfSigningFingerprint();
      installed.appIdentifier = LocalBundles.selfAppIdentifier();
    }
    if (installed !== undefined) {
      const candidateFingerprint = await AgcProfile.signingFingerprint(job.profilePath);
      const candidateIdentifier = AgcProfile.appIdentifier(job.profilePath);
      const sameCertificate = installed.fingerprint.length === 64 &&
        candidateFingerprint === installed.fingerprint;
      const sameApp = installed.appIdentifier.length > 0 &&
        candidateIdentifier.length > 0 && candidateIdentifier === installed.appIdentifier;
      if (!sameCertificate && !sameApp) {
        InstallPreflight.wait(job,'signature',installed);
        if (job.allowDataLoss) { job.allowDataLoss = false; await this.store.save(job); }
        if (job.renewalRequestedAt > 0) throw new JobFailure(FailureKind.CONFIRMATION,
          I18n.t('当前签名身份无法保留数据续签，原应用已保留。'));
        throw new JobFailure(FailureKind.CONFIRMATION,
          I18n.t('未找到可保留数据的签名身份，原应用已保留。'));
      }
    }
  }

  async sign(job: InstallJob): Promise<void> {
    PrivacyConsent.assertBusinessAllowed();
    JobCancellation.assertActive(job.id);
    if (!this.cacheVerifiedInThisRun(job) &&
      !await new AssetDownload(this.context, this.store).verifiedFileExists(job)) {
      throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('原始 HAP 的 SHA-256 已改变'));
    }
    this.rememberVerifiedCache(job);
    await this.assertSourceDeviceCompatibility(job);
    if (this.usesOriginalInstaller(job)) return;
    if (!this.account) throw new JobFailure(FailureKind.ACCOUNT, I18n.t('请先登录华为开发者账号'));
    const identity = await SigningIdentityRecovery.forJob(this.context, this.account,
      job.signingCertId);
    if (!identity || job.profilePath.length === 0 || job.profileSha256.length === 0 ||
      (await hash.hash(job.profilePath, 'sha256')).toLowerCase() !== job.profileSha256) {
      throw new JobFailure(FailureKind.ACCOUNT, I18n.t('签名材料已改变，请重新准备设备授权'));
    }
    const path = await this.packagePath(job);
    await StorageBudget.require(this.context.filesDir, PackageArchive.workingBytes(path));
    let workspace = '';
    let input = path;
    try {
      const name = job.catalogDisplayName?.trim();
      const original = this.inspectedIdentity;
      if (name && original && original.displayName !== name && job.appId > 0 && !LocalBundles.isSelfBundle(job.bundleName)) {
        // A multi-device batch can share its downloaded HAP/APP. PackageEditor
        // owns temporary siblings, so only give it a verified private copy.
        const draft = new EditablePackage();
        try {
          workspace = await fileIo.mkdtemp(this.context.cacheDir + '/listing-label-XXXXXX');
          draft.path = workspace + '/source' + PackageArchive.extension(path);
          draft.identity = original;
          await fileIo.copyFile(path, draft.path);
          if ((await hash.hash(draft.path, 'sha256')).toLowerCase() !== job.packageSourceSha256) {
            throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('原始 HAP 的 SHA-256 已改变'));
          }
          input = await PackageEditor.edit(draft, name, '');
        } catch (error) {
          if (error instanceof JobFailure) throw error;
          console.warn('Could not apply publisher label; signing the original package.');
        } finally {
          if (draft.path) PackageArchive.release(draft.path);
        }
      }
      PrivacyConsent.assertBusinessAllowed();
      JobCancellation.assertActive(job.id);
      await signHap(input, job.signedPath, identity.privateKeyPath, identity.certificatePath, job.profilePath);
    } finally {
      PackageArchive.release(path);
      if (workspace) await fileIo.rmdir(workspace).catch(() => {});
    }
    PrivacyConsent.assertBusinessAllowed();
    // The native signer verifies the complete pending HAP before atomically
    // moving it to signedPath. Repeating verifyHap immediately is another full
    // package read; recovery in a later invocation still verifies normally.
    this.freshlySignedPath = job.signedPath;
    this.freshlySignedProfileSha256 = job.profileSha256;
    job.signedProfileSha256 = job.profileSha256;
    await this.store.save(job);
  }

  async verifySignature(job: InstallJob): Promise<void> {
    if (this.usesOriginalInstaller(job)) {
      await this.verifyOriginalInstaller(job);
      await verifyHap(job.cachePath);
      return;
    }
    if (this.freshlySignedPath !== job.signedPath ||
      this.freshlySignedProfileSha256 !== job.profileSha256) {
      await verifyHap(job.signedPath);
    }
    const signed = await this.packageIdentity(job.signedPath);
    PackageArchive.release(job.signedPath);
    if (signed.bundleName !== job.bundleName || signed.versionCode !== job.versionCode ||
      job.signedProfileSha256 !== job.profileSha256) {
      throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('签名包与原始 HAP 或设备授权不一致'));
    }
  }

  private async verifyOriginalInstaller(job: InstallJob): Promise<void> {
    try {
      if (!this.cacheVerifiedInThisRun(job) &&
        !await new AssetDownload(this.context, this.store).verifiedFileExists(job)) {
        throw new Error(I18n.t('更新包的下载摘要已改变'));
      }
      const original = await this.packageIdentity(await this.packagePath(job));
      if (original.bundleName !== job.bundleName || original.versionCode !== job.versionCode) {
        throw new Error(I18n.t('更新包的应用身份与目录不一致'));
      }
    } catch (error) {
      throw new JobFailure(FailureKind.INVALID_PACKAGE,
        I18n.t('安装器更新包的内容或应用身份无效：') + String(error));
    }
  }

  private unsignedInstallerAsset(job: InstallJob): boolean {
    return !hasSigningBlock(job.cachePath);
  }

  private usesOriginalInstaller(job: InstallJob): boolean {
    return (this.device.isLocalDevice !== false && LocalBundles.isSelfBundle(job.bundleName)) &&
      !(job.renewalRequestedAt > 0) && !job.allowDataLoss &&
      !this.unsignedInstallerAsset(job) && job.profilePath.length === 0;
  }

  private async profileMatchesInstalledInstaller(path: string): Promise<boolean> {
    const installed = LocalBundles.selfSigningFingerprint();
    const appIdentifier = LocalBundles.selfAppIdentifier();
    // HarmonyOS 的更新和保留数据重装规则是 appId 或 appIdentifier 任一相同。
    // 同一证书且同包名可保持 appId；AGC 的 appIdentifier 相同也允许证书轮换。
    return (installed.length === 64 &&
      await AgcProfile.signingFingerprint(path) === installed) ||
      (appIdentifier.length > 0 && AgcProfile.appIdentifier(path) === appIdentifier);
  }

  private rememberVerifiedCache(job: InstallJob): void {
    this.verifiedCachePath = job.cachePath;
    this.verifiedCacheSha256 = job.expectedSha256;
  }

  private async assertSourceDeviceCompatibility(job: InstallJob): Promise<void> {
    if (this.inspectedIdentity !== undefined && this.inspectedSourcePath.length > 0 &&
      this.inspectedSourcePath === await this.packagePath(job) &&
      this.inspectedSourceSelection === (job.sourceUrl.includes('#qingqi-package=') ?
        PackageArchive.selectedEntry(job.sourceUrl) : '') &&
      this.inspectedSourceCacheSha256 === (job.expectedSha256 ?? '').toLowerCase()) {
      await this.assertPackageDeviceCompatibility(job, this.inspectedIdentity);
      return;
    }
    await this.inspectPackage(job);
  }

  private async assertPackageDeviceCompatibility(job: InstallJob, parsed: InspectedIdentity): Promise<void> {
    try { DeviceEnvironment.requireSystem(parsed); }
    catch (error) { throw new JobFailure(FailureKind.INVALID_PACKAGE, (error as Error).message); }
    try { DeviceEnvironment.requireCompatible(parsed.deviceTypes ?? []); }
    catch (error) { throw new JobFailure(FailureKind.COMPATIBILITY, (error as Error).message); }
    if (!(parsed.deviceTypes?.length > 0)) return;
    if (!this.cacheVerifiedInThisRun(job)) {
      if (!await new AssetDownload(this.context, this.store).verifiedFileExists(job)) {
        throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('原始安装包的 SHA-256 已改变'));
      }
      this.rememberVerifiedCache(job);
    }
    const previous = job.deviceCompatibilityFingerprint ?? '';
    const title=parsed.displayName||job.assetName||parsed.bundleName;
    let pending='';
    if(job.batchId)pending=InstallDeviceCompatibility.pendingPackageConsent(job,parsed.deviceTypes,title);
    else if(!await InstallDeviceCompatibility.confirmPackage(job,parsed.deviceTypes,title)){
      job.reinstallRequired=true;
      throw new JobFailure(FailureKind.COMPATIBILITY,'设备适配确认已取消，点击继续安装可重新确认');
    }
    PrivacyConsent.assertBusinessAllowed();
    JobCancellation.assertActive(job.id);
    if (pending) {
      // A paused request is not completion evidence for an already installed
      // build, and must never resume merely because account/device state changed.
      job.reinstallRequired = true;
      job.conflictKind='compatibility';job.conflictState=pending;
      throw new JobFailure(FailureKind.CONFIRMATION, I18n.t('等待确认此设备是否继续安装'));
    }
    if (job.deviceCompatibilityFingerprint !== previous) await this.store.save(job);
  }

  private cacheVerifiedInThisRun(job: InstallJob): boolean {
    return this.verifiedCachePath.length > 0 &&
      this.verifiedCachePath === job.cachePath &&
      this.verifiedCacheSha256 === job.expectedSha256;
  }

  async ensureDevice(): Promise<boolean> {
    PrivacyConsent.assertBusinessAllowed();
    const connected = await this.device.connected();
    PrivacyConsent.assertBusinessAllowed();
    return connected;
  }

  async install(job: InstallJob): Promise<void> {
    PrivacyConsent.assertBusinessAllowed();
    JobCancellation.assertActive(job.id);
    await this.assertSourceDeviceCompatibility(job);
    if(this.device.isLocalDevice!==false&&!job.installTarget&&LocalBundles.isSelfBundle(job.bundleName)&&
      !(job.renewalRequestedAt>0)&&!(job.replacementInstallBaseline>0)){
      // Persist before the platform can kill this process, including appId=0
      // imports. The next process can verify the update locally.
      const own=LocalBundles.selfInstalledIdentity(job.bundleName);
      if(own&&own.updateTime>0){job.replacementInstallBaseline=own.updateTime;await this.store.save(job);}
    }
    if (job.renewalRequestedAt > 0) {
      // A timeout/navigation/restart may hide the system's success response.
      if (job.renewalInstallBaseline > 0) {
        if (await this.confirmRenewal(job)) return;
        throw new JobFailure(FailureKind.TRANSIENT, '上次续签结果尚未确认');
      }
      const installed = await this.device.installedSigningIdentity(job.bundleName);
      this.assertRenewalTarget(job, installed);
      if (job.renewalPreparedAt !== job.renewalRequestedAt ||
        job.renewalExpiresAt <= Date.now() / 1000 + 3600) {
        throw new JobFailure(FailureKind.INVALID_PACKAGE, I18n.t('续签授权尚未核对或已失效，旧应用已保留'));
      }
      await this.assertCompatibleUpdate(job);
      if (this.account && LocalBundles.isSelfBundle(job.bundleName)) {
        const changed = await SigningIdentityRecovery.rotatedLeaves(this.context, this.account);
        const scope = JSON.stringify([this.account.userId, this.account.teamId]);
        if (changed.length && (await InstallationHistory.list(this.context)).some(row =>
          row.bundleName !== job.bundleName && row.account === scope && row.autoRenew && changed.includes(row.fingerprint))) {
          throw new JobFailure(FailureKind.TRANSIENT, '正在为关联应用续签，稍后继续自身续签');
        }
      }
      if (job.renewalInstallBaseline <= 0) job.renewalInstallBaseline = installed?.updateTime ?? 0;
      await this.store.save(job);
    }
    if ((job.stagedTicket ?? '').length > 0) {
      throw new JobFailure(FailureKind.CONFIRMATION, '旧版重装任务不再执行，原应用已保留');
    }
    const path = this.usesOriginalInstaller(job) ? job.cachePath : job.signedPath;
    if (job.allowDataLoss) {
      throw new JobFailure(FailureKind.CONFIRMATION, '无法保留数据覆盖安装，原应用已保留');
    }
    JobCancellation.assertActive(job.id);
    try {
      const progress = (phase: string, sent: number, total: number): void =>
        InstallTaskState.installProgress(job.id, phase, sent, total);
      await this.installWithRecovery(job, path, progress);
      this.confirmedSubmission = job.id;
      InstallTaskState.installProgress(job.id, 'verifying', 0, 0);
    }
    catch (error) {
      PrivacyConsent.assertBusinessAllowed();
      if (error instanceof JobFailure) throw error;
      const reason = String(error);
      // A package manager rejection is final even if the transport closes afterwards.
      if (/\bcode\s*[:=]\s*9568297\b|older\s+sdk\s+version\s+in\s+the\s+device/i.test(reason)) {
        throw new JobFailure(FailureKind.INVALID_PACKAGE, '本机系统版本过低，请升级系统或选择兼容的安装包');
      }
      if (!job.allowDataLoss && /9568264/.test(reason)) {
        const installed=await this.device.installedSigningIdentity(job.bundleName);
        if(installed)InstallPreflight.wait(job,'signature',installed);
        if (job.renewalRequestedAt > 0) throw new JobFailure(FailureKind.CONFIRMATION,
          I18n.t('系统拒绝保留数据续签，原应用已保留。'));
        throw new JobFailure(FailureKind.CONFIRMATION,
          I18n.t('系统拒绝覆盖安装：签名身份不一致，原应用已保留。'));
      }
      if (/\bcode\s*[:=]\s*95\d{5}\b/i.test(reason)) throw error as Error;
      if (!await this.device.connected()) {
        throw new JobFailure(FailureKind.DEVICE, '本机调试已断开，安装结果尚未确认');
      }
      throw new Error(String(error));
    }
  }

  /** A lost receipt permits read-only probes, never a second device submission. */
  private async installWithRecovery(job: InstallJob, path: string,
    progress: (phase: string, sent: number, total: number) => void): Promise<void> {
    let baseline: InstalledSigningIdentity | undefined;
    let baselineKnown = false;
    if (job.reinstallRequired && !(job.renewalRequestedAt > 0)) {
      try {
        baseline = await this.device.installedSigningIdentity(job.bundleName);
        baselineKnown = true;
      } catch (_) {}
    }
    JobCancellation.assertActive(job.id);
    try {
      if (job.installTarget || this.device.isLocalDevice === false) throw new Error('仅允许安装到本机');
      const account = await AccountService.current(this.context);
      if (!this.account || !account || this.account.userId !== account.userId || this.account.teamId !== account.teamId) {
        throw new JobFailure(FailureKind.ACCOUNT, '签名账号已变化，请重新确认安装');
      }
      if (job.renewalRequestedAt > 0) {
        const row = (await InstallationHistory.list(this.context)).find(item => item.bundleName === job.bundleName);
        const actual = await this.device.installedSigningIdentity(job.bundleName);
        if (!row || row.pendingJobId !== job.id || row.account !== JSON.stringify([account.userId, account.teamId]) ||
          row.versionCode !== job.versionCode || row.sha256 !== job.expectedSha256 || !actual || actual.versionCode !== row.versionCode ||
          !row.fingerprint || actual.fingerprint !== row.fingerprint || actual.updateTime !== row.installedAt) {
          throw new JobFailure(FailureKind.CONFIRMATION, '安装记录已变化，原应用已保留');
        }
      } else {
        // Read the device again after all asynchronous account and queue checks.
        await this.checkVersion(job);
      }
      JobCancellation.assertActive(job.id);
      await this.device.install(path, progress);
      return;
    } catch (error) {
      PrivacyConsent.assertBusinessAllowed();
      JobCancellation.assertActive(job.id);
      // A real signature, authorization, storage or package rejection cannot
      // be repaired by resubmitting the same bytes. Unknown errors stay visible.
      if (!this.recoverableInstallError(error as Error)) throw error as Error;
      const end = Date.now() + 15000;
      if (!await Deadline.wait(() => this.device.connected(), end - Date.now(), '安装结果核对超时')) throw error as Error;
      progress('verifying', 0, 0);
      // The daemon can finish after its receipt is lost. Confirm before any
      // repeat; same-version edits/renewals need stronger proof than a version.
      for (let probe = 0; probe < 3; probe++) {
        JobCancellation.assertActive(job.id);
        try {
          const confirmed = await Deadline.wait(() => this.installResultAfterError(job, baseline, baselineKnown),
            end - Date.now(), '安装结果核对超时');
          JobCancellation.assertActive(job.id);
          if (confirmed) return;
        } catch (_) { throw error as Error; }
        if (probe < 2) {
          await new Promise<void>((resolve: () => void) => setTimeout(resolve, probe === 0 ? 300 : 700));
        }
      }
      throw error as Error;
    }
  }

  private recoverableInstallError(error: Error): boolean {
    if (error instanceof JobFailure || (error as ClassifiedFailure).failureKind !== undefined) return false;
    const reason = String(error);
    if (/\bcode\s*:\s*[1-9]\d*|signature|certificate|profile|private\s*key|unauthorized|permission|denied|EACCES|EPERM|no space|ENOSPC|read.only|not found|no such file|invalid (?:package|bundle|hap)/i.test(reason)) return false;
    return /check[\s_-]*dir\s*(?:failed|failure|error)|(?:APP module transfer|replacement package transfer) checksum differs|HDC command timed out|Timeout waiting for (?:app install result|AppBegin)|设备未在 60 秒内开始安装|Response channel closed|\bChannel closed\b|connection (?:reset|aborted)|broken pipe|peer closed|Expected AppBegin, got Kernel(?:ChannelClose|Echo)/i.test(reason);
  }

  private async installResultAfterError(job: InstallJob,
    baseline: InstalledSigningIdentity | undefined, baselineKnown: boolean): Promise<boolean> {
    if (await this.installedVersion(job.bundleName) !== job.versionCode) return false;
    if (job.renewalRequestedAt > 0) return this.confirmRenewal(job);
    if (job.appId > 0 && job.reinstallRequired) return this.confirmReplacement(job);
    if (!job.reinstallRequired) return true;
    if (!baselineKnown || !job.profilePath) return false;
    const installed = await this.device.installedSigningIdentity(job.bundleName);
    return installed !== undefined && installed.versionCode === job.versionCode &&
      installed.updateTime > (baseline?.updateTime ?? 0) &&
      installed.fingerprint === await AgcProfile.signingFingerprint(job.profilePath);
  }

  async installedVersion(bundleName: string): Promise<number> {
    PrivacyConsent.assertBusinessAllowed();
    const local = this.device.isLocalDevice === false ? -1 : LocalBundles.liveInstalledVersion(bundleName);
    if (LocalBundles.isKnown(local)) {
      await InstalledAppRegistry.load(this.context);
      const name = LocalBundles.installedVersionName(bundleName, local);
      const changed = InstalledAppRegistry.version(bundleName) !== local ||
        InstalledAppRegistry.versionName(bundleName, local) !== name;
      InstalledAppRegistry.remember(bundleName, local, name);
      if (changed) await InstalledAppRegistry.persist(this.context);
      return local;
    }
    try { return await this.device.installedVersion(bundleName); }
    catch (error) {
      PrivacyConsent.assertBusinessAllowed();
      if (!await this.device.connected()) {
        throw new JobFailure(FailureKind.DEVICE, I18n.t('无线调试已断开，请重新连接后继续'));
      }
      throw new Error(String(error));
    }
  }

  async confirmRenewal(job: InstallJob): Promise<boolean> {
    let installed: InstalledSigningIdentity | undefined;
    try { installed = this.device.isLocalDevice!==false&&!job.installTarget&&LocalBundles.isSelfBundle(job.bundleName)?
      LocalBundles.selfInstalledIdentity(job.bundleName):await this.device.installedSigningIdentity(job.bundleName); }
    catch (error) { throw new JobFailure(FailureKind.DEVICE, I18n.t('无线调试连接不可用，续签结果尚未核实：') + String(error)); }
    const confirmed = installed !== undefined && installed.versionCode === job.versionCode &&
      job.renewalInstallBaseline > 0 && installed.updateTime > job.renewalInstallBaseline &&
      installed.fingerprint === await AgcProfile.signingFingerprint(job.profilePath);
    this.confirmedRenewalIdentity = confirmed ? installed : undefined;
    return confirmed;
  }

  /** 同内部编号的新发行包，必须确认覆盖发生；旧版本号本身不是成功证据。 */
  async confirmReplacement(job: InstallJob): Promise<boolean> {
    let installed: InstalledSigningIdentity | undefined;
    try { installed = this.device.isLocalDevice!==false&&!job.installTarget&&LocalBundles.isSelfBundle(job.bundleName)?
      LocalBundles.selfInstalledIdentity(job.bundleName):await this.device.installedSigningIdentity(job.bundleName); }
    catch (error) {
      if (this.confirmedSubmission === job.id) return await this.installedVersion(job.bundleName) === job.versionCode;
      throw new JobFailure(FailureKind.DEVICE, I18n.t('相同编号更新结果尚未核实，请连接无线调试后继续：') + String(error));
    }
    if (installed === undefined || installed.updateTime <= 0 || !(job.replacementInstallBaseline > 0)) {
      return this.confirmedSubmission === job.id && await this.installedVersion(job.bundleName) === job.versionCode;
    }
    const confirmed = installed.versionCode === job.versionCode && installed.updateTime > job.replacementInstallBaseline &&
      (!job.profilePath || installed.fingerprint === await AgcProfile.signingFingerprint(job.profilePath));
    if (confirmed) {
      job.installedUpdateTime = installed.updateTime;
      job.installedFingerprint = installed.fingerprint;
    }
    return confirmed;
  }

  async rememberInstalledAuthorization(job: InstallJob): Promise<void> {
    if(this.confirmedSubmission===job.id&&this.device.installedState){
      try{
        const state=await this.device.installedState(job.bundleName);
        if(state.versionCode===job.versionCode){job.installedUpdateTime=state.updateTime;job.installedFingerprint=state.fingerprint;}
      }catch(_){ /* Display metadata must not turn a confirmed install into failure. */ }
    }
    if (!job.profilePath || this.device.isLocalDevice === false) return;
    if (job.renewalRequestedAt > 0 && this.confirmedRenewalIdentity !== undefined) {
      // confirmRenewal already obtained fresh system evidence. Its timestamp
      // can precede the retry's INSTALLING mark; that does not erase success.
      await InstalledSigningExpiry.capture(job, this.confirmedRenewalIdentity);
      await InstalledAppRegistry.persist(this.context);
      return;
    }
    if (this.confirmedSubmission !== job.id) return;
    // Display metadata must not add another HDC round-trip at 95% progress.
    const installed = InstalledSigningExpiry.current(job.bundleName) ??
      InstalledAppRegistry.signingIdentity(job.bundleName, 15000);
    const installingAt = job.stageHistory.filter((mark) => mark.stage === InstallStage.INSTALLING)
      .slice(-1)[0]?.at ?? 0;
    if (installed && installingAt > 0 && installed.updateTime >= installingAt) {
      await InstalledSigningExpiry.capture(job, installed);
      await InstalledAppRegistry.persist(this.context);
    }
  }
}
