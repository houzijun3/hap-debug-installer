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
  @State private version: string = '';
  @State private pixels: image.PixelMap | undefined = undefined;
  @State private submitting: boolean = false;
  @State private canCancel: boolean = true;
  private selected: InstallJob | undefined;
  private installed: InstallJob | undefined;
  private request: InstallRequest | undefined;
  private subscription: number = -1;
  private generation: number = 0;
  private disposed: boolean = false;
  private closing: boolean = false;

  aboutToAppear(): void {
    this.disposed = false;
    this.subscription = InstallTaskState.subscribe((rows: InstallTaskSnapshot[]) => this.progress(rows));
    this.readRequest();
  }
  onPageShow(): void { if (!this.request && !this.closing) this.readRequest(); }
  aboutToDisappear(): void {
    this.disposed = true; this.generation++;
    InstallTaskState.unsubscribe(this.subscription); this.subscription = -1;
    this.releasePixels();
  }
  private context(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  private releasePixels(): void { this.pixels?.release(); this.pixels = undefined; }
  private requestChanged(): void { if (!this.request && !this.closing && !this.disposed) this.readRequest(); }
  private async readRequest(): Promise<void> {
    const request = InstallRequests.current();
    if (!request || this.request) return;
    this.installed = undefined; this.title = 'HAP 安装包'; this.version = ''; this.releasePixels();
    this.request = request; RenewalService.hold('interactive-' + request.id);
    const token = ++this.generation;
    this.stage = 'checking'; this.message = '正在检查安装包'; this.detail = ''; this.canCancel = true;
    try {
      if (!request.uri.startsWith('file://')) throw new Error('未收到可读取的本地安装包，请重新打开 HAP 文件');
      const previews = await LocalImport.previewsFromUri(this.context(), request.uri);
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
      this.title = parsed.displayName || this.selected.assetName; this.version = parsed.versionName;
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
      if (!await AccountService.current(this.context())) throw new Error('尚未登录华为开发者账号，请先到“我的”完成配置');
      this.message = '正在恢复本机连接';
      if (!await new HdcDeviceBridge(this.context()).connected()) throw new Error('本机无线调试不可用，请先到“我的”连接并完成系统授权');
      if (token !== this.generation || this.disposed) return;
      this.stage = 'ready'; this.message = '检查通过，可以安装';
      this.detail = '将使用本机开发者账号签名并安装';
    } catch (error) {
      if (token === this.generation && !this.disposed) {
        this.stage = 'blocked'; this.message = '无法安装'; this.detail = String(error);
      }
    }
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
    if (this.submitting || this.stage !== 'ready' || !this.selected) return;
    const token = this.generation;
    this.submitting = true; this.stage = 'installing'; this.message = '正在准备签名'; this.detail = '';
    try {
      await RenewalService.waitForCurrent();
      if (token !== this.generation || this.closing || this.disposed || !this.selected) return;
      const store = await JobStore.open(this.context());
      if (token !== this.generation || this.closing || this.disposed || !this.selected) return;
      this.installed = await LocalImport.commitPreview(this.context(), store, this.selected, false, '');
      this.selected = undefined;
      if (token !== this.generation || this.closing || this.disposed) {
        await JobScheduler.cancel(this.context(), store, this.installed); return;
      }
      const result = await InstallCoordinator.run(this.context(), this.installed.id);
      this.installed = result;
      if (this.closing || this.disposed) return;
      if (result.stage !== InstallStage.INSTALLED) throw new Error(result.lastError || '尚未确认安装结果，原应用已保留');
      this.stage = 'success'; this.message = '安装完成'; this.detail = '';
    } catch (error) {
      if (!this.closing && !this.disposed) { this.stage = 'blocked'; this.message = '无法安装'; this.detail = String(error); }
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
    } catch (error) { this.detail = String(error); this.closing = false; }
  }
  private async returnResult(result: InstallResponse): Promise<void> {
    const request = this.request;
    if (!request) return;
    RenewalService.release('interactive-' + request.id);
    this.request = undefined;
    await InstallRequests.finish(request.id, result);
    this.closing = false;
    if (!this.disposed) this.readRequest();
  }
  onBackPress(): boolean {
    if (this.stage === 'success') this.finish(false); else this.cancel();
    return true;
  }
  @Builder private action(label: string, handler: () => void) {
    Button(label).height(48).width('100%').borderRadius(24).backgroundColor('#E5E8EC')
      .fontColor('#0A59F7').fontSize(16).fontWeight(FontWeight.Medium).enabled(label === '取消' ? this.canCancel : !this.submitting)
      .onClick(handler)
  }
  build() {
    Column() {
      Column({ space: 14 }) {
        if (this.pixels) {
          Image(this.pixels).width(80).height(80).borderRadius(18).objectFit(ImageFit.Contain)
        } else {
          Image($r('app.media.app_icon')).width(80).height(80).borderRadius(18)
        }
        Text(this.title).fontSize(23).fontWeight(FontWeight.Medium).fontColor('#111111')
          .maxLines(2).textAlign(TextAlign.Center)
        if (this.version) { Text(this.version).fontSize(13).fontColor('#73777D') }
      }.margin({ top: 70 }).width('100%')
      Column({ space: 18 }) {
        if (this.stage === 'checking' || this.stage === 'installing') {
          LoadingProgress().width(34).height(34).color('#0A59F7')
        }
        Text(this.message).fontSize(18).fontColor(this.stage === 'blocked' ? '#C42B32' : '#111111')
          .textAlign(TextAlign.Center)
        if (this.detail) { Text(this.detail).fontSize(14).fontColor('#73777D').textAlign(TextAlign.Center).maxLines(7) }
      }.margin({ top: 64 }).width('100%')
      Blank().layoutWeight(1)
      Column({ space: 12 }) {
        if (this.stage === 'ready') { this.action('继续安装', () => { this.install(); }) }
        if (this.stage === 'success') {
          this.action('完成', () => { this.finish(false); })
          this.action('保留安装包并完成', () => { this.finish(true); })
        } else if (this.canCancel) { this.action('取消', () => { this.cancel(); }) }
      }.width('100%').margin({ bottom: 26 })
    }.padding({ left: 28, right: 28 }).height('100%').width('100%').backgroundColor('#F1F3F5')
  }
}
