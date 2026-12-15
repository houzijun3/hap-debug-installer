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
import { window } from '@kit.ArkUI';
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

@Entry
@Component
struct Index {
  @State @Watch('resetScroll') private tab: number = 0;
  @State private filter: number = 0;
  @State private expanded: string = '';
  @State private advanced: boolean = false;
  @State private records: InstallationRecord[] = [];
  @State private accountLabel: string = '';
  @State private avatar: string = '';
  @State private port: string = '';
  @State private linked: boolean = false;
  @State private notice: string = '';
  @State private busy: boolean = false;
  @State private mode: number = 0;
  @State private top: number = 32;
  @State private bottom: number = 20;
  @State private side: number = 16;
  @StorageProp('installerSystemDark') @Watch('bars') private systemDark: boolean = false;
  @StorageProp('accountRevision') @Watch('readAccount') private accountRevision: number = 0;
  @StorageProp('accountReauthRequired') private reauth: boolean = false;
  @StorageProp('identityStatus') private identityStatus: string = '等待登录';
  @StorageProp('selfStatus') private selfStatus: string = '等待登录';
  @StorageProp('installationHistoryRevision') @Watch('historyChanged') private historyRevision: number = 0;
  @StorageProp('wirelessLinkRevision') @Watch('connectionChanged') private connectionRevision: number = 0;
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
    const ink = this.dark() ? '#FFFFFF' : '#171F31';
    win.setWindowSystemBarProperties({ statusBarColor: '#00000000', statusBarContentColor: ink,
      navigationBarColor: '#00000000', navigationBarContentColor: ink }).catch(() => {});
    const system = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    this.top = this.getUIContext().px2vp(system.topRect.height);
    this.bottom = this.getUIContext().px2vp(Math.max(system.bottomRect.height, nav.bottomRect.height));
    this.side = Math.max(16, this.getUIContext().px2vp(Math.max(system.leftRect.width, system.rightRect.width)));
  }
  private appearance(value?: number): void {
    const store = preferences.getPreferencesSync(this.context(), { name: 'installer-display' });
    this.mode = value ?? Number(store.getSync('appearance', 0));
    if (value !== undefined) {
      store.putSync('appearance', value);
      store.flush().catch(() => { this.notice = '外观偏好未保存'; });
    }
    this.bars();
  }
  onPageShow(): void {
    this.visible = true;
    try { this.appearance(); } catch (_) { this.notice = '暂时无法读取外观偏好'; }
    this.reload();
  }
  onPageHide(): void { this.visible = false; AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); }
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
    Text(label).fontSize(13).lineHeight(20).fontColor(this.palette().textSecondary).width('100%')
  }
  @Builder private command(label: string, handler: () => void) {
    Button(label).height(40).fontSize(14).fontColor(this.palette().accent).backgroundColor(this.palette().accentSoft)
      .borderRadius(20).enabled(!this.busy).onClick(handler)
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
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text(this.remaining(row)).fontSize(12).fontColor(!row.expiresAt ? this.palette().textSecondary :
          row.expiresAt <= Date.now() / 1000 + 604800 ? this.palette().danger : this.palette().success)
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
          Row({ space: 10 }) {
            this.command('立即续签', () => { this.renew(row.bundleName); })
            if (row.bundleName !== SelfRenewal.BUNDLE && !row.pendingJobId) {
              this.command('删除原包', () => { this.removeOriginal(row); })
            }
          }.width('100%')
        } else { this.note('下次安装完成时选择保留安装包，即可开启自动续签。') }
        ForEach(row.events.slice().reverse(), (event: InstallationEvent) => {
          this.note((event.renewal ? '续签  ' : '安装  ') + event.versionName + '  ·  ' + new Date(event.at).toLocaleString())
        }, (event: InstallationEvent) => String(event.at))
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
  @Builder private options(labels: string[], active: number, select: (index: number) => void) {
    Row({ space: 4 }) {
      ForEach(labels, (label: string, index: number) => {
        Button(label).layoutWeight(1).height(36).padding(0).fontSize(14)
          .backgroundColor(active === index ? this.palette().accentSoft : Color.Transparent)
          .fontColor(active === index ? this.palette().accent : this.palette().textSecondary).onClick(() => select(index))
      }, (label: string) => label)
    }.width('100%').padding(4).backgroundColor(this.palette().surface).borderRadius(22)
  }
  @Builder private managementPanel() {
    this.options(['全部', '已保留', '自动续签'], this.filter, (index: number) => { this.filter = index; })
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
        Row({ space: 10 }) {
          this.command('重新检查', () => { this.action(async () => { InstallerSetup.reset(); await InstallerSetup.resume(this.context()); }); })
          this.command('退出登录', () => { this.logout(); })
        }.width('100%')
      }
    }.width('100%').padding(18).borderRadius(22).backgroundColor(this.palette().surface)
    Column({ space: 14 }) {
      this.heading(this.linked ? '无线调试 · 本机已连接' : '无线调试 · 未连接')
      this.note('在本机开发者选项中开启无线调试。首次连接请按系统提示授权，之后自动恢复。')
      Row({ space: 10 }) {
        TextInput({ text: this.port, placeholder: '本机端口' }).type(InputType.Number).maxLength(5).height(42)
          .fontColor(this.palette().text).backgroundColor(this.palette().fill).layoutWeight(1)
          .onChange((value: string) => { this.port = value; })
          .onFocus(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', true); })
          .onBlur(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); })
        this.command(this.linked ? '重新连接' : '连接本机', () => { this.connect(); })
      }.width('100%')
    }.padding(18).width('100%').borderRadius(22).backgroundColor(this.palette().surface)
    this.heading('外观')
    this.options(['跟随系统', '浅色', '深色'], this.mode, (index: number) => { this.appearance(index); })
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
      this.command('项目源码与反馈', () => { this.openProject(); })
    }.width('100%').padding(18).alignItems(HorizontalAlign.Start).borderRadius(22).backgroundColor(this.palette().surface)
  }
  @Builder private destination(index: number, title: string, normal: Resource, active: Resource) {
    Column({ space: 3 }) {
      SymbolGlyph(this.tab === index ? active : normal).fontSize(24)
        .fontColor([this.tab === index ? this.palette().accent : this.palette().tabIdle])
      Text(title).fontSize(11).maxFontScale(1.3).fontWeight(FontWeight.Medium)
        .fontColor(this.tab === index ? this.palette().accent : this.palette().tabIdle)
    }.layoutWeight(1).height(50).justifyContent(FlexAlign.Center).borderRadius(25)
      .backgroundColor(this.tab === index ? this.palette().accentSoft : Color.Transparent)
      .accessibilityGroup(true).accessibilityText(title).onClick(() => {
        if (this.tab === index) return;
        this.notice = ''; this.tab = index; this.expanded = ''; this.reload();
      })
  }
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        Row() {
          Text(this.tab === 0 ? '本地' : this.tab === 1 ? '管理' : '我的').fontSize(30).fontWeight(FontWeight.Bold)
            .fontColor(this.palette().text).layoutWeight(1)
          if (this.busy) { LoadingProgress().width(24).height(24).color(this.palette().accent) }
        }.width('100%').padding({ top: this.top + 14, bottom: 16, left: 6, right: 6 })
        if (this.notice) {
          Text(this.notice).fontSize(14).fontColor(this.palette().textBody).width('100%').maxLines(4)
            .padding(12).backgroundColor(this.palette().accentSoft).borderRadius(16).margin({ bottom: 10 })
            .onClick(() => { this.notice = ''; })
        }
        Scroll(this.scroller) {
          Column({ space: 14 }) {
            if (this.tab === 0) { this.localPanel() }
            else if (this.tab === 1) { this.managementPanel() }
            else { this.minePanel() }
          }.width('100%').padding({ bottom: 92 + this.bottom })
        }.layoutWeight(1).width('100%').scrollBar(BarState.Off).align(Alignment.Top)
      }.width('100%').constraintSize({ maxWidth: 680 }).height('100%').padding({ left: this.side, right: this.side })
      Row({ space: 4 }) {
        this.destination(0, '本地', $r('sys.symbol.folder'), $r('sys.symbol.folder_fill'))
        this.destination(1, '管理', $r('sys.symbol.square_stack_3d'), $r('sys.symbol.square_stack_3d_fill'))
        this.destination(2, '我的', $r('sys.symbol.person'), $r('sys.symbol.person_fill'))
      }.padding(5).height(60).width('88%').constraintSize({ maxWidth: 428 }).borderRadius(30)
        .backgroundColor(this.palette().surface).shadow({ radius: 22, color: '#20152442', offsetY: 6 })
        .margin({ bottom: this.bottom + 10 })
    }.width('100%').height('100%').backgroundColor(this.palette().bg)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .onAreaChange(() => { if (this.visible) this.bars(); })
  }
}
