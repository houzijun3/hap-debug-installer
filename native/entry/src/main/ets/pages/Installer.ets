import { window } from '@kit.ArkUI';
import { InstallerLayout } from '../installer/InstallerLayout';
import { InstallerSetup } from '../installer/InstallerSetup';
import { BackgroundInstallTask } from '../jobs/BackgroundInstallTask';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { InstallRequests, InstallRequest, InstallResponse } from '../installer/InstallRequests';
import { InstallationHistory } from '../installer/InstallationHistory';
import { RenewalService } from '../installer/RenewalService';
import { SelfRenewal } from '../installer/SelfRenewal';
import { LocalImport } from '../jobs/LocalImport';
import { PackageArchive } from '../jobs/PackageArchive';
import { InstallJob, InstallStage } from '../jobs/InstallJob';
import { JobStore } from '../jobs/JobStore';
import { JobScheduler } from '../jobs/JobScheduler';
import { InstallCoordinator } from '../jobs/InstallCoordinator';
import { InstallTaskState, InstallTaskSnapshot } from '../jobs/InstallTaskState';
import { HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { AccountService } from '../data/AccountService';
import { InstallDeviceCompatibility } from '../jobs/InstallDeviceCompatibility';

@Entry
@Component
struct Installer {
  @StorageProp('installerRequestRevision') @Watch('requestChanged') private requestRevision: number = 0;
  @State private stage: string = 'checking';
  @State private title: string = 'HAP 安装包';
  @State private message: string = '正在检查安装包';
  @State private detail: string = '';
  @State private pixels: image.PixelMap | undefined = undefined;
  @State private submitting: boolean = false;
  @State private canCancel: boolean = true;
  @State private layout: InstallerLayout = new InstallerLayout(390, 844);
  @State private port: string = '';
  private local: boolean = false;
  private selected: InstallJob | undefined;
  private installed: InstallJob | undefined;
  private request: InstallRequest | undefined;
  private subscription: number = -1;
  private generation: number = 0;
  private disposed: boolean = false;
  private closing: boolean = false;

  aboutToAppear(): void {
    this.disposed = false;
    this.local = this.context().abilityInfo.name === 'EntryAbility';
    try {
      window.findWindow(this.getUIContext().getWindowName() ?? '').setWindowSystemBarProperties({
        statusBarColor: '#00000000', statusBarContentColor: '#171717', navigationBarColor: '#00000000',
        navigationBarContentColor: '#171717' }).catch(() => {});
    } catch (_) {}
    this.subscription = InstallTaskState.subscribe((rows: InstallTaskSnapshot[]) => this.progress(rows));
    this.readRequest();
  }
  onPageShow(): void { if (!this.request && !this.closing) this.readRequest(); }
  aboutToDisappear(): void {
    this.disposed = true; this.generation++;
    InstallTaskState.unsubscribe(this.subscription); this.subscription = -1;
    this.releasePixels();
    if (this.request && this.local) RenewalService.release('interactive-' + this.request.id);
    if (this.selected && !this.submitting) LocalImport.discardPreview(this.context(), this.selected);
  }
  private context(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  private releasePixels(): void { this.pixels?.release(); this.pixels = undefined; }
  private requestChanged(): void { if (!this.request && !this.closing && !this.disposed) this.readRequest(); }
  private async readRequest(): Promise<void> {
    if (this.disposed || this.closing) return;
    const request = this.local ? new InstallRequest() : InstallRequests.current();
    if (request && this.local) request.id = -1;
    if (!request || this.request || (this.local && !InstallRequests.localPending())) return;
    this.port = ''; this.selected = undefined; this.installed = undefined; this.title = 'HAP 安装包'; this.releasePixels();
    this.request = request; RenewalService.hold('interactive-' + request.id);
    const token = ++this.generation;
    this.stage = 'checking'; this.message = '正在检查安装包'; this.detail = ''; this.canCancel = true;
    try {
      const failure = this.local ? InstallRequests.takeLocalFailure() : '';
      if (failure) throw new Error(failure);
      const staged = this.local ? InstallRequests.takeLocal() : undefined;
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
      const parsed = await PackageArchive.inspect(this.selected.cachePath);
      if (token !== this.generation || this.disposed || this.closing || !this.selected) return;
      this.title = parsed.displayName || this.selected.assetName;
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
      await InstallDeviceCompatibility.confirmPackage(this.selected, parsed.deviceTypes, this.title);
      await this.checkSetup(token);
    } catch (error) {
      if (token === this.generation && !this.disposed) {
        this.stage = 'blocked'; this.message = '无法安装'; this.detail = String(error).replace(/^(Error: )+/, '');
      }
    }
  }
  private async checkSetup(token: number, action: string = ''): Promise<void> {
    if (token !== this.generation || this.disposed) return;
    this.stage = 'checking'; this.detail = '';
    this.message = action === 'login' ? '请在浏览器完成登录' : '正在检查安装环境…';
    let next = 'login';
    try {
      const account = action === 'login' ? await InstallerSetup.login(this.context()) : await AccountService.current(this.context());
      if (token !== this.generation || this.disposed) return;
      if (!account || AppStorage.get<boolean>('accountReauthRequired')) throw new Error('登录后将自动返回此安装包');
      next = 'connect'; this.message = '正在恢复本机连接…';
      await InstallerSetup.connect(this.context(), action === 'connect' ? this.port.trim() : '');
      if (token !== this.generation || this.disposed) return;
      this.stage = 'ready'; this.message = '检查通过'; this.detail = '';
    } catch (error) {
      if (token !== this.generation || this.disposed) return;
      this.stage = next;
      this.message = next === 'login' ? '登录华为开发者账号' : '连接本机无线调试';
      this.detail = String(error).replace(/^Error: /, '');
    }
  }
  private geometry(width: number, height: number): void {
    if (width <= 0 || height <= 0) return;
    let top = 0; let bottom = 0;
    try {
      const win = window.findWindow(this.getUIContext().getWindowName() ?? '');
      top = this.getUIContext().px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height);
      bottom = this.getUIContext().px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height);
    } catch (_) {}
    this.layout = new InstallerLayout(width, height, top, bottom);
  }
  private progress(rows: InstallTaskSnapshot[]): void {
    if (!this.installed || this.disposed || this.stage !== 'installing') return;
    const row = rows.find((item: InstallTaskSnapshot) => item.job.id === this.installed?.id);
    if (!row) return;
    this.canCancel = row.job.stage !== InstallStage.INSTALLING;
    if (row.job.stage === InstallStage.INSTALLING) this.message = '正在安装';
    else if (row.job.stage === InstallStage.SIGNED || row.job.stage === InstallStage.SIGNATURE_VERIFIED) this.message = '正在验证签名';
    else this.message = '正在准备签名';
    this.detail = row.waitingFor || (row.phase === 'transfer' && row.total > 0 ?
      '正在传输 ' + Math.round(100 * row.received / row.total) + '%' : '');
  }
  private async install(): Promise<void> {
    if (this.submitting || (this.stage !== 'ready' && this.stage !== 'retry') || (!this.selected && !this.installed)) return;
    const token = this.generation;
    this.submitting = true; this.stage = 'installing'; this.message = '正在准备签名'; this.detail = '';
    try {
      await RenewalService.waitForCurrent();
      if (token !== this.generation || this.closing || this.disposed) return;
      const store = await JobStore.open(this.context());
      if (token !== this.generation || this.closing || this.disposed) return;
      if (this.selected) {
        this.canCancel = false;
        this.installed = await LocalImport.commitPreview(this.context(), store, this.selected, false, '');
        this.selected = undefined;
        this.canCancel = true;
      }
      if (!this.installed) throw new Error('请重新选择安装包');
      if (token !== this.generation || this.closing || this.disposed) {
        await JobScheduler.cancel(this.context(), store, this.installed); return;
      }
      const result = await InstallCoordinator.run(this.context(), this.installed.id);
      this.installed = result;
      if (this.closing || this.disposed) return;
      if (result.stage === InstallStage.WAITING_ACCOUNT || result.stage === InstallStage.WAITING_DEVICE ||
        result.stage === InstallStage.WAITING_NETWORK || result.stage === InstallStage.RETRYABLE_ERROR) {
        this.stage = result.stage === InstallStage.WAITING_ACCOUNT ? 'login' : result.stage === InstallStage.WAITING_DEVICE ? 'connect' : 'retry';
        this.message = this.stage === 'login' ? '请重新登录' : this.stage === 'connect' ? '请恢复本机连接' : '安装已暂停';
        this.detail = result.lastError; return;
      }
      if (result.stage !== InstallStage.INSTALLED) throw new Error(result.lastError || result.skipReason || '尚未确认安装结果，原应用已保留');
      this.stage = 'success'; this.message = '安装完成'; this.detail = '';
    } catch (error) {
      if (!this.closing && !this.disposed) { this.stage = 'blocked'; this.message = '无法安装'; this.detail = String(error).replace(/^(Error: )+/, ''); }
    } finally { this.submitting = false; this.canCancel = true; }
  }
  private async finish(keep: boolean): Promise<void> {
    if (this.closing || !this.request || !this.installed || this.stage !== 'success') return;
    this.closing = true; this.submitting = true;
    try {
      const own = this.installed.bundleName === SelfRenewal.BUNDLE;
      await InstallationHistory.installed(this.context(), this.installed, keep || own);
      const result = new InstallResponse(); result.status = 'installed'; result.retained = keep || own;
      result.bundleName = this.installed.bundleName;
      await this.returnResult(result);
    } catch (error) {
      this.detail = '保存安装记录失败，原包仍保留：' + String(error); this.closing = false;
    } finally { this.submitting = false; }
  }
  private async cancel(): Promise<void> {
    if (this.closing || !this.request || !this.canCancel) return;
    this.closing = true; this.generation++;
    try {
      if (this.selected) { LocalImport.discardPreview(this.context(), this.selected); this.selected = undefined; }
      if (this.installed && this.installed.stage !== InstallStage.INSTALLED) {
        const store = await JobStore.open(this.context());
        await JobScheduler.cancel(this.context(), store, this.installed);
      }
      const result = new InstallResponse(); result.status = this.stage === 'blocked' ? 'failed' : 'cancelled';
      result.bundleName = this.installed?.bundleName || ''; result.message = this.stage === 'blocked' ? this.detail : '';
      await this.returnResult(result);
    } catch (error) { this.detail = String(error).replace(/^(Error: )+/, ''); this.closing = false; }
  }
  private async returnResult(result: InstallResponse): Promise<void> {
    const request = this.request;
    if (!request) return;
    RenewalService.release('interactive-' + request.id);
    this.request = undefined;
    if (this.local) {
      const context = this.context();
      await BackgroundInstallTask.acquire('local-return').catch(() => {});
      this.getUIContext().getRouter().back();
      InstallerSetup.resume(context).finally(() => BackgroundInstallTask.release('local-return'));
      return;
    }
    await InstallRequests.finish(request.id, result);
    this.closing = false;
    if (!this.disposed) this.readRequest();
  }
  onBackPress(): boolean {
    if (this.stage === 'success') this.finish(false); else this.cancel();
    return true;
  }
  @Builder private action(label: string, handler: () => void) {
    Button(label).height(this.layout.button).width('100%').borderRadius(this.layout.button / 2)
      .backgroundColor('#E7E8EA').fontColor('#0A59F7').fontSize(16).fontWeight(FontWeight.Medium)
      .enabled(label === '取消' ? this.canCancel : !this.submitting).onClick(handler)
  }
  private loading(): boolean { return this.stage === 'checking' || this.stage === 'installing'; }
  build() {
    Column() {
      Scroll() {
        Column() {
          Image(this.pixels ?? $r('app.media.app_icon')).width(this.layout.icon).height(this.layout.icon)
            .objectFit(ImageFit.Contain).borderRadius(this.layout.icon * 0.23).margin({ top: this.layout.iconTop })
          Text(this.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor('#191919').textAlign(TextAlign.Center)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).lineHeight(22).constraintSize({ maxWidth: '88%' })
            .margin({ top: Math.max(6, this.layout.nameY - this.layout.iconTop - this.layout.icon - 11) })
          Row({ space: this.loading() ? 11 : 9 }) {
            if (this.loading()) {
              LoadingProgress().width(15).height(15).color('#85878A')
            } else if (this.stage === 'ready' || this.stage === 'success' || this.stage === 'blocked') {
              Image(this.stage === 'blocked' ? $r('app.media.install_blocked') : $r('app.media.install_ok')).width(23).height(25)
            }
            Text(this.message).fontSize(this.loading() ? 14 : 16).fontWeight(this.loading() ? FontWeight.Regular : FontWeight.Medium)
              .fontColor('#181818').textAlign(TextAlign.Center).flexShrink(1)
          }.justifyContent(FlexAlign.Center).width('91%').constraintSize({ minHeight: 26 })
            .margin({ top: Math.max(8, (this.loading() ? this.layout.loadingY : this.layout.statusY) - this.layout.nameY - 24) })
          if (this.detail) {
            Text(this.detail).fontSize(13).fontColor('#65676A').textAlign(TextAlign.Center).lineHeight(19)
              .width('89%').margin({ top: 4 })
          }
          if (this.stage === 'connect') {
            Text('在开发者选项中开启无线调试，按系统提示授权。').width('86%').fontSize(13).textAlign(TextAlign.Center).margin({ top: 12 })
            TextInput({ text: this.port, placeholder: '本机端口，留空自动恢复' }).type(InputType.Number).maxLength(5)
              .backgroundColor('#FFFFFF').width(this.layout.width).margin({ top: 12 }).onChange((value: string) => { this.port = value; })
          }
        }.width('100%').padding({ bottom: 20 })
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off)
      Column({ space: this.layout.gap }) {
        if (this.stage === 'ready' || this.stage === 'retry') {
          this.action(this.stage === 'ready' ? '继续安装' : '重试', () => { this.install(); })
        } else if (this.stage === 'login' || this.stage === 'connect') {
          this.action(this.stage === 'login' ? '登录开发者账号' : '连接本机', () => { this.checkSetup(this.generation, this.stage); })
        }
        if (this.stage === 'success') {
          this.action('完成', () => { this.finish(false); })
          this.action('保留安装包并完成', () => { this.finish(true); })
        } else if (this.canCancel) { this.action('取消', () => { this.cancel(); }) }
      }.width(this.layout.width).margin({ bottom: this.layout.bottom })
    }.width('100%').height('100%').backgroundColor('#F1F2F4')
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .onAreaChange((_old: Area, area: Area) => { this.geometry(Number(area.width), Number(area.height)); })
  }
}
