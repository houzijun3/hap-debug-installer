import { TaskHandle, TaskRegistry } from '../jobs/TaskRegistry';
import accessibility from '@ohos.accessibility';
import { DetailsTransition } from '../installer/DetailsTransition';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { KeyCode } from '@kit.InputKit';
import { PackageDetails } from '../installer/PackageDetails';
import { PackageDetailsPage } from './PackageDetailsPage';
import { PermissionCard } from '../components/PermissionCard';
import { PermissionReport } from '../installer/PermissionReport';
import { Candidate, UpdateFlow } from '../updates/UpdateFlow';
import { Updates } from '../updates/Updates';
import { Policy, SELF_BUNDLE } from '../updates/Policy';
import { InstallerWindow } from '../theme/InstallerWindow';
import { window } from '@kit.ArkUI';
import { InstallerFit, InstallerLayout, InstallerMeasurements } from '../installer/InstallerLayout';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { InstallerSetup } from '../installer/InstallerSetup';
import { BackgroundInstallTask } from '../jobs/BackgroundInstallTask';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { InstallRequests, InstallRequest, InstallResponse } from '../installer/InstallRequests';
import { InstallationHistory } from '../installer/InstallationHistory';
import { RenewalService } from '../installer/RenewalService';
import { LocalImport } from '../jobs/LocalImport';
import { PackageArchive } from '../jobs/PackageArchive';
import { InstallJob, InstallStage } from '../jobs/InstallJob';
import { JobStore } from '../jobs/JobStore';
import { JobScheduler } from '../jobs/JobScheduler';
import { InstallApproval, InstallCoordinator } from '../jobs/InstallCoordinator';
import { InstallTaskState, InstallTaskSnapshot } from '../jobs/InstallTaskState';
import { InstallPreflight } from '../jobs/InstallPreflight';
import { AppQueryError, HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { AccountService } from '../data/AccountService';
import { InstallDeviceCompatibility } from '../jobs/InstallDeviceCompatibility';

@Entry
@Component
struct Installer {
  @StorageProp('installerRequestRevision') @Watch('requestChanged') private requestRevision: number = 0;
  @StorageProp('installerSystemDark') @Watch('paint') private systemDark: boolean = false;
  @StorageProp('installerAppearance') @Watch('paint') private mode: number = 0;
  private frame: InstallerWindow = new InstallerWindow();
  private viewportWidth: number = 0;
  @State private viewportHeight: number = 0;
  private dark(): boolean { return this.mode === 2 || (this.mode === 0 && this.systemDark); }
  private paint(): void {
    try {
      const win = window.findWindow(this.getUIContext().getWindowName() ?? '');
      InstallerWindow.paint(win, InstallerWindow.background(this.dark()), this.dark());
    } catch (_) {}
  }
  @State private stage: string = 'checking';
  @State private title: string = 'HAP 安装包';
  @State private message: string = '正在检查';
  @State private detail: string = '';
  @State private pixels: image.PixelMap | undefined = undefined;
  @State private submitting: boolean = false;
  @State private updating: boolean = false;
  @State private report: PermissionReport = new PermissionReport();
  private packageDetails: PackageDetails = new PackageDetails();
  @State private details: DetailsTransition = new DetailsTransition();
  private reducedMotion: boolean = false;
  private watchingMotion: boolean = false;
  private motionChanged = (reduced: boolean): void => {
    this.reducedMotion = reduced;
    if (reduced && this.details.moving) this.details.settle(this.details.progress === 1);
  };
  private lease?: TaskHandle;
  private reserve(bundle: string): void {
    if (this.lease?.key === 'app:' + bundle && this.lease.active()) return;
    if (this.lease) throw new Error('应用身份已变化');
    this.lease = TaskRegistry.begin('app:' + bundle);
    if (!this.lease) throw new Error('正在处理此应用，请稍后重试');
    this.lease.interactive = true;
  }
  private releaseTask(): void {
    this.lease?.cancel();
    this.lease?.finish();
    this.lease = undefined;
  }
  private candidate?: Candidate;
  @State private releaseText: string = '';
  @State private versionText: string = '';
  private receiptKey(request: InstallRequest): string {
    if (!request.caller || request.caller === SELF_BUNDLE || !/^[A-Za-z][\w]*(\.[A-Za-z][\w]*)+$/.test(request.caller) ||
      !/^[\w.-]{1,64}$/.test(request.requestId)) throw new Error('无法核实调用应用或请求标识');
    return 'request/' + request.caller + '/' + request.operation + '/' + request.requestId;
  }
  private async external(request: InstallRequest, token: number): Promise<Candidate | undefined> {
    const key = this.receiptKey(request);
    if (!request.query) this.reserve(request.caller);
    const db = new Updates(this.context(), this.lease);
    if (request.query) {
      if (!db.get(key)) throw new Error('没有该请求的记录');
      await this.returnResult(JSON.parse(db.get(key)) as InstallResponse);
      return undefined;
    }
    if (db.get(key)) throw new Error('该请求已处理，请使用新的请求标识或查询结果');
    const ui = this.getUIContext();
    this.message = '正在获取更新';
    const current = request.operation === 'subscribe' ? db.find(request.caller) : undefined;
    const pattern = current && current.repo.toLowerCase() === Policy.repo(request.link).toLowerCase() ? current.pattern : '';
    const item = request.operation === 'subscribe' ?
      await UpdateFlow.github(db, request.link, request.preview, pattern, ui) :
      await UpdateFlow.link(db, ui, request.link, request.notes, request.digest);
    if (this.generation !== token || this.disposed) return undefined;
    const job = await UpdateFlow.inspect(this.context(), item, request.caller, undefined, this.lease);
    if (this.generation !== token || this.disposed) {
      LocalImport.discardPreview(this.context(), job);
      return undefined;
    }
    if (request.operation === 'update') return item;
    try {
      if (db.find(request.caller)?.revision !== current?.revision) throw new Error('订阅已变化，请重试');
      item.source.revision = current?.revision || '';
      const unchanged = current && Policy.sameSettings(current, item.source);
      const accepted = unchanged || await UpdateFlow.trust(ui, item, current, true);
      if (this.generation !== token || this.disposed) return undefined;
      const response = new InstallResponse();
      if (accepted) {
        if (!unchanged) UpdateFlow.bind(db, item, undefined, !!current?.paused && !current.status);
        response.status = 'installed';
      }
      response.version = item.source.current;
      await this.returnResult(response);
    } finally { LocalImport.discardPreview(this.context(), job); }
    return undefined;
  }
  private receipt(request: InstallRequest, response: InstallResponse): void {
    if (!request.operation || request.query) return;
    const db = new Updates(this.context());
    let key = '';
    try { key = this.receiptKey(request); } catch (_) { return; }
    response.bundleName = request.caller;
    response.subscribed = !!db.find(request.caller);
    if (!db.get(key)) db.set(key, JSON.stringify(response));
  }
  private savedResult?: InstallResponse;
  @State private canCancel: boolean = true;
  @State private layout: InstallerLayout = new InstallerLayout(390, 844);
  private sizes: InstallerMeasurements = new InstallerMeasurements();
  @State private fit: InstallerFit = new InstallerFit(this.layout, this.sizes, false, false, false);
  @State private scrollHeight: number = 0;
  @State private contentHeight: number = 0;
  @State private notesHeight: number = 0;
  @State private port: string = '';
  private local: boolean = false;
  private selected: InstallJob | undefined;
  private installed: InstallJob | undefined;
  private approval?: InstallApproval;
  private request: InstallRequest | undefined;
  private subscription: number = -1;
  private generation: number = 0;
  private disposed: boolean = false;
  private closing: boolean = false;

  aboutToAppear(): void {
    this.disposed = false;
    this.local = this.context().abilityInfo.name === 'EntryAbility';
    this.subscription = InstallTaskState.subscribe((rows: InstallTaskSnapshot[]) => this.progress(rows));
    this.readRequest();
  }
  onPageShow(): void {
    if (!this.watchingMotion) {
      try {
        this.motionChanged(accessibility.isAnimationReduceEnabledSync());
        accessibility.onAnimationReduceStateChange(this.motionChanged);
        this.watchingMotion = true;
      } catch (_) {}
    }
    this.paint();
    this.geometry(this.viewportWidth, this.viewportHeight);
    this.frame.watch(this.getUIContext(), () => this.geometry(this.viewportWidth, this.viewportHeight));
    if (!this.request && !this.closing) this.readRequest();
  }
  onPageHide(): void {
    this.frame.stop();
    if (this.watchingMotion) {
      try { accessibility.offAnimationReduceStateChange(this.motionChanged); } catch (_) {}
      this.watchingMotion = false;
    }
    if (this.details.moving) this.details.settle(this.details.progress === 1);
  }
  aboutToDisappear(): void {
    this.onPageHide();
    this.details.settle(false);
    this.disposed = true; this.generation++;
    this.approval?.cancel(); this.approval = undefined;
    if (this.request && this.installed && this.stage !== 'installing' && this.stage !== 'success') {
      const context = this.context();
      const abandoned = this.installed;
      JobStore.open(context).then((store: JobStore) => JobScheduler.cancel(context, store, abandoned)).catch(() => {});
    }
    InstallTaskState.unsubscribe(this.subscription); this.subscription = -1;
    this.releasePixels();
    if (this.request) RenewalService.release('interactive-' + this.request.id);
    if (this.stage !== 'installing' || !this.submitting) this.releaseTask();
    if (this.selected && !this.submitting) LocalImport.discardPreview(this.context(), this.selected);
  }
  private context(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  private releasePixels(): void { this.pixels?.release(); this.pixels = undefined; }
  private requestChanged(): void {
    if (this.closing || this.disposed || this.local) return;
    if (!this.request) { this.readRequest(); return; }
    if (!this.submitting && InstallRequests.superseded(this.request.id, this.stage)) this.cancel();
  }
  private async readRequest(): Promise<void> {
    if (this.disposed || this.closing) return;
    const request = this.local ? new InstallRequest() : InstallRequests.current();
    if (request && this.local) request.id = -1;
    if (!request || this.request || (this.local && !InstallRequests.localPending())) return;
    this.submitting = false; this.approval = undefined; this.updating = false; this.savedResult = undefined;
    this.details.settle(false);
    this.packageDetails = new PackageDetails();
    this.report = new PermissionReport();
    this.sizes.permission = 0; this.sizes.notes = 0; this.notesHeight = 0;
    this.releaseText = ''; this.versionText = ''; this.candidate = undefined;
    this.port = ''; this.selected = undefined; this.installed = undefined; this.title = 'HAP 安装包'; this.releasePixels();
    this.request = request; RenewalService.hold('interactive-' + request.id);
    const token = ++this.generation;
    this.stage = 'checking'; this.message = '正在检查'; this.detail = ''; this.canCancel = true;
    this.refit();
    try {
      const failure = this.local ? InstallRequests.takeLocalFailure() : '';
      if (failure) throw new Error(failure);
      if (this.local) {
        this.candidate = InstallRequests.update;
        InstallRequests.update = undefined;
      } else if (request.operation) {
        const next = await this.external(request, token);
        if (!next || token !== this.generation) return;
        this.candidate = next;
      }
      const staged = this.local ? InstallRequests.takeLocal() : this.candidate?.job;
      if (this.candidate) {
        const item = this.candidate;
        this.releaseText = '来源：' + item.source.repo + '\n' + (item.warning ? item.warning + '\n' : '') + '\n' + item.notes;
        this.versionText = (item.version ? item.source.current + ' → ' : '') + item.source.latest;
      }
      if (!staged && !request.uri.startsWith('file://')) throw new Error('未收到可读取的本地安装包，请重新打开 HAP 文件');
      const previews = staged ? [staged] : await LocalImport.previewsFromUri(this.context(), request.uri);
      if (token !== this.generation || this.disposed) {
        previews.forEach((job: InstallJob) => LocalImport.discardPreview(this.context(), job)); return;
      }
      if (previews.length !== 1) {
        previews.forEach((job: InstallJob) => LocalImport.discardPreview(this.context(), job));
        throw new Error('一次只能安装一个 HAP 或 APP 包');
      }
      this.selected = previews[0];
      this.reserve(this.selected.bundleName);
      const parsed = await PackageArchive.inspect(this.selected.cachePath);
      if (token !== this.generation || this.disposed || this.closing || !this.selected) return;
      const report = await PermissionReport.inspect(this.selected.cachePath);
      if (token !== this.generation || this.disposed || this.closing || !this.selected) return;
      this.report = report;
      if (report.failed) throw new Error('无法读取安装包权限，无法核实签名要求');
      const name = PackageDetails.fileName(this.selected.assetName, this.candidate?.asset ?? '', this.candidate?.url ?? '');
      const snapshot = await PackageDetails.capture(this.selected, parsed, name);
      if (token !== this.generation || this.disposed || this.closing || !this.selected) return;
      this.packageDetails = snapshot;
      this.title = parsed.displayName || name || parsed.bundleName;
      try {
        const bytes = await PackageArchive.icon(this.selected.cachePath);
        if (bytes) {
          const source = image.createImageSource(bytes);
          try {
            const pixels = await source.createPixelMap({ desiredSize: { width: 192, height: 192 } });
            if (token === this.generation && !this.disposed) this.pixels = pixels; else pixels.release();
          } finally { source.release(); }
        }
      } catch (_) { /* A missing icon does not make a package un-installable. */ }
      if (token !== this.generation || this.disposed) return;
      DeviceEnvironment.requireSystem(parsed);
      await InstallDeviceCompatibility.confirmPackage(this.selected, parsed.deviceTypes, this.title);
      await this.checkSetup(token);
    } catch (error) {
      if (token === this.generation && !this.disposed) {
        this.releaseTask();
        this.stage = 'blocked'; this.message = '无法安装'; this.detail = String(error).replace(/^(Error: )+/, '');
      }
    } finally {
      if (token === this.generation) this.requestChanged();
    }
  }
  private async checkSetup(token: number, action: string = ''): Promise<void> {
    if (token !== this.generation || this.disposed || this.closing || this.submitting) return;
    this.stage = 'checking'; this.detail = '';
    this.message = action === 'login' ? '请在浏览器完成登录' : '正在检查';
    let next = 'login';
    try {
      const account = action === 'login' ? await InstallerSetup.login(this.context()) : await AccountService.current(this.context());
      if (token !== this.generation || this.disposed) return;
      if (!account || AppStorage.get<boolean>('accountReauthRequired')) throw new Error('登录后将自动返回此安装包');
      next = 'connect'; this.message = '正在连接本机';
      await InstallerSetup.connect(this.context(), action === 'connect' ? this.port.trim() : '');
      if (token !== this.generation || this.disposed) return;
      await this.execute(false);
    } catch (error) {
      if (token !== this.generation || this.disposed) return;
      this.stage = next;
      this.message = next === 'login' ? '登录华为开发者账号' : DeviceEnvironment.desktop() ? '本机调试' : '连接本机无线调试';
      this.detail = String(error).replace(/^Error: /, '');
      this.requestChanged();
    }
  }
  private geometry(width: number, height: number): void {
    if (width <= 0 || height <= 0) return;
    this.viewportWidth = width; this.viewportHeight = height;
    try {
      const safe = InstallerWindow.insets(this.getUIContext());
      this.layout = new InstallerLayout(width, height, safe.top, safe.bottom, safe.left, safe.right);
    } catch (_) { this.layout = new InstallerLayout(width, height); }
    this.refit();
  }

  private refit(): void {
    if (this.sizes.available <= 0) return;
    // Keep the header aligned while the cards disappear on submission.
    const review = this.stage === 'ready' || this.stage === 'installing' || this.stage === 'success';
    this.fit = new InstallerFit(this.layout, this.sizes, !!this.versionText,
      review && !!this.report.summary, review && !!this.releaseText);
  }

  private measured(part: string, area: SizeOptions): void {
    const h = Number(area.height);
    if (!Number.isFinite(h) || h <= 0) return;
    switch (part) {
      case 'available': this.sizes.available = h; this.scrollHeight = h; break;
      case 'title': this.sizes.title = h; break;
      case 'status': this.sizes.status = h; break;
      case 'permission': this.sizes.permission = h; break;
      case 'heading': this.sizes.heading = h; break;
      case 'notes': this.sizes.notes = h; this.notesHeight = h; break;
    }
    this.refit();
  }
  private progress(rows: InstallTaskSnapshot[]): void {
    if (!this.installed || this.disposed || this.stage !== 'preparing') return;
    const row = rows.find((item: InstallTaskSnapshot) => item.job.id === this.installed?.id);
    if (!row) return;
    if (row.job.stage === InstallStage.SIGNED || row.job.stage === InstallStage.SIGNATURE_VERIFIED) this.message = '正在验签';
    else this.message = '正在签名';
    this.detail = row.waitingFor || (row.phase === 'transfer' && row.total > 0 ?
      '正在传输 ' + Math.round(100 * row.received / row.total) + '%' : '');
  }
  private async checkVersion(job: InstallJob, token: number, restoreLink: boolean = false): Promise<boolean> {
    let current = -1;
    let unavailable = false;
    try {
      const context = this.context();
      const state = await new HdcDeviceBridge(context, undefined, restoreLink).installedState(job.bundleName);
      current = state.versionCode;
      const previous = current > 0 ? await InstallationHistory.baseline(context, job.bundleName, state).catch(() => undefined) : undefined;
      if (token !== this.generation || this.closing || this.disposed) return false;
      const compared = new PermissionReport();
      compared.entries = this.report.entries.slice();
      compared.compare(current > 0, previous);
      this.report = compared;
    }
    catch (error) { unavailable = error instanceof AppQueryError; }
    if (token !== this.generation || this.closing || this.disposed) return false;
    if (this.candidate && this.candidate.version > 0 && current === 0) {
      this.stage = 'blocked'; this.message = '无法更新'; this.detail = '应用已卸载'; return false;
    }
    const reason = unavailable ? '暂时无法获取应用信息' : InstallPreflight.versionError(current, job.versionCode);
    if (reason) {
      const known = InstallPreflight.knownVersion(current);
      this.stage = known ? 'blocked' : 'retry';
      this.message = known ? '无法安装' : '安装已暂停';
      this.detail = reason;
      return false;
    }
    this.updating = current > 0;
    return true;
  }
  private async execute(confirm: boolean): Promise<void> {
    if (this.submitting || this.closing || this.disposed || !this.request) return;
    const approval = this.approval;
    if (confirm && (this.details.mounted || this.stage !== 'ready' || !approval || !this.installed)) return;
    if (confirm && (!approval?.current() || !HdcDeviceBridge.deviceLinked())) {
      this.approval = undefined;
      await this.checkSetup(this.generation);
      return;
    }
    const token = this.generation;
    const revision = AppStorage.get<number>('accountRevision') ?? 0;
    const context = this.context();
    let recheck = false;
    this.submitting = true; this.canCancel = !confirm;
    this.stage = confirm ? 'installing' : 'preparing';
    this.message = confirm ? (this.updating ? '正在更新' : '正在安装') : '正在检查'; this.detail = '';
    try {
      if (RenewalService.exclusive()) throw new Error('签名身份正在调整，请稍后重试');
      this.lease?.check();
      if (token !== this.generation || this.closing || this.disposed) return;
      if (!confirm && this.selected && !await this.checkVersion(this.selected, token, true)) return;
      const store = await JobStore.open(context);
      if (token !== this.generation || this.closing || this.disposed) return;
      if (!confirm && this.selected) {
        this.canCancel = false;
        this.installed = await LocalImport.commitPreview(context, store, this.selected, false, '');
        if (token === this.generation && !this.disposed) this.lease?.bind(this.installed.id);
        this.selected = undefined;
        this.canCancel = true;
      }
      if (!this.installed) throw new Error('请重新选择安装包');
      if (token !== this.generation || this.closing || this.disposed) {
        await JobScheduler.cancel(context, store, this.installed); return;
      }
      if (confirm && this.candidate) {
        const current = await new HdcDeviceBridge(context, undefined, false).installedState(this.installed.bundleName);
        if (current.versionCode !== this.candidate.version || current.fingerprint !== this.candidate.source.fingerprint ||
          this.installed.bundleName !== this.candidate.source.bundle) throw new Error('应用身份或版本已变化，请重新检查');
      }
      if (token !== this.generation || this.closing || this.disposed) return;
      if (confirm && (!approval?.current() || !HdcDeviceBridge.deviceLinked())) {
        recheck = true;
        return;
      }
      if (confirm && this.candidate && this.installed.bundleName === SELF_BUNDLE) {
        new Updates(context).set('selfJob', this.installed.id);
      }
      const result = confirm && approval ? await InstallCoordinator.confirm(context, approval) :
        await InstallCoordinator.prepare(context, this.installed.id,
          this.installed.stage === InstallStage.WAITING_CERTIFICATE);
      if (token !== this.generation || this.closing || this.disposed) return;
      this.installed = result;
      if (!confirm && result.stage === InstallStage.SIGNATURE_VERIFIED) {
        if (!await this.checkVersion(result, token)) return;
        const prepared = new InstallApproval(result, revision);
        if (!prepared.current() || !HdcDeviceBridge.deviceLinked()) {
          this.stage = 'retry'; this.message = '安装环境已变化'; this.detail = '请重新检查'; return;
        }
        this.approval = prepared;
        this.stage = 'ready'; this.message = '安装包检查通过'; this.detail = ''; this.refit(); return;
      }
      if (result.stage === InstallStage.WAITING_CERTIFICATE) {
        this.stage = 'retry'; this.message = '调试证书数量已达上限';
        this.detail = '请在「我的 → 签名身份 → 调试证书」查看'; return;
      }
      if (result.stage === InstallStage.WAITING_ACCOUNT || result.stage === InstallStage.WAITING_DEVICE ||
        result.stage === InstallStage.WAITING_NETWORK || result.stage === InstallStage.RETRYABLE_ERROR) {
        this.stage = result.stage === InstallStage.WAITING_ACCOUNT ? 'login' : result.stage === InstallStage.WAITING_DEVICE ? 'connect' : 'retry';
        this.message = this.stage === 'login' ? '请重新登录' : this.stage === 'connect' ? '请恢复本机连接' : '安装已暂停';
        this.detail = result.lastError; return;
      }
      if (result.stage !== InstallStage.INSTALLED) throw new Error(result.lastError || result.skipReason || '尚未确认安装结果，原应用已保留');
      try { await this.saveResult(result); }
      catch (_) { this.detail = '保存安装记录失败，请点击完成重试'; }
      if (token === this.generation && !this.disposed) {
        this.stage = 'success'; this.message = this.updating ? '更新完成' : '安装完成';
      }
    } catch (error) {
      if (token === this.generation && !this.closing && !this.disposed) {
        if (error instanceof AppQueryError) {
          recheck = confirm && (!approval?.current() || !HdcDeviceBridge.deviceLinked());
          this.stage = 'retry'; this.message = '安装已暂停'; this.detail = error.message;
        } else {
          this.stage = 'blocked'; this.message = '无法安装'; this.detail = String(error).replace(/^(Error: )+/, '');
        }
      }
    } finally {
      if (this.disposed || (token === this.generation && this.stage === 'success')) this.releaseTask();
      if (token === this.generation) {
        if (confirm) this.approval = undefined;
        this.submitting = false; this.canCancel = true;
        this.requestChanged();
        if (recheck && this.request) await this.checkSetup(token);
      }
    }
  }
  private async saveResult(job: InstallJob): Promise<void> {
    if (this.title && this.title !== 'HAP 安装包') job.assetName = this.title;
    const row = await InstallationHistory.installed(this.context(), job);
    const response = new InstallResponse();
    response.status = 'installed'; response.retained = !!row.originalPath; response.bundleName = job.bundleName;
    response.version = job.versionName;
    if (this.candidate?.subscribe) {
      UpdateFlow.bind(new Updates(this.context()), this.candidate, job);
      this.candidate.subscribe = false;
    }
    if (this.request) this.receipt(this.request, response);
    this.savedResult = response;
  }
  private async finish(open: boolean): Promise<void> {
    if (this.closing || !this.request || !this.installed || this.stage !== 'success') return;
    this.closing = true; this.submitting = true;
    const job = this.installed;
    const request = this.request;
    const generation = this.generation;
    request.finishSession = InstallerRuntime.session();
    request.finishRevision = InstallRequests.revision();
    try {
      if (!this.savedResult) await this.saveResult(job);
      if (this.disposed || this.generation !== generation || this.request !== request) return;
      if (!this.savedResult) throw new Error('安装记录尚未保存');
      if (open) {
        this.detail = '';
        await new HdcDeviceBridge(this.context()).openApp(job.bundleName, job.moduleName, job.mainAbility);
        if (this.disposed || this.generation !== generation || this.request !== request) return;
        this.savedResult.opened = true;
      }
      await this.returnResult(this.savedResult);
    } catch (error) {
      this.detail = !this.savedResult ? '保存安装记录失败，请重试' : open && !this.savedResult.opened ?
        '未能打开应用，请检查本机调试后重试，或从桌面启动' : '安装已完成，返回失败';
      if (!this.disposed && this.generation === generation) this.request = request;
      this.closing = false;
    } finally { this.submitting = false; }
  }
  private async cancel(): Promise<void> {
    if (this.closing || !this.request || !this.canCancel) return;
    this.details.settle(false);
    this.closing = true; this.generation++;
    this.approval?.cancel(); this.approval = undefined;
    try {
      const bundleName = this.installed?.bundleName || this.selected?.bundleName || '';
      if (this.selected) { LocalImport.discardPreview(this.context(), this.selected); this.selected = undefined; }
      if (this.installed && this.installed.stage !== InstallStage.INSTALLED) {
        const store = await JobStore.open(this.context());
        await JobScheduler.cancel(this.context(), store, this.installed);
      }
      const result = new InstallResponse(); result.status = this.stage === 'blocked' || this.stage === 'retry' ? 'failed' : 'cancelled';
      result.bundleName = bundleName; result.message = result.status === 'failed' ? this.detail : '';
      await this.returnResult(result);
    } catch (error) { this.detail = String(error).replace(/^(Error: )+/, ''); this.closing = false; this.submitting = false; this.stage = 'blocked'; this.message = '取消未完成'; }
  }
  private async returnResult(result: InstallResponse): Promise<void> {
    const request = this.request;
    if (!request) return;
    this.releaseTask();
    try { this.receipt(request, result); }
    finally { RenewalService.release('interactive-' + request.id); }
    this.request = undefined;
    if (this.local) {
      const context = this.context();
      if (result.status === 'installed') {
        if (!await InstallerRuntime.complete(context, request.finishSession, request.finishRevision) && !this.disposed) {
          this.closing = false;
          this.getUIContext().getRouter().back();
        }
        return;
      }
      await BackgroundInstallTask.acquire('local-return').catch(() => {});
      this.getUIContext().getRouter().back();
      try { await InstallerSetup.resume(context); }
      finally { await BackgroundInstallTask.release('local-return'); }
      return;
    }
    await InstallRequests.finish(request.id, result);
    this.closing = false;
    if (!this.disposed) this.readRequest();
  }
  private changeDetails(open: boolean): void {
    if (this.disposed || this.closing || this.submitting || !PackageDetails.visible(this.stage, this.report.summary)) return;
    this.details.move(this.getUIContext(), open, this.reducedMotion);
  }
  onBackPress(): boolean {
    if (this.details.mounted) { this.changeDetails(false); return true; }
    if (this.stage === 'success') this.finish(false); else this.cancel();
    return true;
  }
  @Builder private action(label: string, handler: () => void) {
    Button(label).labelStyle({ maxLines: 1, minFontSize: 11, maxFontSize: 16 }).height(this.layout.button).width('100%').borderRadius(this.layout.button / 2)
      .backgroundColor(this.dark() ? '#191919' : '#E7E8EA').fontColor(this.dark() ? '#5B9EEF' : '#0A59F7').fontSize(16).fontWeight(FontWeight.Medium)
      .enabled(label === '取消' ? this.canCancel : !this.submitting).onClick(handler)
  }
  private loading(): boolean { return this.stage === 'checking' || this.stage === 'preparing' || this.stage === 'installing'; }
  @Builder private review() {
    Column() {
      Scroll() {
        Column() {
          Image(this.pixels ?? $r('app.media.app_icon')).width(this.fit.icon).height(this.fit.icon)
            .objectFit(ImageFit.Contain).borderRadius(this.fit.icon * 0.17).margin({ top: this.fit.top })
          Column() {
            Text(this.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.dark() ? '#E6E6E6' : '#191919').textAlign(TextAlign.Center)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).lineHeight('22fp').constraintSize({ maxWidth: '88%' })
              .height('44fp')
            if (this.versionText) {
              Text(this.versionText).fontSize(14).fontColor(this.dark() ? '#B3B3B3' : '#65676A').maxLines(2).width('86%').textAlign(TextAlign.Center)
            }
          }.width('100%').margin({ top: this.fit.nameGap })
            .onSizeChange((_old: SizeOptions, area: SizeOptions) => this.measured('title', area))
          Row({ space: 10 }) {
            if (this.loading() || this.stage === 'ready' || this.stage === 'success' || this.stage === 'blocked') {
              Stack() {
                if (this.loading()) {
                  LoadingProgress().width(21).height(21).color(this.dark() ? '#DADADA' : '#85878A')
                } else {
                  Image(this.stage === 'blocked' ? $r('app.media.install_blocked') : $r('app.media.install_ok')).width(21).height(23)
                }
              }.width(21).height(23)
            }
            Text(this.message).fontSize(16).fontWeight(FontWeight.Medium).lineHeight('22fp')
              .fontColor(this.dark() ? '#E6E6E6' : '#181818').textAlign(TextAlign.Center).flexShrink(1)
          }.alignItems(VerticalAlign.Center).justifyContent(FlexAlign.Center).width('91%').constraintSize({ minHeight: 26 })
            .margin({ top: this.fit.statusGap })
            .onSizeChange((_old: SizeOptions, area: SizeOptions) => this.measured('status', area))
          if (this.detail) {
            Text(this.detail).fontSize(13).fontColor(this.dark() ? '#B3B3B3' : '#65676A').textAlign(TextAlign.Center).lineHeight('19fp')
              .width('89%').margin({ top: 4 })
          }
          if (PackageDetails.visible(this.stage, this.report.summary)) {
            Column() {
              PermissionCard({ report: this.report, dark: this.dark() })
            }.width(this.layout.width).margin({ top: this.fit.cardGap })
              .onSizeChange((_old: SizeOptions, area: SizeOptions) => this.measured('permission', area))
          }
          if (this.stage === 'ready' && this.releaseText) {
            Column({ space: 8 }) {
              Text('更新内容').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.dark() ? '#EEEEEE' : '#191919')
                .onSizeChange((_old: SizeOptions, area: SizeOptions) => this.measured('heading', area))
              Scroll() {
                Text(this.releaseText).width('100%').fontSize(14).lineHeight('21fp').fontColor(this.dark() ? '#CCCCCC' : '#56585C')
                  .onSizeChange((_old: SizeOptions, area: SizeOptions) => this.measured('notes', area))
              }.constraintSize({ maxHeight: this.fit.notesMax })
                .scrollBar(BarState.Off)
                .enableScrollInteraction(this.notesHeight > this.fit.notesMax)
                .edgeEffect(EdgeEffect.None)
                .nestedScroll({ scrollForward: NestedScrollMode.SELF_ONLY, scrollBackward: NestedScrollMode.SELF_ONLY })
            }.padding(16).width(this.layout.width).alignItems(HorizontalAlign.Start).borderRadius(20)
              .backgroundColor(this.dark() ? '#191919' : '#FFFFFF').margin({ top: this.fit.cardGap })
          }
          if (this.stage === 'connect') {
            Text(DeviceEnvironment.desktop() ? '在开发者选项中开启本机调试，按系统提示授权。' : '在开发者选项中开启无线调试，按系统提示授权。').width('86%').fontColor(this.dark() ? '#B3B3B3' : '#65676A').fontSize(13).textAlign(TextAlign.Center).margin({ top: 12 })
            TextInput({ text: this.port, placeholder: '本机端口，留空自动恢复' }).type(InputType.Number).maxLength(5)
              .fontColor(this.dark() ? '#E6E6E6' : '#191919').backgroundColor(this.dark() ? '#191919' : '#FFFFFF').width(this.layout.width).margin({ top: 12 }).onChange((value: string) => { this.port = value; })
          }
        }.width(this.layout.contentWidth).padding({ bottom: this.fit.bottom })
          .onSizeChange((_old: SizeOptions, area: SizeOptions) => { this.contentHeight = Number(area.height); })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
        .onSizeChange((_old: SizeOptions, area: SizeOptions) => this.measured('available', area))
        .enableScrollInteraction(this.scrollHeight > 0 && this.contentHeight > this.scrollHeight + 0.5)
        .edgeEffect(EdgeEffect.None)
        .linearGradientBlur(this.layout.topInset > 0 ? 34 : 0, InstallerWindow.statusBlur(this.layout.topInset, this.viewportHeight))
      Column({ space: this.layout.gap }) {
          if (this.stage === 'ready' || this.stage === 'installing') {
            this.action(this.updating ? '更新' : '继续安装', () => { this.execute(true); })
          } else if (this.stage === 'retry') {
            this.action('重新检查', () => { this.checkSetup(this.generation); })
          } else if (this.stage === 'login' || this.stage === 'connect') {
            this.action(this.stage === 'login' ? '登录开发者账号' : '重新连接', () => { this.checkSetup(this.generation, this.stage); })
          }
          if (this.stage === 'success') {
            this.action('完成', () => { this.finish(false); })
            this.action('打开', () => { this.finish(true); })
          } else { this.action('取消', () => { this.cancel(); }) }
        }.width(this.layout.width).margin({ bottom: this.layout.bottom })
    }.padding({ left: this.layout.left, right: this.layout.right }).width('100%').height('100%')
  }

  build() {
    Stack() {
      Stack({ alignContent: Alignment.TopEnd }) {
        this.review()
        if (PackageDetails.visible(this.stage, this.report.summary)) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.info_circle')).fontSize(22).fontColor([this.dark() ? '#EBEBEB' : '#191919'])
          }.width(44).height(44).backgroundColor(this.dark() ? '#191919' : '#FFFFFF')
            .margin({ top: this.layout.topInset + 8, right: this.layout.right + 16 })
            .accessibilityText('安装包详情')
            .onClick(() => { this.changeDetails(true); })
        }
      }.width('100%').height('100%')
        .opacity(1 - this.details.progress)
        .translate({ x: -12 * this.details.progress })
        .scale({ x: 1 - 0.016 * this.details.progress, y: 1 - 0.016 * this.details.progress })
        .hitTestBehavior(this.details.mounted ? HitTestMode.Block : HitTestMode.Default)
        .accessibilityLevel(this.details.mounted ? 'no-hide-descendants' : 'auto')
        .enabled(!this.details.mounted)
      if (this.details.mounted && PackageDetails.visible(this.stage, this.report.summary)) {
        Stack() {
          PackageDetailsPage({
            details: this.packageDetails, title: this.title, pixels: this.pixels, dark: this.dark(),
            layout: this.layout, back: () => { this.changeDetails(false); }
          })
        }.width('100%').height('100%')
          .translate({ x: 36 * (1 - this.details.progress) })
          .opacity(this.details.progress)
          .hitTestBehavior(this.details.moving ? HitTestMode.Block : HitTestMode.Default)
      }
    }.width('100%').height('100%').backgroundColor(InstallerWindow.background(this.dark()))
      .expandSafeArea(DeviceEnvironment.desktop() ? [] : [SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .ignoreLayoutSafeArea(DeviceEnvironment.desktop() ? [] : [LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM, LayoutSafeAreaEdge.START, LayoutSafeAreaEdge.END])
      .onKeyEvent((event: KeyEvent) => {
        if (DeviceEnvironment.desktop() && event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
          event.stopPropagation();
          this.onBackPress();
        }
      })
      .onAreaChange((_old: Area, area: Area) => { this.geometry(Number(area.width), Number(area.height)); })
  }
}
