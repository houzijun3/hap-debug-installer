import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { picker, fileIo } from '@kit.CoreFileKit';
import { InstallationHistory, InstallationRecord } from '../installer/InstallationHistory';
import { RenewalService } from '../installer/RenewalService';
import { SelfRenewal } from '../installer/SelfRenewal';
import { HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { LocalImport } from '../jobs/LocalImport';
import { JobScheduler } from '../jobs/JobScheduler';
import { InstallRequests } from '../installer/InstallRequests';
import { AccountService } from '../data/AccountService';
import { AccountSession } from '../data/DeveloperAccount';
import { DevEcoLogin } from '../data/DevEcoLogin';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { LocalBundles } from '../jobs/LocalBundles';
import { WirelessDebugLifecycle } from '../jobs/WirelessDebugLifecycle';

@Entry
@Component
struct Index {
  @State private tab: number = 0;
  @State private records: InstallationRecord[] = [];
  @State private accountLabel: string = '未登录';
  @State private port: string = '';
  @State private connection: string = '尚未核对连接';
  @State private notice: string = '';
  @State private busy: boolean = false;
  @StorageProp('installationHistoryRevision') @Watch('historyChanged') private historyRevision: number = 0;
  @StorageProp('wirelessLinkRevision') @Watch('connectionChanged') private connectionRevision: number = 0;
  private visible: boolean = false;
  private context(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  aboutToAppear(): void { this.visible = true; this.reload(); }
  onPageShow(): void { this.visible = true; this.reload(); }
  onPageHide(): void { this.visible = false; AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); }
  aboutToDisappear(): void { this.visible = false; AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); }
  private historyChanged(): void { if (this.visible) this.reload(); }
  private connectionChanged(): void { this.connection = HdcDeviceBridge.deviceLinked() ? '本机已连接' : '本机未连接'; }
  private async reload(): Promise<void> {
    try {
      const records = await InstallationHistory.list(this.context());
      const account = await AccountService.current(this.context());
      const port = await new HdcDeviceBridge(this.context()).savedPort();
      if (!this.visible) return;
      this.records = records; this.accountLabel = account?.label || '未登录';
      if (!this.port && port) this.port = String(port);
      this.connectionChanged();
    } catch (error) { if (this.visible) this.notice = String(error); }
  }
  private async action(work: () => Promise<void>): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.notice = '';
    try { await work(); } catch (error) { this.notice = String(error); }
    finally { this.busy = false; await this.reload(); }
  }
  private async choose(): Promise<void> {
    await this.action(async () => {
      RenewalService.hold('file-picker');
      try {
        const selection = await new picker.DocumentViewPicker(this.context()).select({
          fileSuffixFilters: ['HarmonyOS 安装包|.hap,.app'], maxSelectNumber: 1 });
        if (!selection.length) return;
        await this.context().startAbility({ bundleName: SelfRenewal.BUNDLE, abilityName: 'InstallAbility',
          action: 'ohos.want.action.viewData', uri: selection[0], flags: 1 });
      } finally { RenewalService.release('file-picker'); }
    });
  }
  private async login(): Promise<void> {
    await this.action(async () => {
      if (InstallRequests.pending() || JobScheduler.runningJobIds().length) throw new Error('请先完成当前安装任务');
      RenewalService.hold('account-change');
      try {
        await RenewalService.waitForCurrent();
        const account = await DevEcoLogin.login(this.context());
        await AccountSession.save(this.context(), account);
      } finally { RenewalService.release('account-change'); }
      this.notice = '已登录，签名材料仅保存在本机';
      this.notice = '首次签名前可先导入原私钥，再点“准备自身续签”';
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
          this.notice = '原签名私钥已保存在本机，请准备自身续签以核对证书';
        } finally { fileIo.closeSync(file); }
      } finally { RenewalService.release('key-import'); }
    });
  }
  private async connect(): Promise<void> {
    await this.action(async () => {
      AppStorage.setOrCreate<boolean>('deviceAddressEditing', false);
      const bridge = new HdcDeviceBridge(this.context());
      if (!/^\d{4,5}$/.test(this.port) || Number(this.port) > 65535 || Number(this.port) < 1024) {
        if (!await bridge.connected()) throw new Error('请输入本机开发者选项中“无线调试”显示的端口');
      } else if (!await bridge.connect(Number(this.port))) throw new Error(bridge.connectionFailureMessage());
      await bridge.udid(); this.connection = '本机已连接';

      await RenewalService.run(this.context());
    });
  }
  private async prepareSelf(): Promise<void> {
    if (RenewalService.busy() || InstallRequests.pending()) throw new Error('请等待当前任务完成');
    const row = await SelfRenewal.prepare(this.context());
    this.notice = row.lastError || '自身续签已就绪';
  }
  private async importSelf(): Promise<void> {
    await this.action(async () => {
      const preview = await LocalImport.pickPreview(this.context());
      try { const row = await SelfRenewal.prepare(this.context(), preview.cachePath); this.notice = row.lastError || '自身原包已核对'; }
      finally { LocalImport.discardPreview(this.context(), preview); }
    });
  }
  private async renew(bundle: string): Promise<void> {
    await this.action(async () => {
      if (RenewalService.busy()) throw new Error('已有续签任务，请稍候');
      await RenewalService.run(this.context(), bundle);
      const row = (await InstallationHistory.list(this.context())).find((item: InstallationRecord) => item.bundleName === bundle);
      if (!row) throw new Error('请先安装并保留原包，或准备自身续签');
      if (row.pendingJobId && !row.lastError) throw new Error('续签尚未完成，等待下次核对');
      this.notice = row.lastError || '续签结果已核对';
    });
  }
  private async toggle(row: InstallationRecord, enabled: boolean): Promise<void> {
    await this.action(async () => {
      if (RenewalService.busy()) throw new Error('请等待当前续签结束');
      if (enabled && !await InstallationHistory.validOriginal(this.context(), row)) throw new Error('请先安装并保留原始安装包');
      const copy = JSON.parse(JSON.stringify(row)) as InstallationRecord;
      copy.autoRenew = enabled; copy.retryAfter = 0;
      await InstallationHistory.update(this.context(), copy);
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
  private expiry(row: InstallationRecord): string {
    return row.expiresAt > 0 ? '授权到期：' + new Date(row.expiresAt * 1000).toLocaleDateString() : '授权到期：尚未核实';
  }
  @Builder private cardTitle(title: string, subtitle: string) {
    Column({ space: 8 }) {
      Text(title).fontSize(18).fontWeight(FontWeight.Medium).fontColor('#17213A').width('100%')
      Text(subtitle).fontSize(13).fontColor('#737D8C').lineHeight(20).width('100%')
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
  @Builder private command(label: string, handler: () => void) {
    Button(label).height(42).fontSize(14).fontColor('#0A59F7').backgroundColor('#EDF3FF')
      .borderRadius(21).enabled(!this.busy).onClick(handler)
  }
  @Builder private localPanel() {
    Scroll() {
      Column({ space: 18 }) {
        Column({ space: 22 }) {
          Image($r('app.media.app_icon')).width(76).height(76).borderRadius(20)
          Text('从文件开始安装').fontSize(23).fontWeight(FontWeight.Medium).fontColor('#17213A')
          Text('选择本地 HAP / APP，使用自己的开发者账号签名。也可以直接从文件管理器打开 HAP。')
            .fontSize(14).fontColor('#737D8C').lineHeight(22).textAlign(TextAlign.Center)
          Button('选择安装包').height(48).width('100%').backgroundColor('#0A59F7').borderRadius(24)
            .enabled(!this.busy).onClick(() => { this.choose(); })
        }.padding(26).backgroundColor(Color.White).borderRadius(24).width('100%')
        Column({ space: 14 }) {
          this.cardTitle('安装与续签', '安装完成后选择“保留安装包并完成”，即可为该应用开启自动续签。')
          Text('本机连接  ·  ' + this.connection).fontSize(14).fontColor('#17213A').width('100%')
          Text('历史应用 ' + this.records.length + ' 个  ·  已保留原包 ' +
            this.records.filter((row: InstallationRecord) => !!row.originalPath).length + ' 个')
            .fontSize(13).fontColor('#737D8C').width('100%')
        }.padding(22).backgroundColor(Color.White).borderRadius(24).width('100%')
      }.padding(20).width('100%')
    }.scrollBar(BarState.Off).height('100%')
  }
  @Builder private managementPanel() {
    Scroll() {
      Column({ space: 14 }) {
        if (!this.records.length) {
          this.cardTitle('还没有安装记录', '安装应用后，这里会显示保留原包、授权有效期和续签状态。')
        }
        ForEach(this.records, (row: InstallationRecord) => {
          Column({ space: 12 }) {
            this.cardTitle(row.bundleName === SelfRenewal.BUNDLE ? 'HAP调测安装器 · 自身' : row.name,
              row.versionName + '  ·  ' + row.bundleName)
            Text(this.expiry(row)).fontSize(13).fontColor('#737D8C').width('100%')
            Text('安装 / 续签记录：' + row.events.length + ' 次').fontSize(12).fontColor('#737D8C').width('100%')
            Row() {
              Text('自动续签').fontSize(14).fontColor('#17213A').layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: row.autoRenew }).enabled(!this.busy)
                .onChange((enabled: boolean) => { this.toggle(row, enabled); })
            }.width('100%')
            if (row.lastError) { Text(row.lastError).fontSize(12).fontColor('#AC4B31').lineHeight(18).width('100%') }
            if (row.originalPath) {
              Row({ space: 10 }) {
                this.command('立即续签', () => { this.renew(row.bundleName); })
                this.command('删除原包', () => { this.removeOriginal(row); })
              }.width('100%')
            }
          }.padding(20).backgroundColor(Color.White).borderRadius(22).width('100%')
        }, (row: InstallationRecord) => row.bundleName + ':' + this.historyRevision)
      }.padding(20).width('100%')
    }.scrollBar(BarState.Off).height('100%')
  }
  @Builder private minePanel() {
    Scroll() {
      Column({ space: 16 }) {
        Column({ space: 16 }) {
          this.cardTitle('华为开发者账号', this.accountLabel)
          this.command('首次导入原签名私钥', () => { this.importKey(); })
          this.command('登录 / 切换账号', () => { this.login(); })
          if (this.accountLabel !== '未登录') {
            this.command('退出登录', () => { this.action(async () => { if (InstallRequests.pending() || JobScheduler.runningJobIds().length) throw new Error('请先完成当前安装任务'); RenewalService.hold('account-change'); try { await RenewalService.waitForCurrent(); await AccountSession.clear(this.context()); } finally { RenewalService.release('account-change'); } }); })
          }
          Text('首次配置时可先导入原签名的 PKCS#8 EC 私钥；已有私钥不能覆盖。签名材料仅保存在本机，卸载安装器会删除这些材料。')
            .fontSize(12).fontColor('#737D8C').lineHeight(18).width('100%')
        }.padding(20).backgroundColor(Color.White).borderRadius(22).width('100%').alignItems(HorizontalAlign.Start)
        Column({ space: 14 }) {
          this.cardTitle('连接这台设备', this.connection)
          TextInput({ text: this.port, placeholder: '本机无线调试端口，例如 44491' }).type(InputType.Number)
            .onChange((value: string) => { this.port = value; })
            .onFocus(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', true); })
            .onBlur(() => { AppStorage.setOrCreate<boolean>('deviceAddressEditing', false); })
          this.command('连接 / 恢复连接', () => { this.connect(); })
          Text('在本机“开发者选项 → 无线调试”查看端口。首次连接请在系统弹窗中允许信任；后续自动恢复。')
            .fontSize(12).fontColor('#737D8C').lineHeight(18).width('100%')
        }.padding(20).backgroundColor(Color.White).borderRadius(22).width('100%').alignItems(HorizontalAlign.Start)
        Column({ space: 14 }) {
          this.cardTitle('安装器自身续签', '自身也检查七天内到期的授权，排在其他续签任务之后执行。')
          this.command('准备自身续签', () => { this.action(async () => { await this.prepareSelf(); }); })
          this.command('导入当前版本原包', () => { this.importSelf(); })
          this.command('立即续签自身', () => { this.renew(SelfRenewal.BUNDLE); })
          Text('优先保留当前安装的原包。自身覆盖安装可能关闭应用，重新打开后会核对续签结果；请在到期前使用。')
            .fontSize(12).fontColor('#737D8C').lineHeight(18).width('100%')
        }.padding(20).backgroundColor(Color.White).borderRadius(22).width('100%').alignItems(HorizontalAlign.Start)
        Column({ space: 14 }) {
          this.cardTitle('关于与开源鸣谢', 'HAP调测安装器 ' + LocalBundles.selfVersionName())
          this.command('项目源码与反馈', () => { this.openProject(); })
          Text('基于 QSStore（MIT）改造，保留 tonghongxiang 与上游贡献者署名。签名使用 hapsigner-rs；HDC 基于 Muka Rust HDC 的 MIT 实现；归档能力使用 libarchive。完整许可见源码中的 LICENSE 与 THIRD_PARTY_NOTICES.md。')
            .fontSize(12).fontColor('#737D8C').lineHeight(19).width('100%')
        }.padding(20).backgroundColor(Color.White).borderRadius(22).width('100%').alignItems(HorizontalAlign.Start)
      }.padding(20).width('100%')
    }.scrollBar(BarState.Off).height('100%')
  }
  build() {
    Column() {
      Row() {
        Text(this.tab === 0 ? '本地' : this.tab === 1 ? '管理' : '我的').fontSize(30).fontWeight(FontWeight.Bold)
          .fontColor('#17213A').layoutWeight(1)
        if (this.busy) { LoadingProgress().width(26).height(26).color('#0A59F7') }
      }.width('100%').padding({ left: 24, right: 24, top: 20, bottom: 12 })
      if (this.notice) { Text(this.notice).fontSize(13).fontColor('#8B4D2B').lineHeight(19)
        .width('100%').padding({ left: 24, right: 24, bottom: 10 }).maxLines(5) }
      Tabs({ barPosition: BarPosition.End, index: this.tab }) {
        TabContent() { this.localPanel() }.tabBar('本地')
        TabContent() { this.managementPanel() }.tabBar('管理')
        TabContent() { this.minePanel() }.tabBar('我的')
      }.barHeight(58).vertical(false).scrollable(false).layoutWeight(1)
        .onChange((index: number) => { this.tab = index; this.reload(); })
    }.width('100%').height('100%').backgroundColor('#F4F5F7')
  }
}
