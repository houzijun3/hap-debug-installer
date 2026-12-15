import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { picker, fileIo } from '@kit.CoreFileKit';
import { InstallationHistory, InstallationRecord, InstallationEvent } from '../installer/InstallationHistory';
import { RenewalService } from '../installer/RenewalService';
import { SelfRenewal } from '../installer/SelfRenewal';
import { HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { LocalImport } from '../jobs/LocalImport';
import { JobScheduler } from '../jobs/JobScheduler';
import { InstallRequests } from '../installer/InstallRequests';
import { AccountService } from '../data/AccountService';
import { InstallerSetup } from '../installer/InstallerSetup';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { LocalBundles } from '../jobs/LocalBundles';
import { image } from '@kit.ImageKit';
import { window, SymbolGlyphModifier, LengthMetrics } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { HdsTabs } from '@kit.UIDesignKit';
import { StoreLayout, StoreMaterial, MaterialPreferences, StoreNavigationSurface } from '../theme/InstallerDock';
import { InstallerWindow } from '../theme/InstallerWindow';
import { Palette } from '../theme/Palette';
import { preferences } from '@kit.ArkData';

@Component
struct HistoryIcon {
  bundleName: string = '';
  abilityName: string = '';
  @State private pixels: image.PixelMap | undefined = undefined;
  private active: boolean = false;
  aboutToAppear(): void {
    this.active = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    LocalBundles.liveInstalledState(this.bundleName).then(() => LocalBundles.installedIcon(context, this.bundleName, this.abilityName || 'EntryAbility'))
      .then((pixels?: image.PixelMap) => {
        if (this.active) this.pixels = pixels;
        else pixels?.release();
      }).catch(() => {});
  }
  aboutToDisappear(): void { this.active = false; this.pixels?.release(); this.pixels = undefined; }
  build() {
    if (this.pixels || this.bundleName === SelfRenewal.BUNDLE) {
      Image(this.pixels ?? $r('app.media.app_icon')).width(46).height(46).borderRadius(12)
    } else {
      SymbolGlyph($r('sys.symbol.square_stack_3d_fill')).fontSize(28).fontColor(['#6788C6']).width(46).height(46)
    }
  }
}

@Component
struct OptionStrip {
  labels: string[] = [];
  @Prop active: number = 0;
  @Prop dark: boolean = false;
  select: (index: number) => void = () => {};
  build() {
    Row({ space: 4 }) {
      ForEach(this.labels, (label: string, index: number) => {
        Button(label).labelStyle({ minFontSize: 10, maxFontSize: 14, maxLines: 1 })
          .layoutWeight(1).height(36).padding(0).fontSize(14)
          .backgroundColor(this.active === index ? Palette.forMode(this.dark).accentSoft : Color.Transparent)
          .fontColor(this.active === index ? Palette.forMode(this.dark).accent : Palette.forMode(this.dark).textSecondary)
          .animation({ duration: 150, curve: Curve.EaseOut })
          .accessibilitySelected(this.active === index).onClick(() => this.select(index))
      }, (label: string) => label)
    }.width('100%').padding(4).backgroundColor(Palette.forMode(this.dark).surface).borderRadius(22)
  }
}

@Entry
@Component
struct Index {
  @State @Watch('resetScroll') private tab: number = 0;
  @State private filter: number = 0;
  @State private expanded: string = '';
  @State private retainAndRenew: boolean = false;
  @State private advanced: boolean = false;
  @State private records: InstallationRecord[] = [];
  @State private accountLabel: string = '';
  @State private avatar: string = '';
  @State private port: string = '';
  @State private linked: boolean = false;
  @State private notice: string = '';
  @State private busy: boolean = false;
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
  @StorageProp('accountRevision') @Watch('readAccount') private accountRevision: number = 0;
  @StorageProp('accountReauthRequired') private reauth: boolean = false;
  @StorageProp('identityStatus') private identityStatus: string = '等待登录';
  @StorageProp('selfStatus') private selfStatus: string = '等待登录';
  @StorageProp('installationHistoryRevision') @Watch('historyChanged') private historyRevision: number = 0;
  @StorageProp('wirelessLinkRevision') @Watch('connectionChanged') private connectionRevision: number = 0;
  private frame: InstallerWindow = new InstallerWindow();
  private scroller: Scroller = new Scroller();
  private visible: boolean = false;
  private accountRead: number = 0;
  private historyRead: number = 0;
  private context(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  private palette(): Palette { return Palette.forMode(this.dark()); }
  private dark(): boolean { return this.mode === 2 || (this.mode === 0 && this.systemDark); }
  private resetScroll(): void { this.scroller.scrollEdge(Edge.Top); }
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
  }
  private appearance(value?: number): void {
    const store = preferences.getPreferencesSync(this.context(), { name: 'installer-display' });
    this.mode = value ?? Number(store.getSync('appearance', 0));
    AppStorage.setOrCreate<number>('installerAppearance', this.mode);
    if (value !== undefined) {
      store.putSync('appearance', value);
      store.flush().catch(() => { this.notice = '外观偏好未保存'; });
    }
    this.bars();
  }
  @State private entrance: number = 1;
  @State private dockEntrance: number = 1;
  onPageShow(): void {
    if (AppStorage.get<boolean>('guideReveal')) {
      AppStorage.setOrCreate<boolean>('guideReveal', false);
      this.entrance = 0; this.dockEntrance = 0;
      this.getUIContext().animateTo({ duration: 390, curve: Curve.EaseOut }, () => { this.entrance = 1; });
      this.getUIContext().animateTo({ delay: 180, duration: 360, curve: Curve.EaseOut }, () => { this.dockEntrance = 1; });
    }
    this.visible = true;
    this.frame.watch(this.getUIContext(), () => this.bars());
    try { this.appearance(); this.retainAndRenew = InstallationHistory.defaultRetention(this.context()); } catch (_) { this.notice = '暂时无法读取外观偏好'; }
    this.reload();
  }
  onPageHide(): void { this.frame.stop(); this.visible = false; AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); }
  aboutToDisappear(): void { this.onPageHide(); }
  private historyChanged(): void {
    if (!this.visible) return;
    const revision = ++this.historyRead;
    InstallationHistory.list(this.context()).then((records: InstallationRecord[]) => {
      if (this.visible && this.historyRead === revision) this.records = records.sort((a, b) => b.installedAt - a.installedAt);
    }).catch(() => { if (this.historyRead === revision) this.notice = '暂时无法读取安装历史'; });
  }
  private async readAccount(): Promise<void> {
    const revision = ++this.accountRead;
    try {
      const account = await AccountService.current(this.context());
      if (this.visible && this.accountRead === revision) {
        this.accountLabel = account?.label || '';
        this.avatar = account?.avatarUrl || '';
      }
    } catch (_) { if (this.accountRead === revision) this.notice = '暂时无法读取账号'; }
  }
  private connectionChanged(): void {
    const restored = !this.linked && HdcDeviceBridge.deviceLinked();
    this.linked = HdcDeviceBridge.deviceLinked();
    if (restored && this.visible && !this.busy) InstallerSetup.resume(this.context());
  }
  private reload(): void {
    if (!this.visible) return;
    this.readAccount(); this.historyChanged(); this.connectionChanged();
    new HdcDeviceBridge(this.context()).savedPort().then((port: number) => {
      if (this.visible && !this.port && port) this.port = String(port);
    }).catch(() => {});
  }
  private async action(work: () => Promise<void>): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.notice = '';
    try { await work(); } catch (error) {
      const message = String(error).replace(/^Error: /, '');
      if (message !== '未选择安装文件') this.notice = message;
    } finally { this.busy = false; this.reload(); }
  }
  private async choose(): Promise<void> {
    await this.action(async () => {
      const context = this.context();
      RenewalService.hold('file-picker');
      try {
        const preview = await LocalImport.pickPreview(context).catch((error: Error) => {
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
    this.action(async () => {
      if (InstallRequests.pending() || JobScheduler.runningJobIds().length) throw new Error('请先完成当前安装任务');
      const account = await InstallerSetup.login(this.context());
      this.accountRead++; this.accountLabel = account.label; this.avatar = account.avatarUrl;
      InstallerSetup.resume(this.context());
    });
  }
  private logout(): void {
    this.action(async () => {
      const answer = await this.getUIContext().getPromptAction().showDialog({ title: '退出开发者账号？',
        message: '自动续签将暂停。本机的签名材料、安装记录和保留的原包都会保留。',
        buttons: [{ text: '取消', color: this.palette().textSecondary }, { text: '退出登录', color: this.palette().danger }] });
      if (answer.index !== 1) return;
      await InstallerSetup.logout(this.context());
      this.accountRead++; this.accountLabel = ''; this.avatar = '';
    });
  }
  private async importKey(): Promise<void> {
    await this.action(async () => {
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
          this.notice = '已导入原签名私钥';
        } finally { fileIo.closeSync(file); }
      } finally { RenewalService.release('key-import'); }
      InstallerSetup.reset(); InstallerSetup.resume(this.context());
    });
  }
  private connect(): void {
    this.action(async () => {
      AppStorage.setOrCreate<boolean>('deviceAddressEditing', false);
      await InstallerSetup.connect(this.context(), this.port.trim());
      InstallerSetup.resume(this.context());
    });
  }
  private async importSelf(): Promise<void> {
    await this.action(async () => {
      const context = this.context();
      RenewalService.hold('import-self');
      try {
        await RenewalService.waitForCurrent();
        await InstallerSetup.waitForPreparation();
        const preview = await LocalImport.pickPreview(context);
        try {
          const row = await SelfRenewal.prepare(context, preview.cachePath);
          this.notice = row.lastError || '自身原包已核对';
          AppStorage.setOrCreate<string>('selfStatus', this.notice);
        } finally { LocalImport.discardPreview(context, preview); }
      } finally { RenewalService.release('import-self'); }
    });
  }
  private async renew(bundle: string): Promise<void> {
    await this.action(async () => {
      if (RenewalService.busy()) throw new Error('已有续签任务，请稍候');
      await InstallerSetup.waitForPreparation();
      await RenewalService.run(this.context(), bundle);
      const row = (await InstallationHistory.list(this.context())).find((item: InstallationRecord) => item.bundleName === bundle);
      if (!row) throw new Error('请先安装并保留原包');
      if (row.pendingJobId && !row.lastError) throw new Error('续签尚未完成，等待下次核对');
      this.notice = row.lastError || '续签结果已核对';
      if (bundle === SelfRenewal.BUNDLE) AppStorage.setOrCreate<string>('selfStatus', row.lastError || (row.autoRenew ? '自身续签已就绪' : '自动续签已关闭'));
    });
  }
  private async toggle(row: InstallationRecord, enabled: boolean): Promise<void> {
    await this.action(async () => {
      if (RenewalService.busy()) throw new Error('请等待当前续签结束');
      if (enabled && !await InstallationHistory.validOriginal(this.context(), row)) throw new Error('请先安装并保留原始安装包');
      await InstallationHistory.setAutoRenew(this.context(), row, enabled);
      if (row.bundleName === SelfRenewal.BUNDLE) {
        AppStorage.setOrCreate<string>('selfStatus', enabled ? row.lastError || '自身续签已就绪' : '自动续签已关闭');
      }
    });
  }
  private async removeOriginal(row: InstallationRecord): Promise<void> {
    await this.action(async () => {
      if (RenewalService.busy()) throw new Error('请等待当前续签结束');
      const result = await this.getUIContext().getPromptAction().showDialog({ title: '删除保留的安装包',
        message: '安装历史和已安装应用会保留，自动续签将关闭。',
        buttons: [{ text: '取消', color: '#777777' }, { text: '删除原包', color: '#C42B32' }] });
      if (result.index === 1) await InstallationHistory.forgetOriginal(this.context(), row.bundleName);
    });
  }
  private removeRecord(row: InstallationRecord): void {
    this.action(async () => {
      const context = this.context();
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '删除这条安装记录？',
        message: '删除“' + row.name + '”的历史和保留的安装包，停止自动续签。已安装应用及其数据会保留。',
        buttons: [{ text: '取消', color: this.palette().textSecondary }, { text: '删除', color: this.palette().danger }] });
      if (result.index !== 1) return;
      RenewalService.hold('remove-record');
      try {
        await InstallerSetup.waitForPreparation();
        await RenewalService.waitForCurrent();
        if (InstallRequests.pending() || JobScheduler.runningJobIds().length) throw new Error('请先完成当前安装');
        await InstallationHistory.remove(context, row, true);
        this.expanded = '';
        if (row.bundleName === SelfRenewal.BUNDLE) {
          AppStorage.setOrCreate<string>('selfStatus', '已移除，可在高级设置导入原包恢复');
        }
      } finally { RenewalService.release('remove-record'); }
    });
  }
  private openProject(): void {
    this.context().startAbility({ action: 'ohos.want.action.viewData', uri: 'https://github.com/houzijun3/hap-debug-installer' })
      .catch((error: Error) => { this.notice = String(error); });
  }
  private remaining(row: InstallationRecord): string {
    if (!row.expiresAt) return '到期时间待核实';
    const days = Math.ceil((row.expiresAt - Date.now() / 1000) / 86400);
    return days > 0 ? '剩余 ' + days + ' 天' : '授权已到期';
  }
  private filtered(): InstallationRecord[] {
    return this.records.filter((row: InstallationRecord) => this.filter === 0 ||
      (this.filter === 1 ? !!row.originalPath : row.autoRenew));
  }
  @Builder private heading(label: string) {
    Text(label).fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.palette().text).width('100%')
  }
  @Builder private note(label: string) {
    Text(label).fontSize(13).lineHeight('20fp').fontColor(this.palette().textSecondary).width('100%')
  }
  @Builder private command(label: string, handler: () => void) {
    Button(label).labelStyle({ maxLines: 1, minFontSize: 11, maxFontSize: 14 }).height(40).fontSize(14).fontColor(this.palette().accent).backgroundColor(this.palette().accentSoft)
      .borderRadius(20).enabled(!this.busy).onClick(handler)
  }
  @Builder private expiry(row: InstallationRecord) {
    Text(this.remaining(row)).fontSize(12).fontColor(!row.expiresAt ? this.palette().textSecondary :
          row.expiresAt <= Date.now() / 1000 + 604800 ? this.palette().danger : this.palette().success).constraintSize({ maxWidth: this.narrow() ? '100%' : '38%' })
  }
  @Builder private item(row: InstallationRecord) {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        HistoryIcon({ bundleName: row.bundleName, abilityName: row.mainAbility })
        Column({ space: 5 }) {
          Text(row.name || row.bundleName).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text((row.versionName || String(row.versionCode)) + '  ·  ' + (row.pendingJobId ? '待核对' :
            row.autoRenew ? (row.lastError ? '续签待处理' : '自动续签') : row.originalPath ? '已保留' : '仅记录'))
            .fontSize(12).fontColor(this.palette().textSecondary)
          if (this.narrow()) { this.expiry(row) }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (!this.narrow()) { this.expiry(row) }
      }.width('100%').onClick(() => {
        if (this.tab === 0) { this.filter = 0; this.tab = 1; }
        this.expanded = this.expanded === row.bundleName ? '' : row.bundleName;
      })
      if (this.tab === 1 && this.expanded === row.bundleName) {
        Divider().color(this.palette().border)
        this.note(row.bundleName)
        if (row.expiresAt) { this.note('授权到期日  ' + new Date(row.expiresAt * 1000).toLocaleDateString()) }
        if (row.lastError) { Text(row.lastError).fontSize(13).fontColor(this.palette().danger).width('100%') }
        if (row.originalPath) {
          Row() {
            Text('到期前 7 天自动续签').fontSize(15).fontColor(this.palette().text).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: row.autoRenew }).selectedColor(this.palette().accent)
              .enabled(!this.busy && !row.pendingJobId).onChange((enabled: boolean) => { this.toggle(row, enabled); })
          }.width('100%')
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(8) } }) {
            this.command('立即续签', () => { this.renew(row.bundleName); })
            if (row.bundleName !== SelfRenewal.BUNDLE && !row.pendingJobId) {
              this.command('删除原包', () => { this.removeOriginal(row); })
            }
          }.width('100%')
        } else { this.note('可在“我的”开启默认保存安装包并自动续签，下次安装时生效。') }
        ForEach(row.events.slice().reverse(), (event: InstallationEvent) => {
          this.note((event.renewal ? '续签  ' : '安装  ') + event.versionName + '  ·  ' + new Date(event.at).toLocaleString())
        }, (event: InstallationEvent) => String(event.at))
        Button(row.originalPath ? '删除记录和安装包' : '删除记录').width('100%').height(40).fontSize(14)
          .backgroundColor(Color.Transparent).fontColor(this.palette().danger).enabled(!this.busy)
          .onClick(() => this.removeRecord(row))
      }
    }.width('100%').padding(16).borderRadius(20).backgroundColor(this.palette().surface)
  }
  @Builder private localPanel() {
    Column({ space: 14 }) {
      SymbolGlyph($r('sys.symbol.folder_fill')).fontSize(54).fontColor([this.palette().accent]).margin({ top: 10 })
      Text('安装本地应用').fontSize(21).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
      Text('支持 HAP 和 APP 格式').fontSize(14).fontColor(this.palette().textSecondary)
      Button('选择安装包').width('100%').height(46).fontSize(16).fontColor(this.palette().onAccent)
        .backgroundColor(this.palette().accent).enabled(!this.busy).margin({ top: 10 }).onClick(() => { this.choose(); })
    }.padding(22).width('100%').borderRadius(24).backgroundColor(this.palette().surface)
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.person_fill')).fontSize(18).fontColor([this.palette().accent])
      Text(this.reauth ? '请重新登录' : this.accountLabel || '尚未登录').fontColor(this.palette().textBody)
        .fontSize(14).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.linked ? '本机已连接' : '本机未连接').fontSize(13).fontColor(this.linked ? this.palette().success : this.palette().textSecondary)
    }.width('100%').padding(16).borderRadius(18).backgroundColor(this.palette().surface).onClick(() => { this.tab = 2; })
    Row() {
      Text('最近安装').fontSize(18).fontWeight(FontWeight.Medium).layoutWeight(1).fontColor(this.palette().text)
      Text('全部记录').fontSize(14).fontColor(this.palette().accent).onClick(() => { this.filter = 0; this.tab = 1; })
    }.width('100%').padding({ top: 12, left: 4, right: 4 })
    if (!this.records.length) {
      this.note('安装完成后，记录会显示在这里。也可以在文件管理中打开 HAP。')
    } else {
      ForEach(this.records.slice(0, 3), (row: InstallationRecord) => { this.item(row) },
        (row: InstallationRecord) => row.bundleName + ':' + this.historyRevision)
    }
  }
  @Builder private managementPanel() {
    OptionStrip({ labels: ['全部', '已保留', '自动续签'], active: this.filter, dark: this.dark(),
      select: (index: number) => { this.filter = index; } })
    if (!this.filtered().length) {
      Column({ space: 14 }) {
        SymbolGlyph($r('sys.symbol.square_stack_3d')).fontSize(44).fontColor([this.palette().textTertiary])
        Text(this.filter === 0 ? '暂无安装记录' : '暂无符合条件的应用').fontSize(16).fontColor(this.palette().textBody)
        this.command('选择安装包', () => { this.choose(); })
      }.width('100%').padding(32).borderRadius(22).backgroundColor(this.palette().surface)
    } else {
      ForEach(this.filtered(), (row: InstallationRecord) => { this.item(row) },
        (row: InstallationRecord) => row.bundleName + ':' + this.historyRevision)
    }
    this.note('打开应用或退出安装页时，会检查未来 7 天内到期的授权。请在到期前连接本机，安装器自身最后续签。')
  }
  @Builder private minePanel() {
    Column({ space: 16 }) {
      Row({ space: 14 }) {
        if (this.avatar.startsWith('https://')) {
          Image(this.avatar).alt($r('app.media.app_icon')).width(52).height(52).borderRadius(26)
        } else {
          SymbolGlyph($r('sys.symbol.person_fill')).fontSize(28).fontColor([this.palette().accent])
            .width(52).height(52).backgroundColor(this.palette().accentSoft).borderRadius(26)
        }
        Column({ space: 6 }) {
          Text(this.accountLabel || '未登录').fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          this.note(this.reauth ? '授权已过期，请重新登录' : '华为开发者账号')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')
      if (!this.accountLabel || this.reauth) {
        Button(this.accountLabel ? '重新登录' : '登录开发者账号').width('100%').height(44).fontSize(16)
          .backgroundColor(this.palette().accent).fontColor(this.palette().onAccent).enabled(!this.busy).onClick(() => this.login())
      }
      if (this.accountLabel) {
        Divider().color(this.palette().border)
        this.note('签名身份  ·  ' + this.identityStatus)
        this.note('自身续签  ·  ' + this.selfStatus)
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(8) } }) {
          this.command('重新检查', () => { this.action(async () => { InstallerSetup.reset(); await InstallerSetup.resume(this.context()); }); })
          this.command('退出登录', () => { this.logout(); })
        }.width('100%')
      }
    }.width('100%').padding(18).borderRadius(22).backgroundColor(this.palette().surface)
    Column({ space: 14 }) {
      this.heading(this.linked ? '无线调试 · 本机已连接' : '无线调试 · 未连接')
      this.note('在本机开发者选项中开启无线调试。首次连接请按系统提示授权，之后自动恢复。')
      Flex({ direction: this.narrow() ? FlexDirection.Column : FlexDirection.Row, space: { main: LengthMetrics.vp(10) } }) {
        TextInput({ text: this.port, placeholder: '本机端口' }).type(InputType.Number).maxLength(5).height(42)
          .fontColor(this.palette().text).backgroundColor(this.palette().fill).width(this.narrow() ? '100%' : '52%')
          .onChange((value: string) => { this.port = value; })
          .onFocus(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', true); })
          .onBlur(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); })
        this.command(this.linked ? '重新连接' : '连接本机', () => { this.connect(); })
      }.width('100%')
    }.padding(18).width('100%').borderRadius(22).backgroundColor(this.palette().surface)
    Row({ space: 10 }) {
      Text('是否默认保存安装包并自动续签').fontSize(16).fontColor(this.palette().text).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.retainAndRenew }).selectedColor(this.palette().accent)
        .enabled(!this.busy).onChange((enabled: boolean) => {
          this.action(async () => {
            await InstallationHistory.setDefaultRetention(this.context(), enabled);
            this.retainAndRenew = enabled;
          });
        })
    }.padding(18).width('100%').borderRadius(22).backgroundColor(this.palette().surface)
    this.heading('外观')
    OptionStrip({ labels: ['跟随系统', '浅色', '深色'], active: this.mode, dark: this.dark(),
      select: (index: number) => this.appearance(index) })
    Column({ space: 14 }) {
      Row() {
        Text('高级设置').fontSize(16).fontColor(this.palette().text).layoutWeight(1)
        Text(this.advanced ? '收起' : '展开').fontSize(14).fontColor(this.palette().accent)
      }.width('100%').onClick(() => { this.advanced = !this.advanced; })
      if (this.advanced) {
        this.note('用于迁移原有签名身份或补充当前版本的原包。签名不兼容时会保留已安装应用。')
        this.command('导入原签名私钥', () => { this.importKey(); })
        this.command('导入安装器原包', () => { this.importSelf(); })
        this.note('已记录 ' + this.records.length + ' 个应用  ·  保留 ' + this.records.filter((row: InstallationRecord) => !!row.originalPath).length + ' 个原包')
      }
    }.width('100%').padding(18).alignItems(HorizontalAlign.Start).borderRadius(22).backgroundColor(this.palette().surface)
    Column({ space: 12 }) {
      this.heading('HAP调测安装器  ' + LocalBundles.selfVersionName())
      this.note('基于 QSStore（MIT）改造，感谢 tonghongxiang 与上游贡献者。签名由 hapsigner-rs 提供，设备连接基于 Muka Rust HDC，归档使用 libarchive。')
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(8) } }) {
        this.command('重新体验引导', () => {
          this.action(async () => {
            await this.getUIContext().getRouter().pushUrl({ url: 'pages/Welcome', params: { replay: true } });
          });
        })
        this.command('项目源码与反馈', () => { this.openProject(); })
      }.width('100%')
    }.width('100%').padding(18).alignItems(HorizontalAlign.Start).borderRadius(22).backgroundColor(this.palette().surface)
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
    this.notice = ''; this.tab = index; this.expanded = ''; this.reload();
  }
  @Builder
  private navigationItems() {
    TabContent() {}
      .tabBar(BottomTabBarStyle.of({
        normal: new SymbolGlyphModifier($r('sys.symbol.folder'))
          .fontColor([this.navigationColor(false, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE),
        selected: new SymbolGlyphModifier($r('sys.symbol.folder_fill'))
          .fontColor([this.navigationColor(true, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE)
      }, '本地').iconStyle({ selectedColor: this.navigationColor(true, true), unselectedColor: this.navigationColor(false, true) })
        .id('bottom-tab-0').labelStyle({ selectedColor: this.navigationColor(true), unselectedColor: this.navigationColor(false) }))
    TabContent() {}
      .tabBar(BottomTabBarStyle.of({
        normal: new SymbolGlyphModifier($r('sys.symbol.square_stack_3d'))
          .fontColor([this.navigationColor(false, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE),
        selected: new SymbolGlyphModifier($r('sys.symbol.square_stack_3d_fill'))
          .fontColor([this.navigationColor(true, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE)
      }, '管理').iconStyle({ selectedColor: this.navigationColor(true, true), unselectedColor: this.navigationColor(false, true) })
        .id('bottom-tab-1').labelStyle({ selectedColor: this.navigationColor(true), unselectedColor: this.navigationColor(false) }))
    TabContent() {}
      .tabBar(BottomTabBarStyle.of({
        normal: new SymbolGlyphModifier($r('sys.symbol.person'))
          .fontColor([this.navigationColor(false, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE),
        selected: new SymbolGlyphModifier($r('sys.symbol.person_fill'))
          .fontColor([this.navigationColor(true, true)]).fontSize(24).renderingStrategy(SymbolRenderingStrategy.SINGLE)
      }, '我的').iconStyle({ selectedColor: this.navigationColor(true, true), unselectedColor: this.navigationColor(false, true) })
        .id('bottom-tab-2').labelStyle({ selectedColor: this.navigationColor(true), unselectedColor: this.navigationColor(false) }))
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
      .opacity(this.dockEntrance).translate({ y: 64 * (1 - this.dockEntrance) })
      .id('bottom-navigation-root')
  }
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Scroll(this.scroller) {
        Column() {
          Row() {
            Text(this.tab === 0 ? '本地' : this.tab === 1 ? '管理' : '我的').fontSize(22).fontWeight(FontWeight.Bold)
              .fontColor(this.palette().text).layoutWeight(1)
            if (this.busy) { LoadingProgress().width(24).height(24).color(this.palette().accent) }
          }.opacity(this.entrance).translate({ y: 18 * (1 - this.entrance) })
            .width('100%').padding({ top: this.top + 10, bottom: 16, left: 8, right: 8 })
          if (this.notice) {
            Text(this.notice).fontSize(14).fontColor(this.palette().textBody).width('100%')
              .padding(12).backgroundColor(this.palette().accentSoft).borderRadius(16).margin({ bottom: 10 })
              .onClick(() => { this.notice = ''; })
          }
          Column({ space: 14 }) {
            if (this.tab === 0) { this.localPanel() }
            else if (this.tab === 1) { this.managementPanel() }
            else { this.minePanel() }
          }.opacity(this.entrance).translate({ y: 48 * (1 - this.entrance) })
            .width('100%').padding({ bottom: StoreLayout.navigationHeight + this.dockBottom() + 16 })
        }.width('100%').padding({ left: this.narrow() ? 8 : 16, right: this.narrow() ? 8 : 16 })
      }.width(Math.min(680, this.usableWidth())).height('100%').scrollBar(BarState.Off).align(Alignment.Top)
        .linearGradientBlur(this.top > 0 ? 34 : 0, InstallerWindow.statusBlur(this.top, this.viewportHeight))
        .position({ left: this.leftInset + Math.max(0, (this.usableWidth() - 680) / 2), top: 0 })
      this.navigationTabs()
    }.width('100%').height('100%').backgroundColor(this.palette().bg)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM, LayoutSafeAreaEdge.START, LayoutSafeAreaEdge.END])
      .onAreaChange((_old: Area, area: Area) => {
        this.viewportWidth = Number(area.width); this.viewportHeight = Number(area.height);
        if (this.visible) this.bars();
      })
  }
}
