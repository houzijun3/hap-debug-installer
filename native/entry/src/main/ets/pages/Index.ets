import { IdentitySettings } from '../components/IdentitySettings';
import { IdentityManagement } from '../data/IdentityManagement';
import { IdentitySyncService } from '../data/IdentitySyncService';
import { IdentityForm } from '../components/IdentityForm';
import { TaskHandle, TaskRegistry } from '../jobs/TaskRegistry';
import accessibility from '@ohos.accessibility';
import { Motion } from '../theme/Motion';
import { AdaptiveLayout } from '../theme/AdaptiveLayout';
import type { LinkPhase } from '../jobs/LinkFeedback';
import { PackageDrop } from '../jobs/PackageDrop';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { KeyCode } from '@kit.InputKit';
import { localDate } from '../data/LocalDate';
import { RenewalPolicy } from '../installer/RenewalPolicy';
import { debugCertificates, DebugCertificate } from '../data/DebugCertificates';
import { cleanFailure, isCertificateLimit } from '../data/CertificateQuota';
import { UpdateFrame, UpdateProgress } from '../updates/UpdateProgress';
import { UpdateMeter } from '../components/UpdateMeter';
import { Candidate, UpdateFlow } from '../updates/UpdateFlow';
import { Updates } from '../updates/Updates';
import { Policy, Source, SELF_REPO, SELF_BUNDLE, PERIOD } from '../updates/Policy';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { picker, fileIo } from '@kit.CoreFileKit';
import { InstallationHistory, InstallationRecord, InstallationEvent } from '../installer/InstallationHistory';
import { RenewalService } from '../installer/RenewalService';
import { SelfRenewal } from '../installer/SelfRenewal';
import { AppQueryError, HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { LocalImport } from '../jobs/LocalImport';
import type { InstallJob } from '../jobs/InstallJob';
import { JobScheduler } from '../jobs/JobScheduler';
import { InstallRequests } from '../installer/InstallRequests';
import { AccountService } from '../data/AccountService';
import { InstallerSetup } from '../installer/InstallerSetup';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { CertificateManager } from '../data/CertificateManager';
import { LocalBundles } from '../jobs/LocalBundles';
import { HistoryIcon, OptionStrip, RecordList, SubscriptionList } from './HomeLists';
import { LicenseReader } from './LicenseReader';
import { PRIVACY, PrivacySection } from './PrivacyText';
import { HomeApp, HomeModel } from './HomeModel';
import { window, SymbolGlyphModifier } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { HdsTabs } from '@kit.UIDesignKit';
import { StoreLayout, StoreMaterial, MaterialPreferences, StoreNavigationSurface } from '../theme/InstallerDock';
import { InstallerWindow } from '../theme/InstallerWindow';
import { Palette } from '../theme/Palette';
import { preferences } from '@kit.ArkData';

// Mounted only for a visible, active check. Destroying the glyph also ends its render animation.
@Component
struct ScanGlyph {
  @Prop dark: boolean = false;
  @State private angle: number = 0;
  build() {
    SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(16).fontColor([Palette.forMode(this.dark).accent])
      .rotate({ angle: this.angle })
      .onAppear(() => {
        this.getUIContext().animateTo({ duration: 900, iterations: -1, curve: Curve.Linear }, () => { this.angle = 360; });
      })
  }
}

@Entry
@Component
struct Index {
  @Provide('quietMotion') quiet: boolean = false;
  @StorageProp('identitySyncStatus') private syncStatus: string = '尚未同步';
  @StorageProp('identitySyncTime') private syncTime: number = 0;
  @State private davLabel: string = '未配置';
  @State private deviceRole: string = '尚未绑定';
  @State private cover: number = 0;
  private updateCover(): void {
    const covered = !!this.page() && !this.pane();
    if (this.quiet || !this.visible) { this.cover = covered ? 1 : 0; return; }
    this.getUIContext().animateTo(Motion.ease(covered ? 190 : Motion.pop, this.quiet), () => {
      this.cover = covered ? 1 : 0;
    });
  }
  @State private tabShift: number = 0;
  @State private panelShift: number = 0;
  @State private filterReveal: number = 1;
  @State private pulse: number = 1;
  @State private sectionReveal: number = 1;
  @State private tabBounce: number = 0;
  @State private pressScale: number = 1;
  private opened: boolean = false;
  private listsShown: Set<number> = new Set<number>();
  private claimList(index: number): boolean {
    if (this.listsShown.has(index)) return false;
    this.listsShown.add(index);
    return !this.quiet && this.tab === index;
  }

  private motionChanged = (reduced: boolean): void => {
    this.quiet = reduced || !this.visible;
    if (this.quiet) this.settle();
  };
  private settle(): void {
    this.entrance = 1; this.dockEntrance = 1; this.sectionReveal = 1;
    this.tabShift = 0; this.panelShift = 0; this.filterReveal = 1;
    this.pulse = 1; this.pressScale = 1; this.dragging = false;
  }
  private repaint(change: () => void): void {
    if (this.quiet || !this.visible) change();
    else this.getUIContext().animateTo(Motion.ease(Motion.content, false), change);
  }
  private press(event: TouchEvent): void {
    if (this.quiet || event.type === TouchType.Move) return;
    const down = event.type === TouchType.Down;
    this.getUIContext().animateTo(Motion.ease(down ? 90 : 180, false), () => {
      this.pressScale = down ? 0.97 : 1;
    });
  }
  private setDrag(active: boolean): void {
    if (this.dragging === active) return;
    this.getUIContext().animateTo(Motion.ease(180, this.quiet), () => { this.dragging = active; });
  }
  private changeFilter(index: number): void {
    if (index === this.filter) return;
    this.filter = index;
    if (this.quiet) return;
    this.filterReveal = 0;
    this.getUIContext().animateTo(Motion.ease(Motion.content, false), () => { this.filterReveal = 1; });
  }
  // In-place replacements share a panel and therefore have no insertion transition.
  private replaceContent(back: boolean): void {
    if (this.quiet || !this.visible) return;
    this.panelShift = back ? -1 : 1;
    this.getUIContext().animateTo(Motion.ease(this.pane() ? Motion.content : back ? Motion.pop : Motion.push, false),
      () => { this.panelShift = 0; });
  }
  @State private tab: number = 0;
  @State private mounted: boolean[] = [true, false, false, false];
  @State private stack: string[] = [];
  @State private licenseTitle: string = '';
  @State private selected: string = '';
  @State private search: string = '';
  @State private accountLoaded: boolean = false;
  @State private manualPort: boolean = false;
  @State private scanning: boolean = false;
  @State private frames: UpdateFrame[] = [];
  private progressChanged = (frames: UpdateFrame[]): void => {
    if (this.visible) this.frames = frames;
  };
  private watchingProgress: boolean = false;
  private syncProgress(): void {
    const watch = this.visible && (this.page() === '应用详情' || (this.tab === 2 && (!this.page() || this.pane())));
    if (watch === this.watchingProgress) return;
    this.watchingProgress = watch;
    if (watch) UpdateProgress.watch(this.progressChanged);
    else {
      UpdateProgress.unwatch(this.progressChanged);
      this.frames = [];
    }
  }
  private progressFor(bundle: string): UpdateFrame | undefined {
    return this.frames.find((frame: UpdateFrame) => frame.bundle === bundle);
  }
  @State private resolving: string = '';
  @State private addTarget: string = '';
  @State private loadedRevision: number = 0;
  @State private addError: string = '';
  @StorageProp('wirelessDebugPhase') @Watch('onLinkPhaseChanged') private linkPhase: LinkPhase = 'idle';
  private scrolls: Scroller[] = [new Scroller(), new Scroller(), new Scroller(), new Scroller()];
  private detailScroll: Scroller = new Scroller();
  private subScroll: Scroller = new Scroller();
  private generation: number = 0;
  private titles: string[] = ['本地', '管理', '自动更新', '我的'];

  private readonly desktop: boolean = DeviceEnvironment.desktop();
  @State private layout: AdaptiveLayout = new AdaptiveLayout(360, 1);
  @StorageProp('installerFontScale') @Watch('bars') private fontScale: number = 0;
  @State private dragging: boolean = false;
  private readonly icons: Resource[] = [$r('sys.symbol.folder_fill'), $r('sys.symbol.square_stack_3d_fill'),
    $r('sys.symbol.arrow_clockwise'), $r('sys.symbol.person_fill')];
  private debugTitle(): string { return this.desktop ? '本机调试' : '无线调试'; }
  private pageTitle(): string { return this.page() === '无线调试' ? this.debugTitle() : this.page(); }
  private rail(): boolean { return this.desktop && this.layout.rail > 0; }
  private page(): string { return this.stack[this.stack.length - 1] || ''; }
  private split(): boolean { return this.desktop ? this.layout.split : this.usableWidth() >= 840 && (this.tab === 1 || this.tab === 2); }
  private pane(): boolean { return this.desktop ? this.layout.split : this.split() && (!this.page() || this.page() === '应用详情'); }
  private listWidth(): number { return this.desktop ? this.layout.list : this.pane() ? Math.min(this.usableWidth() * 0.43, 510) : Math.min(this.usableWidth(), 680); }
  private blocked(): boolean {
    return this.page() === '添加订阅' ? !!this.resolving :
      this.page() === '本机调试' ? this.connecting : !this.page() && this.actions.includes('picker');
  }
  private app(): HomeApp { return HomeModel.app(this.selected, this.records, this.sources); }
  private open(page: string, bundle: string = '', fromSettings: boolean = false): void {
    this.generation++;
    const previous = this.page();
    const previousBundle = this.selected;
    if (this.desktop && (page === '应用详情' || (page === '添加订阅' && !bundle) ||
      fromSettings || ['账号', '无线调试', '签名身份', '自身续签', '外观', '高级设置', '关于', '自动续签', '更新设置'].includes(page))) {
      if (this.page() === '无线调试') AppStorage.setOrCreate<boolean>('deviceAddressEditing', false);
      this.licenseTitle = '';
      if (page !== '应用详情' || this.page() !== page) {
        this.stack = [];
        this.selected = '';
      }
    }
    if (page === '应用详情') {
      this.selected = bundle;
      if (this.page() === page) {
        if (previousBundle !== bundle) this.replaceContent(false);
        this.detailScroll.scrollEdge(Edge.Top);
        return;
      }
    }
    if (page === '添加订阅') {
      this.addTarget = bundle;
      this.repo = ''; this.channel = bundle && this.app().source?.preview ? 1 : 0; this.addError = '';
    }
    if (page === '无线调试') this.manualPort = false;
    this.stack = this.stack.concat([page]);
    this.syncProgress();
    this.updateCover();
    if (previous && previous !== '应用详情' && page !== '应用详情') this.replaceContent(false);
    if (page === '调试证书') this.readCertificates(true);
    if (page === '签名身份') this.readAccount();
  }
  private back(): void {
    if (!this.stack.length) return;
    if (this.licenseTitle) { this.licenseTitle = ''; return; }
    this.generation++;
    if (this.page() === '无线调试') {
      this.manualPort = false;
      AppStorage.setOrCreate<boolean>('deviceAddressEditing', false);
    }
    if (this.page() === '应用详情') this.selected = '';
    this.stack = this.stack.slice(0, -1);
    if (this.page() === '签名身份') this.readAccount();
    this.syncProgress();
    this.updateCover();
    if (this.page()) this.replaceContent(true);
  }
  onBackPress(): boolean {
    if (!this.stack.length) return false;
    this.back();
    return true;
  }
  private toast(message: string): void {
    if (!message || !this.visible) return;
    try { this.getUIContext().getPromptAction().showToast({ message: message, duration: 2400 }); }
    catch (_) { /* The window may have closed while an action was running. */ }
  }
  private issue(): string {
    if (!this.accountLoaded) return '';
    return HomeModel.issue(!!this.accountLabel, this.reauth, this.identityStatus,
      this.linkPhase, this.selfStatus, this.records);
  }
  private issueText(): string {
    switch (this.issue()) {
      case '账号': return this.reauth ? '请重新登录华为账号' : '登录华为账号以准备签名';
      case '无线调试':
        if (this.linkPhase === 'authorization') return '请授权本机调试';
        return this.desktop ? '连接本机调试' : '连接本机无线调试';
      case '签名身份': return '签名身份需要处理';
      case '自身续签': return '安装器续签需要处理';
      default: return (this.records.find((r: InstallationRecord) => HomeModel.problem(r))?.name || '应用') + ' · 续签待处理';
    }
  }
  @State private connecting: boolean = false;
  private retrySetup(): void {
    this.action('identity', async () => {
      RenewalService.hold('retry-identity');
      try {
        await RenewalService.waitForCurrent();
        await InstallerSetup.waitForPreparation();
        if (JobScheduler.runningJobIds().length) throw new Error('请先完成当前安装');
        const account = await AccountService.current(this.context());
        if (account) await SigningIdentityRecovery.retryCertificate(this.context(), account);
      } finally { RenewalService.release('retry-identity'); }
      InstallerSetup.reset();
      InstallerSetup.resume(this.context()).catch(() => {});
    });
  }
  @State private filter: number = 0;
  @State private retainAndRenew: boolean = false;
  @State private records: InstallationRecord[] = [];
  @State private leadDays: number = 7;
  @State private accountLabel: string = '';
  @State private avatar: string = '';
  @State private port: string = '';
  private linkedAtLastResume: boolean = false;
  @State private actions: string[] = [];
  @State private mode: number = 0;
  @State private viewportWidth: number = 360;
  @State private viewportHeight: number = 780;
  @State private top: number = 32;
  @State private bottom: number = 20;
  @State private leftInset: number = 0;
  @State private rightInset: number = 0;
  private usableWidth(): number { return Math.max(1, this.viewportWidth - this.leftInset - this.rightInset); }
  private narrow(): boolean { return this.usableWidth() < 320; }
  @StorageProp('installerSystemDark') @Watch('bars') private systemDark: boolean = false;
  @StorageProp('accountRevision') @Watch('accountChanged') private accountRevision: number = 0;
  @StorageProp('accountReauthRequired') private reauth: boolean = false;
  @StorageProp('identityStatus') private identityStatus: string = '等待登录';
  @StorageProp('selfStatus') private selfStatus: string = '等待登录';
  @StorageProp('installationHistoryRevision') @Watch('historyChanged') private historyRevision: number = 0;
  @StorageProp('wirelessLinkRevision') @Watch('connectionChanged') private connectionRevision: number = 0;
  private frame: InstallerWindow = new InstallerWindow();
  private visible: boolean = false;
  private accountRead: number = 0;
  private historyRead: number = 0;
  private context(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  private palette(): Palette { return Palette.forMode(this.dark()); }
  private dark(): boolean { return this.mode === 2 || (this.mode === 0 && this.systemDark); }
  private bars(): void {
    try { this.applyBars(); } catch (_) { /* Window may already be detached. */ }
  }
  private applyBars(): void {
    if (!this.visible) return;
    const win = window.findWindow(this.getUIContext().getWindowName() ?? '');
    InstallerWindow.paint(win, this.palette().bg, this.dark());
    const safe = InstallerWindow.insets(this.getUIContext());
    this.top = safe.top; this.bottom = safe.bottom;
    this.leftInset = safe.left; this.rightInset = safe.right;
    if (this.desktop) {
      const metrics = new AdaptiveLayout(this.usableWidth(), this.fontScale || this.context().config.fontSizeScale || 1);
      if (metrics.rail !== this.layout.rail || metrics.list !== this.layout.list || metrics.detail !== this.layout.detail ||
        metrics.detailX !== this.layout.detailX || metrics.listX !== this.layout.listX || metrics.inset !== this.layout.inset) this.layout = metrics;
    }
    const cover = this.page() && !this.pane() ? 1 : 0;
    if (this.cover !== cover) this.cover = cover;
    this.syncProgress();
  }
  private appearance(value?: number): void {
    const store = preferences.getPreferencesSync(this.context(), { name: 'installer-display' });
    this.mode = value ?? Number(store.getSync('appearance', 0));
    AppStorage.setOrCreate<number>('installerAppearance', this.mode);
    if (value !== undefined) {
      store.putSync('appearance', value);
      store.flush().catch(() => { this.toast('外观偏好未保存'); });
    }
    this.bars();
  }
  @State private entrance: number = 1;
  @State private dockEntrance: number = 1;
  onPageShow(): void {
    if (this.visible) return;
    this.visible = true;
    this.quiet = false;
    try {
      this.motionChanged(accessibility.isAnimationReduceEnabledSync());
      accessibility.onAnimationReduceStateChange(this.motionChanged);
    } catch (_) {}
    const fromGuide = AppStorage.get<boolean>('guideReveal') === true;
    if (fromGuide) AppStorage.setOrCreate<boolean>('guideReveal', false);
    if ((!this.opened || fromGuide) && !this.quiet) {
      this.entrance = 0; this.dockEntrance = 0;
      this.getUIContext().animateTo(Motion.ease(Motion.entrance, false), () => { this.entrance = 1; });
      this.getUIContext().animateTo(Motion.spring(false, 100), () => { this.dockEntrance = 1; });
    }
    this.opened = true;
    this.syncProgress();
    if (this.page() === '调试证书') this.readCertificates();
    this.foregroundCheck();
    this.frame.watch(this.getUIContext(), () => this.bars());
    try { this.appearance(); this.retainAndRenew = InstallationHistory.defaultRetention(this.context()); } catch (_) { this.toast('暂时无法读取外观偏好'); }
    this.reload();
  }
  onPageHide(): void {
    if (!this.visible) return;
    this.frame.stop(); this.visible = false; this.quiet = true;
    this.syncProgress();
    try { accessibility.offAnimationReduceStateChange(this.motionChanged); } catch (_) {}
    this.settle();
    AppStorage.setOrCreate<boolean>('deviceAddressEditing', false);
  }
  aboutToDisappear(): void { this.onPageHide(); }
  private historyChanged(): void {
    if (!this.visible) return;
    const revision = ++this.historyRead;
    InstallationHistory.list(this.context()).then((records: InstallationRecord[]) => {
      if (this.visible && this.historyRead === revision) {
        const sorted = records.sort((a, b) => b.installedAt - a.installedAt);
        if (sorted.length < this.records.length) this.repaint(() => { this.records = sorted; });
        else this.records = sorted;
        this.loadedRevision = this.historyRevision;
      }
    }).catch(() => { if (this.historyRead === revision) this.toast('暂时无法读取安装历史'); });
  }
  @State private certificates: DebugCertificate[] = [];
  @State private certificateMessage: string = '';
  @State private deletingCertificate: string = '';
  private certRead: number = 0;
  private certificateEntrance: boolean = false;
  private async readCertificates(entering: boolean = false): Promise<void> {
    const id = ++this.certRead;
    const revision = this.accountRevision;
    this.certificates = [];
    this.certificateMessage = '正在读取调试证书';
    try {
      const items = await debugCertificates(this.context());
      if (id !== this.certRead || revision !== this.accountRevision || this.page() !== '调试证书') return;
      this.certificateEntrance = entering && this.visible && !this.quiet;
      this.certificates = items;
      this.certificateMessage = items.length ? '' : '暂无调试证书';
    } catch (error) {
      if (id === this.certRead && revision === this.accountRevision) {
        this.certificateMessage = this.accountLabel ? '暂时无法读取调试证书' : '请先登录华为开发者账号';
      }
    }
  }
  private accountChanged(): void {
    this.readAccount();
    if (this.page() === '调试证书') this.readCertificates();
  }
  private deleteCertificate(item: DebugCertificate): void {
    if (!item.canDelete) {
      this.toast(item.deleteReason || '当前证书无法删除');
      return;
    }
    this.action('identity', async () => {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '删除云端调试证书？',
        message: item.name + '\n' + item.deadline + '\n删除后关联 Profile 可能失效，已安装应用和应用数据会保留。',
        buttons: [{ text: '取消', color: this.palette().textSecondary },
          { text: '删除', color: this.palette().danger }] });
      if (result.index !== 1) return;
      RenewalService.hold('delete-certificate');
      this.deletingCertificate = item.id;
      try {
        await InstallerSetup.waitForPreparation();
        await RenewalService.waitForCurrent();
        if (InstallRequests.pending() || JobScheduler.runningJobIds().length) {
          throw new Error('请先完成当前安装');
        }
        await CertificateManager.remove(this.context(), item.id);
        this.toast('已删除云端调试证书');
        await this.readCertificates();
      } finally {
        this.deletingCertificate = '';
        RenewalService.release('delete-certificate');
      }
    });
  }
  private async readAccount(): Promise<void> {
    const revision = ++this.accountRead;
    try {
      const account = await AccountService.current(this.context());
      const role = account ? await SigningIdentityRecovery.role(this.context(), account).catch(() => '待核对') : '尚未绑定';
      const details = account && this.page() === '签名身份' ?
        await IdentityManagement.state(this.context()).catch(() => undefined) : undefined;
      if (this.visible && this.accountRead === revision) {
        if (details) {
          this.davLabel = !details.config.enabled ? '未配置' : details.config.writable ? '已配置' : '仅支持恢复';
          AppStorage.setOrCreate<number>('identitySyncTime', details.last);
        }
        this.accountLoaded = true;
        this.deviceRole = role;
        this.leadDays = RenewalPolicy.days(account?.developerVerified);
        this.accountLabel = account?.label || '';
        this.avatar = account?.avatarUrl || '';
      }
    } catch (_) { if (this.accountRead === revision) this.toast('暂时无法读取账号'); }
  }
  private lastSync(): string {
    if (!this.syncTime) return '暂无';
    const date = new Date(this.syncTime);
    const day = localDate(this.syncTime);
    return (day === localDate(Date.now()) ? '今天' : day) + ' ' +
      String(date.getHours()).padStart(2, '0') + ':' + String(date.getMinutes()).padStart(2, '0');
  }

  private syncIdentity(): void {
    this.action('identity', async () => {
      try {
        await IdentitySyncService.run(this.context(), true, false, true);
        await this.readAccount();
        await RenewalService.run(this.context());
      } catch (error) { this.toast(IdentitySyncService.describe(error as Object)); }
    });
  }

  private onLinkPhaseChanged(): void {
    if (this.visible && !this.quiet && this.linkPhase === 'connected') {
      this.pulse = 0;
      this.getUIContext().animateTo(Motion.ease(420, false), () => { this.pulse = 1; });
    }
  }
  private connectionChanged(): void {
    // Task resumption stays on the verified revision, independent of UI notifications.
    const linked = HdcDeviceBridge.deviceLinked();
    const restored = !this.linkedAtLastResume && linked;
    this.linkedAtLastResume = linked;
    if (restored && this.visible && !this.actions.includes('identity')) InstallerSetup.resume(this.context(), true);
  }
  private reload(): void {
    if (!this.visible) return;
    this.readUpdates(); this.readAccount(); this.historyChanged(); this.connectionChanged();
    new HdcDeviceBridge(this.context()).savedPort().then((port: number) => {
      if (this.visible && !this.manualPort) this.port = port ? String(port) : '';
    }).catch(() => {});
  }
  private async action(key: string, work: (task: TaskHandle) => Promise<void>): Promise<void> {
    const task = TaskRegistry.begin(key);
    if (!task) { this.toast('正在处理此任务'); return; }
    const generation = this.generation;
    this.actions = this.actions.concat([key]);
    try { await work(task); } catch (error) {
      if (task.cancelled) return;
      const message = cleanFailure(String(error));
      if (generation !== this.generation && (task.key.startsWith('app:') || task.key === 'subscribe')) return;
      if (message !== '未选择安装文件' && message !== '已取消选择') {
        if (this.page() === '添加订阅' && this.resolving === task.id) this.addError = message;
        else this.toast(message);
      }
    } finally {
      task.finish();
      this.actions = this.actions.filter((name: string) => name !== key);
      if (this.resolving === task.id) this.resolving = '';
      this.reload();
    }
  }
  private drop(event: DragEvent): void {
    this.setDrag(false);
    try {
      const uri = PackageDrop.uri(event.getData().getRecords());
      if (uri && !this.blocked() && !InstallRequests.pending()) {
        event.setResult(DragResult.DRAG_SUCCESSFUL);
        this.choose(uri);
        return;
      }
      this.toast(uri ? '请先完成当前任务' : '请拖入单个 HAP 或 APP 文件');
    } catch (_) { this.toast('无法读取文件，请点击选择安装包'); }
    event.setResult(DragResult.DRAG_FAILED);
  }
  private async choose(uri: string = ''): Promise<void> {
    await this.action('picker', async () => {
      const context = this.context();
      RenewalService.hold('file-picker');
      try {
        const preview = await LocalImport.pickPreview(context, uri).catch((error: Error) => {
          if (error.message === '未选择安装文件') return undefined;
          InstallRequests.stageLocalFailure(error.message || '无法读取安装包');
          return undefined;
        });
        if (!preview && !InstallRequests.localPending()) return;
        if (preview) {
          try { InstallRequests.stageLocal(preview); }
          catch (error) { LocalImport.discardPreview(context, preview); throw error as Error; }
        }
        try { await this.getUIContext().getRouter().pushUrl({ url: 'pages/Installer' }); }
        catch (error) {
          InstallRequests.takeLocalFailure();
          const unused = InstallRequests.takeLocal();
          if (unused) LocalImport.discardPreview(context, unused);
          throw error as Error;
        }
      } finally { RenewalService.release('file-picker'); }
    });
  }
  private login(): void {
    this.action('identity', async () => {
      if (InstallRequests.pending() || JobScheduler.runningJobIds().length) throw new Error('请先完成当前安装任务');
      const account = await InstallerSetup.login(this.context());
      this.leadDays = RenewalPolicy.days(account.developerVerified);
      this.accountRead++; this.accountLabel = account.label; this.avatar = account.avatarUrl;
      InstallerSetup.resume(this.context());
    });
  }
  private logout(): void {
    this.action('identity', async () => {
      const answer = await this.getUIContext().getPromptAction().showDialog({ title: '退出开发者账号？',
        message: '自动续签将暂停。本机的签名材料、安装记录和保留的原包都会保留。',
        buttons: [{ text: '取消', color: this.palette().textSecondary }, { text: '退出登录', color: this.palette().danger }] });
      if (answer.index !== 1) return;
      await InstallerSetup.logout(this.context());
      this.leadDays = 7; this.accountRead++; this.accountLabel = ''; this.avatar = '';
    });
  }
  private async importKey(): Promise<void> {
    await this.action('identity', async () => {
      RenewalService.hold('key-import');
      try {
        await RenewalService.waitForCurrent();
        const selection = await new picker.DocumentViewPicker(this.context()).select({
          fileSuffixFilters: ['PKCS#8 EC 私钥|.pem'], maxSelectNumber: 1 });
        if (!selection.length) return;
        const file = fileIo.openSync(selection[0], fileIo.OpenMode.READ_ONLY);
        try {
          const size = fileIo.statSync(file.fd).size;
          if (size <= 0 || size > 4096) throw new Error('私钥文件大小无效');
          const bytes = new ArrayBuffer(size);
          if (fileIo.readSync(file.fd, bytes) !== size) throw new Error('私钥文件读取不完整');
          await SigningIdentityRecovery.importInitialKey(this.context(), new util.TextDecoder('utf-8', { fatal: true }).decodeToString(new Uint8Array(bytes)));
          this.toast('已导入原签名私钥');
        } finally { fileIo.closeSync(file); }
      } finally { RenewalService.release('key-import'); }
      InstallerSetup.reset(); InstallerSetup.resume(this.context());
    });
  }
  private connect(): void {
    this.action('device', async () => {
      AppStorage.setOrCreate<boolean>('deviceAddressEditing', false);
      this.connecting = true;
      const generation = this.generation;
      try {
        await InstallerSetup.connect(this.context(), this.manualPort ? this.port.trim() : '');
        if (generation === this.generation) this.manualPort = false;
      } catch (error) {
        if (generation === this.generation) this.manualPort = true;
        throw error as Error;
      } finally { this.connecting = false; }
      InstallerSetup.resume(this.context(), true);
    });
  }
  private async importSelf(): Promise<void> {
    await this.action('identity', async () => {
      const context = this.context();
      RenewalService.hold('import-self');
      try {
        await RenewalService.waitForCurrent();
        await InstallerSetup.waitForPreparation();
        const preview = await LocalImport.pickPreview(context);
        try {
          const row = await SelfRenewal.prepare(context, preview.cachePath);
          const status = row.lastError || '自身原包已核对';
          this.toast(status);
          AppStorage.setOrCreate<string>('selfStatus', status);
        } finally { LocalImport.discardPreview(context, preview); }
      } finally { RenewalService.release('import-self'); }
    });
  }
  private async checkRenewal(bundle: string): Promise<void> {
    await this.action('app:' + bundle, async () => {
      await InstallerSetup.waitForPreparation();
      await RenewalService.checkResult(this.context(), bundle);
      const row = (await InstallationHistory.list(this.context())).find((item: InstallationRecord) => item.bundleName === bundle);
      if (!row) throw new Error('请先安装并保留原包');
      if (row.pendingJobId && !row.lastError) throw new Error('续签尚未完成，等待下次核对');
      this.toast(cleanFailure(row.lastError) || '续签结果已核对');
      if (bundle === SelfRenewal.BUNDLE) AppStorage.setOrCreate<string>('selfStatus', row.lastError || (row.autoRenew ? '自身续签已就绪' : '自动续签已关闭'));
    });
  }
  private async toggle(row: InstallationRecord, enabled: boolean): Promise<void> {
    await this.action('app:' + row.bundleName, async () => {
      if (enabled && !await InstallationHistory.validOriginal(this.context(), row)) throw new Error('请先安装并保留原始安装包');
      if (enabled) await InstallationHistory.setAutoRenew(this.context(), row, true);
      else await RenewalService.disableAutoRenew(this.context(), row);
      if (row.bundleName === SelfRenewal.BUNDLE) {
        AppStorage.setOrCreate<string>('selfStatus', enabled ? row.lastError || '自身续签已就绪' : '自动续签已关闭');
      }
    });
  }
  private async removeOriginal(row: InstallationRecord): Promise<void> {
    await this.action('app:' + row.bundleName, async () => {
      const result = await this.getUIContext().getPromptAction().showDialog({ title: '删除保留的安装包',
        message: '安装历史和已安装应用会保留，自动续签将关闭。',
        buttons: [{ text: '取消', color: '#777777' }, { text: '删除原包', color: '#C42B32' }] });
      if (result.index === 1) await InstallationHistory.forgetOriginal(this.context(), row.bundleName);
    });
  }
  private removeRecord(row: InstallationRecord): void {
    this.action('app:' + row.bundleName, async () => {
      const context = this.context();
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '删除这条安装记录？',
        message: '删除“' + row.name + '”的历史和保留的安装包，停止自动续签。已安装应用及其数据会保留。',
        buttons: [{ text: '取消', color: this.palette().textSecondary }, { text: '删除', color: this.palette().danger }] });
      if (result.index !== 1) return;
      if (row.bundleName === SelfRenewal.BUNDLE) await InstallerSetup.waitForPreparation();
      await InstallationHistory.remove(context, row, true);
      if (this.page() === '应用详情' && this.selected === row.bundleName && (this.desktop || !this.app().source)) this.back();
      if (row.bundleName === SelfRenewal.BUNDLE) {
        AppStorage.setOrCreate<string>('selfStatus', '已移除，可在高级设置导入原包恢复');
      }
    });
  }
  private openProject(): void {
    this.context().startAbility({ action: 'ohos.want.action.viewData', uri: 'https://github.com/houzijun3/hap-debug-installer' })
      .catch((error: Error) => { this.toast(String(error)); });
  }
  private async scan(bundle: string = ''): Promise<void> {
    if (!bundle && this.scanning) return;
    if (bundle && TaskRegistry.get('app:' + bundle)) { this.toast('正在处理此应用'); return; }
    if (!bundle) this.scanning = true;
    try {
      await RenewalService.updates(() => UpdateFlow.scan(this.context(), true, false, bundle));
      this.toast('检查完成');
    } catch (error) {
      this.toast(String(error).replace(/^Error: /, ''));
    } finally {
      if (!bundle) this.scanning = false;
      this.reload();
    }
  }
  private shortcut(row: Source): void {
    if (row.paused || HomeModel.shortcut(row) === '立即更新') this.resolveUpdate(row);
    else this.scan(row.bundle);
  }
  private pause(row: Source): void {
    this.action('app:' + row.bundle, async () => {
      const db = new Updates(this.context());
      const current = db.find(row.bundle);
      if (!current || current.revision !== row.revision) throw new Error('订阅已变化，请重试');
      current.paused = true;
      current.status = '';
      db.save(current);
    });
  }
  @StorageProp('updateRevision') @Watch('readUpdates') private updateRevision: number = 0;
  @StorageProp('entryForeground') @Watch('foregroundCheck') private foreground: number = 0;
  @State private sources: Source[] = [];
  @State private repo: string = '';
  @State private channel: number = 0;
  @State private mobile: boolean = false;
  private selfChecking: boolean = false;
  private readUpdates(): void {
    const db = new Updates(this.context());
    const rows = db.list();
    if (this.sources.length && (rows.length !== this.sources.length ||
      rows.some((row: Source, i: number) => row.revision !== this.sources[i].revision))) {
      this.repaint(() => { this.sources = rows; });
    } else this.sources = rows;
    this.mobile = db.get('mobile') === 'yes';
  }
  private foregroundCheck(): void {
    if (this.visible && !this.actions.includes('identity')) this.checkSelf(false).catch(() => {});
  }
  private async checkSelf(manual: boolean): Promise<void> {
    if (this.selfChecking) { if (manual) this.toast('正在检查更新'); return; }
    this.selfChecking = true;
    try {
      const db = new Updates(this.context());
      const cached = db.get('official');
      let item: Candidate;
      if (!manual && cached && Number(db.get('officialAt')) + PERIOD > Date.now()) {
        item = JSON.parse(cached) as Candidate;
      } else {
        item = await UpdateFlow.github(db, SELF_REPO, false);
        if (item.source.identity !== '88596917/1497952778' || !item.digest ||
          item.asset !== 'hap-debug-installer-' + item.source.tag.replace(/^v/, '') + '-unsigned.hap') throw new Error('官方发布身份或摘要异常');
        db.set('official', JSON.stringify(item));
        db.set('officialAt', String(Date.now()));
      }
      const tag = item.source.tag;
      if (!Policy.higher(tag, LocalBundles.selfVersionName())) {
        if (manual) this.toast('安装器已是最新版本');
        return;
      }
      if (!this.visible || (!manual && this.actions.includes('identity')) || !Policy.remind(tag, LocalBundles.selfVersionName(), db.get('ignored'), manual)) return;
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: 'HAP调测安装器 ' + tag,
        message: (item.size / 1048576).toFixed(1) + ' MB\n\n' + item.notes,
        buttons: [{ text: '立即更新', color: this.palette().accent }, { text: '稍后更新', color: this.palette().textSecondary },
          { text: '当前版本不再提醒', color: this.palette().textSecondary }] });
      if (choice.index === 2) db.set('ignored', tag);
      if (choice.index !== 0) return;
      await RenewalService.waitForCurrent();
      if (RenewalService.paused() || JobScheduler.runningJobIds().length) throw new Error('请等待当前任务完成');
      await UpdateFlow.inspect(this.context(), item, SELF_BUNDLE);
      await this.showUpdate(item);
    } finally { this.selfChecking = false; }
  }
  private async showUpdate(item: Candidate): Promise<void> {
    if (!item.job) throw new Error('未获取安装包');
    try {
      InstallRequests.stageLocal(item.job);
      InstallRequests.update = item;
      await this.getUIContext().getRouter().pushUrl({ url: 'pages/Installer' });
    } catch (error) {
      if (InstallRequests.update === item) {
        InstallRequests.update = undefined;
        InstallRequests.takeLocal();
      }
      LocalImport.discardPreview(this.context(), item.job);
      throw error as Error;
    }
  }
  private resolveUpdate(row?: Source, changeChannel: boolean = false): void {
    if (!row && this.resolving) return;
    const generation = this.generation;
    const expected = row?.bundle || this.addTarget;
    if (expected && this.progressFor(expected)) { this.toast('正在处理此应用'); return; }
    const active = (): boolean => this.visible && (generation === this.generation ||
      (!!row && !changeChannel && this.page() === '应用详情' && this.selected === row.bundle));
    this.action(expected ? 'app:' + expected : 'subscribe', async (task: TaskHandle) => {
      if (!row) { this.resolving = task.id; this.addError = ''; }
      const context = this.context();
      const db = new Updates(context, task);
      const repo = row?.repo || Policy.repo(this.repo);
      const preview = row ? (changeChannel ? !row.preview : row.preview) : this.channel === 1;
      const ui = this.getUIContext();
      const progress = expected ? new UpdateProgress(expected, task.id) : undefined;
      let item: Candidate;
      let job: InstallJob;
      try {
        item = await UpdateFlow.github(db, repo, preview, row?.pattern || '', ui);
        if (!task.active() || !active()) return;
        job = await UpdateFlow.inspect(context, item, expected, progress, task);
      } catch (error) {
        if (task.active() && row && !changeChannel && active()) {
          const message = cleanFailure(String(error));
          const current = db.find(row.bundle);
          if (current && current.revision === row.revision && message !== '已取消选择') {
            if (error instanceof AppQueryError) current.queryRetryAt = Date.now() + 60000;
            else if (!current.paused) {
              current.status = message.slice(0, 240);
              current.retry = Date.now() + 60000;
            }
            if (error instanceof AppQueryError || !current.paused) db.save(current);
          }
        }
        throw error as Error;
      } finally { progress?.end(); }
      let staged = false;
      try {
        if (!task.active() || !active()) return;
        const source = item.source;
        if (!expected && TaskRegistry.get('app:' + source.bundle)) throw new Error('正在处理此应用，请稍后重试');
        if (source.bundle === SELF_BUNDLE) throw new Error('请在「我的」中检查安装器更新');
        const previous = db.find(source.bundle);
        if (row && row.revision !== previous?.revision) throw new Error('订阅已变化，请重试');
        source.revision = previous?.revision || '';
        if (!row && previous && Policy.sameSettings(previous, source)) {
          if (this.page() === '添加订阅') this.back();
          this.toast('已订阅该来源');
          return;
        }
        if (!await UpdateFlow.trust(ui, item, previous) || !active()) return;
        if (!expected && TaskRegistry.get('app:' + source.bundle)) throw new Error('正在处理此应用，请稍后重试');
        if ((db.find(source.bundle)?.revision || '') !== source.revision) throw new Error('订阅已变化，请重试');
        if (item.version && (!row || changeChannel || job.versionCode <= item.version)) {
          UpdateFlow.bind(db, item, undefined, !!previous?.paused && !previous.status && (!row || changeChannel));
          if (!row && this.page() === '添加订阅') this.back();
          this.toast(source.paused ? source.status || '已保存，自动更新已暂停' : changeChannel ? '已切换更新通道' :
            !row || row.paused ? '已启用自动更新' : '未发现更高的内部版本');
          return;
        }
        item.subscribe = true;
        if (!row && this.page() === '添加订阅') this.back();
        staged = true;
        task.finish();
        await this.showUpdate(item);
      } finally { if (!staged) LocalImport.discardPreview(context, job); }
    });
  }
  private removeSource(row: Source): void {
    this.action('app:' + row.bundle, async () => {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '移除订阅？', message: row.title + ' 将停止自动更新。已安装应用、数据和续签记录会保留。',
        buttons: [{ text: '取消', color: this.palette().textSecondary }, { text: '移除', color: this.palette().danger }] });
      if (result.index === 1) {
        new Updates(this.context()).save(row, true);
        if (this.page() === '应用详情' && this.selected === row.bundle && (this.desktop || !this.app().record)) this.back();
      }
    });
  }
  @Styles private group() {
    .width('100%').borderRadius(this.desktop ? 18 : 22).backgroundColor(this.palette().surface).clip(true)
  }
  @Builder private section(title: string) {
    Text(title).fontSize(this.desktop ? 15 : 14).fontWeight(FontWeight.Medium).fontColor(this.palette().textSecondary)
      .width('100%').padding({ top: 8, left: 12, right: 12 })
  }
  @Builder private note(text: string) {
    Text(text).fontSize(14).fontColor(this.palette().textSecondary).width('100%')
      .padding({ left: 12, right: 12 })
  }
  @Builder private line() {
    Divider().color(this.palette().border).padding({ left: 16, right: 16 })
  }
  @Builder private arrow() {
    SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.palette().textTertiary])
  }
  private activeSetting(title: string): boolean {
    if (!this.desktop || this.tab !== 3 || !this.pane()) return false;
    const root = this.stack[0];
    return title === (root === '无线调试' ? this.debugTitle() : root);
  }
  @Builder private menu(title: string, value: string | (() => string), action: () => void, icon?: Resource) {
    Row({ space: 10 }) {
      if (icon) { SymbolGlyph(icon).fontSize(21).fontColor([this.palette().accent]).width(24) }
      Text(title).fontSize(16).fontColor(this.palette().text).layoutWeight(1)
      if (value) {
        if (title === this.debugTitle() && !this.rail()) { this.connectionDot() }
        Text(typeof value === 'string' ? value : value()).fontSize(14).fontColor(this.palette().textSecondary)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '46%' })
      }
      this.arrow()
    }.width('100%').constraintSize({ minHeight: this.desktop ? 52 : 56 }).padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .backgroundColor(this.activeSetting(title) ? this.palette().accentSoft : Color.Transparent)
      .animation(Motion.ease(Motion.color, this.quiet))
      .clickEffect(Motion.press(this.quiet)).focusable(true).hoverEffect(HoverEffect.Highlight).onClick(action)
  }
  @Builder private info(title: string, value: string | (() => string)) {
    Row({ space: 14 }) {
      Text(title).fontSize(15).fontColor(this.palette().textBody).constraintSize({ maxWidth: '42%' })
      Text(typeof value === 'string' ? value : value()).fontSize(15).textAlign(TextAlign.End).fontColor(this.palette().text).layoutWeight(1)
        .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
    }.width('100%').padding(16)
  }
  @Builder private setting(label: string, on: boolean, change: (value: boolean) => void, disabled: boolean = false) {
    Row({ space: 12 }) {
      Text(label).fontSize(16).fontColor(this.palette().text).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: on }).selectedColor(this.palette().accent)
        .enabled(!disabled).onChange(change)
    }.width('100%').constraintSize({ minHeight: 58 }).padding({ left: 16, right: 12, top: 10, bottom: 10 })
  }
  @Builder private command(label: string, action: () => void, danger: boolean = false) {
    Button(label, { type: ButtonType.Normal }).fontSize(16).width('100%').height(52)
      .fontColor(danger ? this.palette().danger : this.palette().accent)
      .backgroundColor(this.palette().surface).borderRadius(18).enabled(!this.blocked()).clickEffect(Motion.press(this.quiet)).onClick(action)
  }
  @Builder private primary(label: string | (() => string), action: () => void) {
    Button(typeof label === 'string' ? label : label()).fontSize(16).fontWeight(FontWeight.Medium).width('100%').height(48)
      .backgroundColor(this.palette().accent).fontColor(this.palette().onAccent).enabled(!this.blocked()).clickEffect(Motion.press(this.quiet)).onClick(action)
  }
  @Builder private empty(label: string, icon: Resource) {
    Column({ space: 14 }) {
      SymbolGlyph(icon).fontSize(46).fontColor([this.palette().textTertiary])
      Text(label).fontSize(16).fontColor(this.palette().textSecondary).textAlign(TextAlign.Center)
    }.width('100%').padding(36)
  }
  private folderScale(): number {
    return this.quiet ? 1 : this.dragging ? 1.08 : 0.92 + this.dockEntrance * 0.08;
  }
  @Builder private chooseButton() {
    Button('选择安装包').height(this.desktop ? 46 : 48).width('100%')
      .constraintSize({ maxWidth: this.desktop ? 240 : '100%' })
      .fontSize(16).fontWeight(FontWeight.Medium)
      .backgroundColor(this.palette().accent).fontColor(this.palette().onAccent)
      .scale({ x: this.pressScale, y: this.pressScale }).onTouch((event: TouchEvent) => this.press(event))
      .enabled(!this.blocked()).onClick(() => { this.choose(); })
  }
  @Builder private desktopImport() {
    Column({ space: 16 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.folder_fill')).fontColor([this.palette().accent]).fontSize(48)
      }.width(80).height(80).backgroundColor(this.palette().accentSoft).borderRadius(24)
        .scale({ x: this.folderScale(), y: this.folderScale() })
      Text(this.dragging ? '松开以检查安装包' : '拖入 HAP 或 APP 文件').fontColor(this.palette().text)
        .fontSize(18).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center)
      this.chooseButton()
    }.width('100%').height(Math.max(260, Math.min(this.pane() ? 420 : 320, this.viewportHeight - 162)))
      .justifyContent(FlexAlign.Center).padding(20).borderRadius(20)
      .linearGradient({ angle: 155, colors: [[this.dragging ? this.palette().accentSoft : this.palette().hero, 0],
        [this.palette().surface, 0.86]] })
      .border({ width: this.dragging ? 2 : 1, color: this.dragging ? this.palette().accent : this.palette().borderStrong,
        style: BorderStyle.Dashed, radius: 20 })
      .onDragEnter(() => this.setDrag(true))
      .onDragLeave(() => this.setDrag(false))
      .onDrop((event: DragEvent) => this.drop(event))
    if (!this.pane()) { this.recentPanel() }
  }
  @Builder private localPanel() {
    Column({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.folder_fill')).fontSize(46).fontColor([this.palette().accent])
      }.width(84).height(84).borderRadius(42).backgroundColor(this.palette().surface).margin({ top: 6, bottom: 4 })
        .scale({ x: this.folderScale(), y: this.folderScale() })
      this.chooseButton()
      Text('支持 HAP 和 APP 格式').fontSize(13).fontColor(this.palette().textSecondary)
    }.width('100%').padding(22).borderRadius(26)
      .linearGradient({ angle: 155, colors: [[this.palette().accentSoft, 0], [this.palette().surface, 1]] })
    if (!this.desktop || !this.pane()) { this.recentPanel() }
  }
  @Builder private recentPanel() {
    if (this.issue()) {
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill')).fontSize(21).fontColor([this.palette().star])
        Text(this.issueText()).layoutWeight(1).fontSize(15).fontColor(this.palette().text)
        this.arrow()
      }.group().padding(16).transition(Motion.appear(this.quiet)).clickEffect(Motion.press(this.quiet)).focusable(true).hoverEffect(HoverEffect.Highlight).onClick(() => {
        const target = this.issue();
        if (target) this.open(target, target === '应用详情' ?
          this.records.find((r: InstallationRecord) => HomeModel.problem(r))?.bundleName || '' : '');
      })
    }
    if (this.records.length) {
      Row() {
        Text('最近安装').fontSize(18).fontWeight(FontWeight.Medium).layoutWeight(1).fontColor(this.palette().text)
        Text('全部记录').fontSize(14).fontColor(this.palette().accent).padding(8)
          .focusable(true).hoverEffect(HoverEffect.Highlight).onClick(() => { this.filter = 0; this.search = ''; this.onTabChanged(1); this.scrolls[1].scrollEdge(Edge.Top); })
      }.width('100%').padding({ top: 8, left: 8 })
      RecordList({ claimEntrance: () => this.claimList(0), desktop: this.desktop, leadDays: this.leadDays, rows: this.records.slice(0, 3), dark: this.dark(), compact: this.listWidth() < 360,
        show: (bundle: string) => this.open('应用详情', bundle) })
    }
  }
  private filtered(): InstallationRecord[] { return HomeModel.records(this.records, this.search, this.filter); }
  @Builder private managementPanel() {
    Search({ value: this.search, placeholder: '搜索应用名称或包名' }).height(46)
      .fontColor(this.palette().text).backgroundColor(this.palette().surface)
      .onChange((value: string) => { this.search = value; })
    OptionStrip({ labels: ['全部', '已保留', '自动续签'], active: this.filter, dark: this.dark(),
      select: (index: number) => this.changeFilter(index) })
  }
  @Builder private managementRows() {
    Column() { this.filteredRows() }.width('100%')
      .opacity(0.6 + 0.4 * this.filterReveal).translate({ y: 5 * (1 - this.filterReveal) })
  }
  @Builder private filteredRows() {
    if (this.filtered().length) {
      RecordList({ claimEntrance: () => this.claimList(1), desktop: this.desktop, leadDays: this.leadDays, rows: this.filtered(), dark: this.dark(), compact: this.listWidth() < 360,
        selected: this.selected, show: (bundle: string) => this.open('应用详情', bundle) })
    } else {
      this.empty(this.records.length ? '没有符合条件的应用' : '暂无安装记录', $r('sys.symbol.square_stack_3d'))
    }
  }
  @Builder private updatesPanel() {
    if (this.sources.length) {
      SubscriptionList({ claimEntrance: () => this.claimList(2), desktop: this.desktop, records: this.records, rows: this.sources, selected: this.selected, dark: this.dark(),
        cancel: (bundle: string) => UpdateFlow.cancel(this.context(), bundle, this.progressFor(bundle)?.id || ''),
        showing: this.tab === 2 && (!this.page() || this.pane()), frames: this.frames, show: (bundle: string) => this.open('应用详情', bundle),
        run: (row: Source) => this.shortcut(row) })
    } else {
      this.empty('点右上角的 ＋ 添加订阅', $r('sys.symbol.arrow_clockwise'))
    }
  }
  @Builder private addPanel() {
    if (this.addTarget) { this.note(this.app().name + ' · ' + this.addTarget) }
    this.section('GitHub 仓库')
    TextInput({ text: this.repo, placeholder: '仓库网址或 owner/repo' }).maxLength(240)
      .height(52).fontColor(this.palette().text).backgroundColor(this.palette().surface).enabled(!this.resolving)
      .onChange((input: string) => { this.repo = input; this.addError = ''; })
    this.section('更新通道')
    OptionStrip({ labels: ['仅正式版', '包含预发布版'], active: this.channel, dark: this.dark(),
      select: (index: number) => { if (!this.resolving) this.channel = index; } })
    if (!this.addTarget || !this.app().source) { this.note('自动更新风险较高，请仅添加你信任的仓库。') }
    if (this.addError) {
      Text(this.addError).fontSize(14).fontColor(this.palette().danger).width('100%').padding(12)
    }
    this.primary(this.resolving ? '正在读取安装包…' : this.addError ? '重试' : '预览应用', () => this.resolveUpdate())
  }
  @Builder private events(row: InstallationRecord) {
    Column() {
      ForEach(row.events.slice().reverse(), (event: InstallationEvent, index: number) => {
        if (index) { this.line() }
        Column() { this.info((event.renewal ? '续签  ' : '安装  ') + event.versionName, localDate(event.at, true)) }
          .width('100%')
      }, (event: InstallationEvent, index: number) => String(event.at) + ':' + index)
    }.group().transition(Motion.appear(this.quiet, 48))
  }
  @Builder private renewal(row: InstallationRecord) {
    this.section('安装与续签')
    Column() {
      this.info('安装时间', localDate(row.installedAt, true))
      this.line()
      this.info('授权到期', row.expiresAt ? localDate(row.expiresAt * 1000) +
        ' · ' + HomeModel.remaining(row) : '待核对')
      this.line()
      this.info('原始安装包', row.originalPath ? '已保留' : '未保留')
      if (row.originalPath) {
        this.line()
        this.setting(RenewalPolicy.label(row.expiresAt, row.installedAt, this.leadDays), row.autoRenew, (on: boolean) => { this.toggle(row, on); },
          this.actions.includes('app:' + row.bundleName) || (!!row.pendingJobId && !row.autoRenew))
        if (!row.expiresAt && !row.pendingJobId) {
          this.line()
          this.command('核对有效期', () => {
            this.action('app:' + row.bundleName, async () => {
              await InstallerSetup.waitForPreparation();
              await RenewalService.checkExpiry(this.context(), row);
              this.toast('已核对授权有效期');
            });
          })
        }
        if (row.pendingJobId) {
          this.line()
          this.command('核对续签结果', () => { this.checkRenewal(row.bundleName); })
        }
        if (isCertificateLimit(row.lastError)) {
          this.line()
          this.menu('查看证书', '', () => this.open('调试证书'))
        }
      }
    }.group()
    if (!row.autoRenew && row.lastError && !row.pendingJobId) {
      this.command('清除续签提示', () => {
        this.action('app:' + row.bundleName, async () => {
          await InstallationHistory.clearRenewalFailure(this.context(), row);
          this.toast('已清除续签提示');
        });
      })
    }
    if (row.lastError || row.pendingJobId) { this.note(cleanFailure(row.lastError) || '等待核对上次续签') }
  }
  @Builder private subscription(row: Source) {
    Column() {
      this.menu('更新来源', row.repo, () => this.open('添加订阅', row.bundle))
      this.line()
      this.menu('更新通道', row.preview ? '包含预发布版' : '仅正式版', () => this.resolveUpdate(row, true))
      this.line()
      this.info('GitHub 最新发布', row.tag || '待检查')
      this.line()
      this.info('本机安装包版本', row.current || '待检查')
      this.line()
      this.info('最新安装包版本', row.latest || '待核验')
      this.line()
      this.info('上次检查', row.checked ? localDate(row.checked, true) : '尚未检查')
      this.line()
      if (this.progressFor(row.bundle)) {
        UpdateMeter({ frame: this.progressFor(row.bundle), dark: this.dark(), showing: this.page() === '应用详情' })
        if (this.progressFor(row.bundle)?.cancellable) {
          this.line()
          this.command('取消', () => UpdateFlow.cancel(this.context(), row.bundle, this.progressFor(row.bundle)?.id || ''))
        }
      } else {
        this.info('状态', HomeModel.status(row))
      }
      if (!this.progressFor(row.bundle) && row.queryRetryAt && (row.status || row.paused)) {
        this.line()
        this.info('订阅状态', row.status || '已暂停')
      }
      if (row.tag) {
        this.line()
        this.menu('查看 Release', row.tag, () => {
          this.action('release:' + row.bundle, async () => {
            await this.context().startAbility({ action: 'ohos.want.action.viewData',
              uri: 'https://github.com/' + row.repo + '/releases/tag/' + encodeURIComponent(row.tag) });
          });
        })
      }
      if (!this.progressFor(row.bundle) && (row.paused || row.status === '有可用更新' || row.status.startsWith('等待 Wi-Fi'))) {
        this.line()
        this.command(row.paused ? HomeModel.shortcut(row) : '立即更新', () => this.resolveUpdate(row))
      }
      if (!row.paused && !this.progressFor(row.bundle)) {
        this.line()
        this.command('检查更新', () => { this.scan(row.bundle); })
        this.line()
        this.command('暂停自动更新', () => this.pause(row))
      }
    }.group()
    if (this.desktop && row.notes) {
      this.section('更新内容')
      Text(row.notes).fontSize(15).fontColor(this.palette().textBody).wordBreak(WordBreak.BREAK_ALL)
        .copyOption(CopyOptions.LocalDevice).width('100%').padding(16).backgroundColor(this.palette().surface).borderRadius(18)
    }
  }
  @Builder private desktopAppHeader(app: HomeApp) {
    Row({ space: 16 }) {
      HistoryIcon({ bundleName: app.bundle, version: app.record?.versionCode ?? 0, abilityName: app.record?.mainAbility || '', iconSize: 64 })
      Column({ space: 5 }) {
        Text(app.name).fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
          .wordBreak(WordBreak.BREAK_ALL)
        Text(app.version).fontSize(15).fontColor(this.palette().textBody)
        Text(app.bundle).fontSize(13).fontColor(this.palette().textSecondary)
          .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.group().padding(20)
  }
  @Builder private detail(app: HomeApp) {
    if (this.desktop) {
      this.desktopAppHeader(app)
    } else {
      Column({ space: 8 }) {
        HistoryIcon({ bundleName: app.bundle, version: app.record?.versionCode ?? 0, abilityName: app.record?.mainAbility || '' })
        Text(app.name).fontSize(21).fontWeight(FontWeight.Bold).fontColor(this.palette().text).textAlign(TextAlign.Center)
        Text(app.version).fontSize(15).fontColor(this.palette().textBody)
        Text(app.bundle).fontSize(13).fontColor(this.palette().textSecondary).copyOption(CopyOptions.LocalDevice)
          .wordBreak(WordBreak.BREAK_ALL).textAlign(TextAlign.Center)
      }.padding(12).width('100%')
    }
    if (app.record && (!this.desktop || this.tab !== 2)) { this.renewal(app.record) }
    this.section('自动更新')
    if (app.bundle === SELF_BUNDLE) {
      Column() {
        this.menu('检查更新', '官方正式版', () => { this.action('self-check', () => this.checkSelf(true)); })
      }.group()
    } else if (app.source) {
      this.subscription(app.source)
    } else {
      this.command('添加订阅', () => this.open('添加订阅', app.bundle))
    }
    if (app.record && this.desktop && this.tab === 2) { this.renewal(app.record) }
    if (app.record && app.record.events.length) {
      if (app.record.events.length > 3) {
        Column() {
          this.menu('安装与续签历史', String(app.record.events.length) + ' 条', () => this.open('安装与续签历史'))
        }.group()
      } else {
        this.section('安装与续签历史')
        this.events(app.record)
      }
    }
    this.section('管理')
    Column() {
      if (app.source) { this.command('移除订阅', () => { if (app.source) this.removeSource(app.source); }, true) }
      if (app.record) {
        if (app.source) { this.line() }
        if (app.record.originalPath && !app.record.pendingJobId && app.bundle !== SELF_BUNDLE) {
          this.command('删除原包', () => { if (app.record) this.removeOriginal(app.record); }, true)
          this.line()
        }
        this.command(app.record.originalPath ? '删除记录和安装包' : '删除记录',
          () => { if (app.record) this.removeRecord(app.record); }, true)
      }
    }.group()
  }
  @Builder private selectedPanel(history: boolean) {
    ForEach([this.app()], (app: HomeApp) => {
      if (history && app.record) { this.events(app.record) }
      else if (app.record || app.source) { this.detail(app) }
      else { this.empty('记录已移除', $r('sys.symbol.square_stack_3d')) }
    }, (app: HomeApp) => app.bundle + ':' + this.loadedRevision + ':' + (app.source?.revision || ''))
  }
  @Builder private accountHeader() {
    Row({ space: 14 }) {
      if (this.avatar.startsWith('https://')) {
        Image(this.avatar).alt($r('app.media.app_icon')).width(54).height(54).borderRadius(27)
      } else {
        SymbolGlyph($r('sys.symbol.person_fill')).fontSize(28).fontColor([this.palette().accent])
          .width(54).height(54).backgroundColor(this.palette().accentSoft).borderRadius(27)
      }
      Column({ space: 5 }) {
        Text(this.accountLabel || '登录华为账号').fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.reauth ? '登录已失效' : '华为开发者账号').fontSize(14)
          .fontColor(this.reauth ? this.palette().danger : this.palette().textSecondary)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.page() !== '账号') { this.arrow() }
    }.group().padding(18).backgroundColor(this.activeSetting('账号') ? this.palette().accentSoft : this.palette().surface)
      .clickEffect(Motion.press(this.quiet)).focusable(this.page() !== '账号').hoverEffect(HoverEffect.Highlight).onClick(() => { if (this.page() !== '账号') this.open('账号'); })
  }
  private connectionLabel(): string {
    const phase = this.linkPhase;
    if (phase === 'connected') return '已连接';
    if (phase === 'authorization') return '等待系统授权';
    return phase === 'waiting' || phase === 'restoring' ? '正在连接本机' : '未连接';
  }
  @Builder private minePanel() {
    this.accountHeader()
    this.section('设备与签名')
    Column() {
      this.menu(this.debugTitle(), () => this.connectionLabel(), () => this.open('无线调试'), $r('sys.symbol.wifi'))
      this.line()
      this.menu('签名身份', this.identityStatus.startsWith('证书有效至') ? '已就绪' : this.identityStatus,
        () => this.open('签名身份'), $r('sys.symbol.lock_fill'))
      this.line()
      if (this.desktop) {
        this.menu('调试证书', '', () => this.open('调试证书', '', true), $r('sys.symbol.lock_fill'))
        this.line()
      }
      this.menu('自身续签', this.selfStatus === '自身续签已就绪' ? '已就绪' : this.selfStatus,
        () => this.open('自身续签'), $r('sys.symbol.arrow_clockwise'))
    }.group().opacity(this.sectionReveal).translate({ y: (1 - this.sectionReveal) * 10 })
    this.section(this.desktop ? '自动化' : '安装与更新')
    if (this.desktop) {
      Column() {
        this.menu('自动续签', this.retainAndRenew ? '默认开启' : '默认关闭', () => this.open('自动续签'))
        this.line()
        this.menu('更新设置', '', () => this.open('更新设置'))
      }.group().opacity(this.sectionReveal).translate({ y: (1 - this.sectionReveal) * 10 })
    } else {
      Column() {
        this.retentionSetting()
        this.line()
        this.networkSetting()
      }.group().opacity(this.sectionReveal).translate({ y: (1 - this.sectionReveal) * 10 })
    }
    this.section('通用')
    Column() {
      this.menu('外观', ['跟随系统', '浅色', '深色'][this.mode], () => this.open('外观'))
      this.line()
      this.menu('高级设置', '', () => this.open('高级设置'))
      this.line()
      this.menu('重新体验引导', '', () => {
        this.action('welcome', async () => {
          await this.getUIContext().getRouter().pushUrl({ url: 'pages/Welcome', params: { replay: true } });
        });
      })
    }.group().opacity(this.sectionReveal).translate({ y: (1 - this.sectionReveal) * 10 })
    Column() {
      this.menu('关于', LocalBundles.selfVersionName(), () => this.open('关于'))
    }.group().opacity(this.sectionReveal).translate({ y: (1 - this.sectionReveal) * 10 })
  }
  @Builder private retentionSetting() {
      this.setting('默认保存安装包并自动续签', this.retainAndRenew, (on: boolean) => {
        this.action('retention', async () => {
          await InstallationHistory.setDefaultRetention(this.context(), on);
          this.retainAndRenew = on;
        });
      }, this.actions.includes('retention'))
  }
  @Builder private networkSetting() {
      this.setting('允许移动网络自动下载', this.mobile, (on: boolean) => {
        new Updates(this.context()).set('mobile', on ? 'yes' : '');
        this.mobile = on;
      })
  }
  @Builder private aboutPanel() {
    Column({ space: 8 }) {
      Image($r('app.media.app_icon')).width(88).height(88).borderRadius(22).margin({ bottom: 8 })
        .transition(Motion.appear(this.quiet, 45, 0.9))
      Text('HAP调测安装器').fontSize(23).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
        .textAlign(TextAlign.Center)
      Text(LocalBundles.selfVersionName()).fontSize(16).fontColor(this.palette().textSecondary)
        .copyOption(CopyOptions.LocalDevice)
    }.width('100%').padding({ top: 24, bottom: 26 })
    Column() {
      this.menu('检查更新', '', () => { this.action('self-check', () => this.checkSelf(true)); }, $r('sys.symbol.arrow_clockwise'))
    }.group()
    Column() {
      this.menu('隐私声明', '', () => this.open('隐私声明'))
      this.line()
      this.menu('开放源代码许可', '', () => this.open('开放源代码许可'))
      this.line()
      this.menu('项目源码与反馈', 'GitHub', () => this.openProject())
    }.group()
    Text('houzijun3').fontSize(14).fontColor(this.palette().textTertiary).margin({ top: 20 })
  }
  @Builder private privacyPanel() {
    Column({ space: 20 }) {
      ForEach(PRIVACY, (section: PrivacySection) => {
        Column({ space: 6 }) {
          Text(section.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
          Text(section.text).fontSize(15).lineHeight('23fp').fontColor(this.palette().textBody)
            .copyOption(CopyOptions.LocalDevice)
        }.width('100%').alignItems(HorizontalAlign.Start)
      }, (section: PrivacySection) => section.title)
    }.group().padding(18)
  }
  @Builder private certificateAction(item: DebugCertificate) {
    Button(this.deletingCertificate === item.id ? '删除中…' : '删除', { type: ButtonType.Normal })
      .fontSize(14).fontColor(item.canDelete ? this.palette().danger : this.palette().textTertiary)
      .backgroundColor(this.palette().surface).borderRadius(14)
      .enabled(item.canDelete && this.deletingCertificate !== item.id && !this.actions.includes('identity'))
      .clickEffect(Motion.press(this.quiet)).onClick(() => { this.deleteCertificate(item); })
  }
  @Builder private settingsPanel() {
    if (this.page() === '自动续签') {
      Column() { this.retentionSetting() }.group()
      this.note('启用后，新安装的应用会保留原包。已有应用可在管理中单独设置。')
    } else if (this.page() === '更新设置') {
      Column() { this.networkSetting() }.group()
      this.note('默认通过 Wi-Fi 或有线网络下载更新。')
    } else if (this.page() === '账号') {
      this.accountHeader()
      if (!this.accountLabel || this.reauth) {
        this.primary(this.reauth ? '重新登录' : '登录开发者账号', () => this.login())
      }
      if (this.accountLabel) { this.command('退出登录', () => this.logout(), true) }
    } else if (this.page() === '无线调试') {
      Column() {
        this.info('本机', () => this.connectionLabel())
        if (!this.manualPort && this.port) { this.line()
          this.info('已保存端口', this.port) }
      }.group()
      this.note(this.desktop ? '在开发者选项中开启本机调试，首次连接时按系统提示授权。' : '在开发者选项中开启无线调试，首次连接时按系统提示授权。')
      if (this.manualPort) {
        TextInput({ text: this.port, placeholder: '本机调试端口' }).type(InputType.Number).maxLength(5).height(48)
          .fontColor(this.palette().text).backgroundColor(this.palette().surface)
          .onChange((value: string) => { this.port = value; })
          .onFocus(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', true); })
          .onBlur(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); })
      }
      this.primary(() => this.connecting ? '正在连接本机' : this.linkPhase === 'connected' || this.manualPort ? '重新连接' : '连接本机', () => this.connect())
      if (this.manualPort) {
        this.command('自动查找端口', () => { this.manualPort = false; this.connect(); })
      }
    } else if (this.page() === '调试证书') {
      if (this.certificateMessage) {
        this.note(this.certificateMessage)
      } else {
        this.section('当前账号 · 共 ' + this.certificates.length + ' 张')
        Column() {
          ForEach(this.certificates, (item: DebugCertificate, index: number) => {
            if (index) { this.line() }
            Column() {
              if (this.desktop && this.layout.detail >= 580 * Math.max(1, this.fontScale)) {
                Row({ space: 16 }) {
                  Column({ space: 4 }) {
                    Text(item.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
                      .wordBreak(WordBreak.BREAK_ALL)
                    if (!item.canDelete) {
                      Text(item.deleteReason).fontSize(13).fontColor(this.palette().textSecondary)
                    }
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  Text(item.status).fontSize(14).fontColor(item.used ? this.palette().accent : this.palette().textSecondary)
                    .width('18%')
                  Text(item.deadline).fontSize(14).fontColor(this.palette().textBody).width('25%')
                  this.certificateAction(item)
                }.width('100%').padding(16)
              } else {
                Column({ space: 6 }) {
                  Row({ space: 12 }) {
                    Text(item.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
                      .layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
                    Text(item.status).fontSize(14).fontColor(item.used ? this.palette().accent : this.palette().textSecondary)
                  }.width('100%')
                  Text(item.deadline).fontSize(14).fontColor(this.palette().textSecondary)
                  Row({ space: 10 }) {
                    this.certificateAction(item)
                    if (!item.canDelete) {
                      Text(item.deleteReason).fontSize(12).fontColor(this.palette().textTertiary)
                        .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                  }.width('100%')
                }.alignItems(HorizontalAlign.Start).width('100%').padding(16)
              }
            }.width('100%').transition(Motion.row(index, this.certificateEntrance, this.quiet))
          }, (item: DebugCertificate) => item.id + ':' + item.status + ':' + item.name + ':' + item.deadline)
        }.group()
      }
      if (this.certificateMessage !== '正在读取调试证书') {
        this.command('刷新证书列表', () => { this.readCertificates(); })
      }
    } else if (this.page() === '导出加密签名身份' || this.page() === '导入加密签名身份') {
      IdentityForm({ importing: this.page() === '导入加密签名身份', dark: this.dark(), done: () => {
        if (this.page() === '导入加密签名身份') InstallerSetup.resume(this.context(), true);
        if (this.page().endsWith('加密签名身份')) this.back();
        this.reload();
      } })
    } else if (this.page() === 'WebDAV 设置') {
      IdentitySettings({ dark: this.dark(), openManagement: () => this.open('主设备管理'),
        done: () => { this.back(); this.reload(); } })
    } else if (this.page() === '主设备管理') {
      IdentitySettings({ dark: this.dark(), management: true })
    } else if (this.page() === '签名身份') {
      Column() {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(36).fontColor([this.palette().accent])
          Text('签名身份').fontSize(20).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
          Text(this.identityStatus.startsWith('证书有效至') ? '已就绪' : this.identityStatus)
            .fontColor(this.palette().brand).fontSize(15).textAlign(TextAlign.Center)
        }.width('100%').padding(20)
        this.line()
        this.info('当前设备', this.deviceRole)
        if (this.identityStatus.startsWith('证书有效至')) {
          this.line()
          this.info('证书有效期', () => this.identityStatus.slice(5).trim())
        }
      }.group()
      if (!this.accountLabel || this.reauth) {
        this.primary('登录开发者账号', () => this.login())
      } else {
        this.section('身份同步')
        Column() {
          this.info('同步状态', () => this.syncStatus)
          this.line()
          this.info('上次同步', () => this.lastSync())
          this.line()
          this.menu('立即同步', '', () => this.syncIdentity())
        }.group()
        this.section('备份与恢复')
        Column() {
          this.menu('导出加密签名身份', '', () => this.open('导出加密签名身份'))
          this.line()
          this.menu('导入签名身份', '', () => this.open('导入加密签名身份'))
          this.line()
          this.menu('WebDAV 设置', this.davLabel, () => this.open('WebDAV 设置'))
        }.group()
        this.section('管理')
        Column() {
          this.menu('主设备管理', '', () => this.open('主设备管理'))
          this.line()
          this.menu('调试证书', '', () => this.open('调试证书'))
        }.group()
        if (this.deviceRole === '尚未绑定' || this.deviceRole === '换证待核对') {
          this.command('重新检查', () => this.retrySetup())
        }
      }
    } else if (this.page() === '自身续签') {
      Column() {
        this.info('华为账号', this.accountLabel || '未登录')
        this.line()
        this.info('状态', this.selfStatus)
        if (isCertificateLimit(this.selfStatus)) {
          this.line()
          this.menu('查看证书', '', () => this.open('调试证书'))
        }
        if (this.page() === '自身续签' && this.records.some((r: InstallationRecord) => r.bundleName === SELF_BUNDLE)) {
          this.line()
          this.menu('安装器详情', '', () => this.open('应用详情', SELF_BUNDLE))
        }
      }.group()
      if (!this.accountLabel || this.reauth) {
        this.primary('登录开发者账号', () => this.login())
      } else {
        this.command('重新检查', () => this.retrySetup())
      }
    } else if (this.page() === '外观') {
      OptionStrip({ labels: ['跟随系统', '浅色', '深色'], active: this.mode, dark: this.dark(),
        select: (index: number) => this.appearance(index) })
    } else if (this.page() === '高级设置') {
      this.section('签名与原包')
      Column() {
        this.menu('导入原签名私钥', 'PEM', () => { this.importKey(); })
        this.line()
        this.menu('导入安装器原包', 'HAP', () => { this.importSelf(); })
      }.group()
      this.note('迁移签名身份时，请在生成本机密钥前导入原私钥。')
      this.section('本机存储')
      Column() {
        this.info('安装记录', String(this.records.length))
        this.line()
        this.info('已保留原包', String(this.records.filter((r: InstallationRecord) => !!r.originalPath).length))
      }.group()
    } else if (this.page() === '关于') { this.aboutPanel() }
    else if (this.page() === '隐私声明') { this.privacyPanel() }
  }
  private navigationColor(selected: boolean, icon: boolean = false): ResourceColor {
    if (!StoreMaterial.supported()) return this.dark() ? '#FFFFFF' : '#000000';
    return StoreMaterial.navigationColor(selected, icon);
  }
  private dockWidth(): number {
    return StoreLayout.navigationBarWidth(this.usableWidth(), this.viewportHeight);
  }
  private dockBottom(): number {
    return Math.max(StoreLayout.navigationBottomMargin, this.bottom);
  }
  private onTabChanged(index: number): void {
    if (this.tab === index) return;
    this.generation++;
    this.licenseTitle = ''; this.manualPort = false;
    AppStorage.setOrCreate<boolean>('deviceAddressEditing', false);
    this.stack = []; this.selected = '';
    this.mounted[index] = true;
    const direction = index > this.tab ? 1 : -1;
    this.tab = index; this.cover = 0;
    this.syncProgress();
    if (!this.quiet) {
      this.tabShift = direction;
      this.tabBounce++;
      this.getUIContext().animateTo(Motion.ease(Motion.tab, false), () => { this.tabShift = 0; });
      if (index === 3) {
        this.sectionReveal = 0;
        this.getUIContext().animateTo(Motion.ease(260, false, 48), () => { this.sectionReveal = 1; });
      }
    }
    this.reload();
  }
  private tabIcon(icon: Resource, index: number): SymbolGlyphModifier {
    const glyph = new SymbolGlyphModifier(icon);
    glyph.fontColor([this.navigationColor(true, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE);
    if (!this.quiet && this.tab === index && this.tabBounce > 0) {
      glyph.symbolEffect(new BounceSymbolEffect(), this.tabBounce);
    }
    return glyph;
  }
  @Builder
  private navigationItems() {
    TabContent() {}
      .tabBar(BottomTabBarStyle.of({
        normal: new SymbolGlyphModifier($r('sys.symbol.folder'))
          .fontColor([this.navigationColor(false, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE),
        selected: this.tabIcon($r('sys.symbol.folder_fill'), 0)
      }, '本地').iconStyle({ selectedColor: this.navigationColor(true, true), unselectedColor: this.navigationColor(false, true) })
        .id('bottom-tab-0').labelStyle({ selectedColor: this.navigationColor(true), unselectedColor: this.navigationColor(false) }))
    TabContent() {}
      .tabBar(BottomTabBarStyle.of({
        normal: new SymbolGlyphModifier($r('sys.symbol.square_stack_3d'))
          .fontColor([this.navigationColor(false, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE),
        selected: this.tabIcon($r('sys.symbol.square_stack_3d_fill'), 1)
      }, '管理').iconStyle({ selectedColor: this.navigationColor(true, true), unselectedColor: this.navigationColor(false, true) })
        .id('bottom-tab-1').labelStyle({ selectedColor: this.navigationColor(true), unselectedColor: this.navigationColor(false) }))
    TabContent() {}
      .tabBar(BottomTabBarStyle.of({
        normal: new SymbolGlyphModifier($r('sys.symbol.arrow_clockwise'))
          .fontColor([this.navigationColor(false, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE),
        selected: this.tabIcon($r('sys.symbol.arrow_clockwise'), 2)
      }, '自动更新').iconStyle({ selectedColor: this.navigationColor(true, true), unselectedColor: this.navigationColor(false, true) })
        .id('bottom-tab-2').labelStyle({ selectedColor: this.navigationColor(true), unselectedColor: this.navigationColor(false) }))
    TabContent() {}
      .tabBar(BottomTabBarStyle.of({
        normal: new SymbolGlyphModifier($r('sys.symbol.person'))
          .fontColor([this.navigationColor(false, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE),
        selected: this.tabIcon($r('sys.symbol.person_fill'), 3)
      }, '我的').iconStyle({ selectedColor: this.navigationColor(true, true), unselectedColor: this.navigationColor(false, true) })
        .id('bottom-tab-3').labelStyle({ selectedColor: this.navigationColor(true), unselectedColor: this.navigationColor(false) }))
  }

  @Builder
  private navigationTabs() {
    Stack() {
      if (deviceInfo.sdkApiVersion >= 26 && StoreMaterial.supported('adaptive')) {
        Tabs({ barPosition: BarPosition.End, index: this.tab }) {
          this.navigationItems()
        }.width('100%').height('100%').barHeight(StoreLayout.navigationHeight)
          .borderRadius(StoreLayout.navigationHeight / 2).clip(true)
          .barMode(BarMode.Fixed).vertical(false).scrollable(false).animationDuration(0).barOverlap(true)
          .barFloatingStyle({
            maskColor: '#00000000',
            barWidth: { smallBarWidth: this.dockWidth(), mediumBarWidth: this.dockWidth(),
              largeBarWidth: this.dockWidth() },
            barSideMargin: 0, barBottomMargin: 0,
            systemMaterial: StoreMaterial.dock('adaptive', this.dark())
          })
          .onChange((index: number) => this.onTabChanged(index))
      } else {
        StoreNavigationSurface({ darkMode: this.dark() }).width('100%').height('100%')
          .id('bottom-navigation-backdrop')
        HdsTabs({ barPosition: BarPosition.End, index: this.tab }) {
          this.navigationItems()
        }.width('100%').height('100%').barHeight(StoreLayout.navigationHeight)
          .borderRadius(StoreLayout.navigationHeight / 2).clip(true)
          .barMode(BarMode.Fixed).vertical(false).scrollable(false).animationDuration(0).barOverlap(true)
          .barFloatingStyle({
            gradientMask: { maskColor: '#00000000' },
            barWidth: { smallWidth: this.dockWidth(), mediumWidth: this.dockWidth(),
              largeWidth: this.dockWidth() },
            barSideMargin: 0, barBottomMargin: 0, barOpacity: 1,
            systemMaterialEffect: {
              materialType: MaterialPreferences.type('adaptive'),
              materialLevel: MaterialPreferences.level('adaptive')
            }
          })
          .onChange((index: number) => this.onTabChanged(index))
      }
    }.width(this.dockWidth()).height(StoreLayout.navigationHeight)
      .borderRadius(StoreLayout.navigationHeight / 2)
      .shadow({ radius: 12, color: this.dark() ? '#70000000' : '#38344769', offsetX: 0, offsetY: 4 })
      .position({ left: this.leftInset + (this.usableWidth() - this.dockWidth()) / 2, bottom: this.dockBottom() })
      .opacity(this.dockEntrance).translate({ y: 26 * (1 - this.dockEntrance) })
      .id('bottom-navigation-root')
  }
  @Builder private title(index: number) {
    Row({ space: 8 }) {
      Text(this.titles[index]).fontSize(this.desktop ? 28 : 30).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
        .layoutWeight(1).minFontSize(19).maxFontSize(this.desktop ? 28 : 30).maxLines(1)
      if (index === 2) {
        if (this.sources.length) {
          Button() {
            Row({ space: 5 }) {
              if (this.scanning && !this.quiet && this.tab === 2 && (!this.page() || this.pane())) {
                ScanGlyph({ dark: this.dark() })
              }
              Text(this.scanning ? '检查中' : '全部检查').fontSize(14).fontColor(this.palette().accent)
            }
          }.height(38).clickEffect(Motion.press(this.quiet))
            .padding({ left: 12, right: 12 }).backgroundColor(this.palette().accentSoft).fontColor(this.palette().accent)
            .enabled(!this.scanning).onClick(() => { this.scan(); })
        }
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.plus')).fontColor([this.palette().accent]).fontSize(21)
        }.width(42).height(42).clickEffect(Motion.press(this.quiet)).accessibilityText('添加订阅').backgroundColor(this.palette().surface)
          .onClick(() => this.open('添加订阅'))
      } else if (this.actions.includes('identity') && this.tab === index && (!this.page() || this.pane()) && !this.quiet) { LoadingProgress().width(24).height(24).color(this.palette().accent) }
    }.opacity(this.entrance).translate({ y: 12 * (1 - this.entrance) })
      .width('100%').padding({ top: this.top + 16, bottom: 20, left: 6, right: 4 })
  }
  private gap(): number { return this.desktop ? this.layout.inset : this.narrow() ? 8 : 16; }
  private clearance(): number { return this.rail() ? 24 : StoreLayout.navigationHeight + this.dockBottom() + 24; }
  private startX(): number { return this.desktop ? this.leftInset + this.layout.listX : this.leftInset + Math.max(0, (this.usableWidth() - (this.pane() ? 1190 : 680)) / 2); }
  private connectionColor(): string {
    const phase = this.linkPhase;
    if (phase === 'connected') return this.palette().success;
    return phase === 'waiting' || phase === 'restoring' ? this.palette().textTertiary : this.palette().star;
  }
  @Builder private connectionDot() {
    Stack() {
      Row().width(9).height(9).borderRadius(5).backgroundColor(this.connectionColor())
        .scale({ x: 1 + this.pulse * 1.25, y: 1 + this.pulse * 1.25 }).opacity(0.45 * (1 - this.pulse))
      Row().width(9).height(9).borderRadius(5).backgroundColor(this.connectionColor())
        .animation(Motion.ease(Motion.color, this.quiet))
    }.width(9).height(9)
  }
  @Builder private sidebar() {
    Column() {
      Scroll() {
        Stack({ alignContent: Alignment.TopStart }) {
          Row().height(48).width('100%').borderRadius(16).backgroundColor(this.palette().accentSoft)
            .translate({ y: this.tab * 56 }).animation(Motion.ease(240, this.quiet))
            .hitTestBehavior(HitTestMode.None)
          Column({ space: 8 }) {
            ForEach(this.titles, (title: string, index: number) => {
              Button({ type: ButtonType.Normal }) {
                Row({ space: 10 }) {
                  SymbolGlyph(this.icons[index]).fontSize(22)
                    .fontColor([this.tab === index ? this.palette().accent : this.palette().textSecondary])
                  if (this.layout.rail > 72) {
                    Text(title).fontSize(16).fontWeight(FontWeight.Medium).maxLines(1)
                      .fontColor(this.tab === index ? this.palette().accent : this.palette().text).layoutWeight(1)
                  }
                }.width('100%').justifyContent(FlexAlign.Center)
              }.height(48).width('100%').padding(this.layout.rail === 72 ? 0 : 12).borderRadius(16)
                .backgroundColor(Color.Transparent).clickEffect(Motion.press(this.quiet))
                .hoverEffect(HoverEffect.Highlight).accessibilityText(title).accessibilitySelected(this.tab === index)
                .onClick(() => this.onTabChanged(index))
            }, (title: string) => title)
          }.width('100%')
        }.width('100%')
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off)
      Divider().color(this.palette().border).margin({ bottom: 8 })
      Button({ type: ButtonType.Normal }) {
        Row({ space: 8 }) {
          this.connectionDot()
          if (this.layout.rail > 72) {
            Text(this.connectionLabel()).fontSize(13).fontColor(this.palette().textSecondary).maxLines(2).flexShrink(1)
          }
        }
      }.backgroundColor(Color.Transparent).width('100%').height(46).borderRadius(16).padding(4)
        .accessibilityText('本机调试，' + this.connectionLabel()).hoverEffect(HoverEffect.Highlight)
        .onClick(() => { this.onTabChanged(3); this.open('无线调试'); })
    }.width(this.layout.rail).height('100%').padding({ top: 18, bottom: 12, left: 10, right: 10 })
      .backgroundColor(this.palette().surface).borderWidth({ right: 1 }).borderColor(this.palette().border)
      .position({ left: this.leftInset, top: 0 })
  }
  @Styles private rootMotion() {
    .opacity((1 - this.cover) * (1 - 0.55 * Math.abs(this.tabShift)))
    .translate({ x: this.tabShift * (this.rail() ? 10 : 18) - this.cover * 12 })
    .scale({ x: 1 - this.cover * 0.016, y: 1 - this.cover * 0.016 })
    .hitTestBehavior(this.page() && !this.pane() ? HitTestMode.None : HitTestMode.Default)
    .accessibilityLevel(this.page() && !this.pane() ? 'no-hide-descendants' : 'auto')
    .enabled(!this.page() || this.pane())
  }
  @Builder private desktopPanel(index: number) {
    Column() {
      this.title(index)
      if (index === 1 && this.viewportHeight >= 340) {
        Column({ space: 10 }) { this.managementPanel() }.width('100%').padding({ bottom: 16 })
      }
      Scroll(this.scrolls[index]) {
        Column({ space: 16 }) {
          if (index === 0) { this.desktopImport() }
          else if (index === 1) {
            if (this.viewportHeight < 340) { this.managementPanel() }
            this.managementRows()
          } else if (index === 2) { this.updatesPanel() }
          else { this.minePanel() }
        }.width('100%').padding({ bottom: this.clearance() })
      }.width('100%').layoutWeight(1).scrollBar(BarState.Auto).align(Alignment.Top).edgeEffect(EdgeEffect.None)
        .opacity(this.entrance).translate({ y: 20 * (1 - this.entrance) })
    }.width(this.layout.list).height('100%').padding({ left: this.gap(), right: this.gap() })
      .borderWidth({ right: this.pane() ? 1 : 0 }).borderColor(this.palette().border)
      .position({ left: this.startX(), top: 0 })
      .rootMotion().visibility(this.tab === index ? Visibility.Visible : Visibility.Hidden)
  }
  @Builder private desktopPlaceholder() {
    Scroll() {
      Column({ space: 16 }) {
        if (this.tab === 0) {
          this.recentPanel()
          if (!this.records.length) { this.empty('暂无安装记录', $r('sys.symbol.folder')) }
        } else {
          SymbolGlyph(this.icons[this.tab]).fontSize(38).fontColor([this.palette().textSecondary])
            .width(80).height(80).backgroundColor(this.palette().surface).borderRadius(24)
          Text(this.tab === 3 ? '选择设置项查看详情' : this.tab === 2 ? '选择订阅查看详情' : '选择应用查看详情')
            .fontSize(16).fontColor(this.palette().textSecondary).textAlign(TextAlign.Center)
        }
      }.width('100%').padding({ left: this.gap(), right: this.gap(), top: 24, bottom: 24 })
    }.width(this.layout.detail).height('100%').align(this.tab === 0 ? Alignment.Top : Alignment.Center)
      .position({ left: this.leftInset + this.layout.detailX, top: 0 }).scrollBar(BarState.Auto)
      .opacity(this.entrance * (1 - 0.55 * Math.abs(this.tabShift))).translate({ y: 10 * Math.abs(this.tabShift) })
  }
  @Builder private rootPanel(index: number) {
    Scroll(this.scrolls[index]) {
      Column() {
        this.title(index)
        Column({ space: 12 }) {
          if (index === 0) { this.localPanel() }
          else if (index === 1) { this.managementPanel(); this.managementRows() }
          else if (index === 2) { this.updatesPanel() }
          else { this.minePanel() }
        }.opacity(this.entrance).translate({ y: 24 * (1 - this.entrance) })
          .width('100%').padding({ bottom: this.clearance() })
      }.width('100%').padding({ left: this.gap(), right: this.gap() })
    }.width(this.listWidth()).height('100%').scrollBar(BarState.Off).align(Alignment.Top)
      .linearGradientBlur(this.top > 0 ? 34 : 0, InstallerWindow.statusBlur(this.top, this.viewportHeight))
      .position({ left: this.startX(), top: 0 })
      .rootMotion().visibility(this.tab === index ? Visibility.Visible : Visibility.Hidden)
  }
  @Builder private childPanel(detail: boolean) {
    Column() {
      Row({ space: 12 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([this.palette().text])
        }.width(42).height(42).backgroundColor(this.palette().surface).accessibilityText('返回')
          .onClick(() => this.back())
        Text(detail ? '应用详情' : this.licenseTitle || this.pageTitle()).fontSize(22).fontWeight(FontWeight.Bold)
          .fontColor(this.palette().text).layoutWeight(1).minFontSize(16).maxFontSize(22).maxLines(1)
        if ((this.actions.includes('identity') || this.scanning) && !this.quiet && (this.page() === '应用详情') === detail) { LoadingProgress().width(24).height(24).color(this.palette().accent) }
      }.width('100%').padding({ top: this.top + (this.desktop ? 16 : 10), bottom: this.desktop ? 20 : 14, left: this.gap(), right: this.gap() })
      if (!detail && this.page() === '开放源代码许可') {
        LicenseReader({ title: $licenseTitle, dark: this.dark(), bottom: this.bottom })
          .width('100%').layoutWeight(1).padding({ left: this.gap(), right: this.gap() })
      } else {
        Scroll(detail ? this.detailScroll : this.subScroll) {
          Column({ space: this.desktop ? 16 : 12 }) {
            if (detail) { this.selectedPanel(false) }
            else if (this.page() === '安装与续签历史') { this.selectedPanel(true) }
            else if (this.page() === '添加订阅') { this.addPanel() }
            else { this.settingsPanel() }
          }.width('100%').padding({ left: this.gap(), right: this.gap(), bottom: this.pane() ? this.clearance() : this.bottom + 24 })
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(this.desktop ? BarState.Auto : BarState.Off)
      }
    }.width(this.desktop ? this.layout.detail : Math.min(680, this.usableWidth() - (this.pane() ? this.listWidth() : 0))).height('100%')
      .position({ left: this.desktop ? this.leftInset + this.layout.detailX : this.startX() + (this.pane() ? this.listWidth() : 0), top: 0 })
      .backgroundColor(this.palette().bg)
      .opacity(1 - 0.65 * Math.abs(this.panelShift))
      .translate({ x: this.pane() ? 0 : 26 * this.panelShift, y: this.pane() ? 10 * Math.abs(this.panelShift) : 0 })
      .transition(Motion.slide(this.pane(), this.quiet))
      .visibility((this.page() === '应用详情') === detail ? Visibility.Visible : Visibility.Hidden)
  }
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.rail()) { this.sidebar() }
      if (this.desktop) {
        this.desktopPanel(0)
        if (this.mounted[1]) { this.desktopPanel(1) }
        if (this.mounted[2]) { this.desktopPanel(2) }
        if (this.mounted[3]) { this.desktopPanel(3) }
      } else {
        this.rootPanel(0)
        if (this.mounted[1]) { this.rootPanel(1) }
        if (this.mounted[2]) { this.rootPanel(2) }
        if (this.mounted[3]) { this.rootPanel(3) }
      }
      if (this.desktop && this.pane() && !this.page()) {
        this.desktopPlaceholder()
      } else if (this.pane() && !this.page()) {
        Column() {
          this.empty('选择应用查看详情', $r('sys.symbol.square_stack_3d'))
        }.width(Math.min(this.usableWidth() - this.listWidth(), 680)).height('100%').justifyContent(FlexAlign.Center)
          .position({ left: this.startX() + this.listWidth(), top: 0 })
      }
      if (this.selected) { this.childPanel(true) }
      if (this.page() && this.page() !== '应用详情') { this.childPanel(false) }
      if (!this.rail() && (!this.page() || this.pane())) { this.navigationTabs() }
    }.width('100%').height('100%').backgroundColor(this.palette().bg)
      .expandSafeArea(DeviceEnvironment.desktop() ? [] : [SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .ignoreLayoutSafeArea(DeviceEnvironment.desktop() ? [] : [LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM, LayoutSafeAreaEdge.START, LayoutSafeAreaEdge.END])
      .onKeyEvent((event: KeyEvent) => {
        if (this.desktop && event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE && this.page()) {
          event.stopPropagation();
          this.back();
        }
      })
      .onAreaChange((_old: Area, area: Area) => {
        this.viewportWidth = Number(area.width); this.viewportHeight = Number(area.height);
        if (this.visible) this.bars();
      })
  }
}
