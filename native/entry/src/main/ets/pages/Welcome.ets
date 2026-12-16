import { deviceInfo } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { window, curves } from '@kit.ArkUI';
import accessibility from '@ohos.accessibility';
import { AccountService } from '../data/AccountService';
import { DeveloperAccount } from '../data/DeveloperAccount';
import { SigningIdentityRecovery } from '../data/SigningIdentity';
import { PrivacyConsent } from '../data/PrivacyConsent';
import { HdcDeviceBridge } from '../jobs/HdcDeviceBridge';
import { InstallationHistory } from '../installer/InstallationHistory';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { InstallerSetup } from '../installer/InstallerSetup';
import { FirstRun, GuideStep } from '../installer/FirstRun';
import { InstallerWindow, WindowInsets } from '../theme/InstallerWindow';
import { StoreMaterial } from '../theme/InstallerDock';
import { GuideLights } from '../theme/GuideLights';
import { Palette } from '../theme/Palette';

class Credit {
  name: string;
  author: string;
  license: string;
  url: string;
  constructor(name: string, author: string, license: string, url: string) {
    this.name = name; this.author = author; this.license = license; this.url = url;
  }
}
const credits: Credit[] = [
  new Credit('HAP调测安装器', 'houzijun3 · 公开接口调用豁免 · SDK 为 MIT', 'AGPL-3.0-only', 'https://github.com/houzijun3/hap-debug-installer'),
  new Credit('QSStore', 'tonghongxiang 和 QuietStart 贡献者', 'MIT', 'https://github.com/thx853068675-dev/QSStore'),
  new Credit('Muka Rust HDC', 'Attect 和 Qingqi 贡献者', 'MIT', 'https://github.com/Attect/muka_rust_hdc'),
  new Credit('hapsigner-rs', 'richerfu', 'MIT', 'https://github.com/harmony-contrib/hapsigner-rs'),
  new Credit('libarchive', 'Tim Kientzle 和贡献者', 'BSD', 'https://github.com/libarchive/libarchive'),
  new Credit('bzip2', 'Julian Seward', 'bzip2', 'https://sourceware.org/bzip2/'),
  new Credit('XZ Utils', 'Tukaani 贡献者', '0BSD 等', 'https://github.com/tukaani-project/xz'),
  new Credit('num-bigint-dig', 'num-bigint-dig 贡献者', 'MIT / Apache-2.0', 'https://github.com/dignifiedquire/num-bigint')
];
const titles: string[] = ['欢迎使用', '隐私声明', '开源致谢', '登录华为开发者账号', '延长调试有效期', '准备签名', '自动续期', '打开，即可安装', '一切准备就绪'];
const demo: string[] = ['在文件管理中找到 HAP 文件', '轻触文件，选择打开方式', '选择 HAP调测安装器', '等待检查、签名与验签', '确认应用后点击安装或更新', '安装完成，点击打开'];

@Component
struct PreparationRow {
  title: string = '';
  @Prop value: string = '';
  @Prop done: boolean = false;
  @Prop pending: boolean = false;
  @Prop dark: boolean = false;
  build() {
    Row({ space: 14 }) {
      Stack() {
        if (this.done) { Image($r('app.media.install_ok')).width(26).height(26) }
        else if (this.pending) { LoadingProgress().width(26).height(26).color(Palette.forMode(this.dark).accent) }
        else { Row().width(23).height(23).borderRadius(12).border({ width: 1, color: Palette.forMode(this.dark).textTertiary }) }
      }.width(26).height(26)
      Column({ space: 5 }) {
        Text(this.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Palette.forMode(this.dark).text)
        Text(this.value).fontSize(14).lineHeight('21fp').fontColor(Palette.forMode(this.dark).textBody)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%')
  }
}

interface GuideOptions { replay?: boolean }

@Entry
@Component
struct Welcome {
  @StorageProp('installerSystemDark') @Watch('paint') private systemDark: boolean = false;
  @StorageProp('installerAppearance') @Watch('paint') private mode: number = 0;
  @StorageProp('guideOwner') @Watch('ownerChanged') private owner: string = '';
  @State private step: GuideStep = GuideStep.Welcome;
  @State private safe: WindowInsets = new WindowInsets();
  @State private viewHeight: number = 760;
  @State private viewWidth: number = 360;
  @State private message: string = '';
  @State private work: string = '';
  @State private name: string = '';
  @State private avatar: string = '';
  @State private certificate: string = '';
  @State private linked: boolean = false;
  @State private port: string = '';
  @State private demoStep: number = 0;
  @State private reveal: number = 1;
  @State private leaving: boolean = false;
  @State private retain: boolean = false;
  @State private reduced: boolean = false;
  @State private supported: boolean = false;
  @State private active: boolean = false;
  private frame: InstallerWindow = new InstallerWindow();
  private lights: GuideLights = new GuideLights();
  private scroll: Scroller = new Scroller();
  private demoTimer: number = -1;
  private readyAt: number = 0;
  private exitTimer: number = -1;
  private shown: boolean = false;
  private returning: boolean = false;
  private replay: boolean = false;
  private routing: boolean = false;
  private account?: DeveloperAccount;
  private own: string = '';
  private generation: number = 0;
  private ctx(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  private dark(): boolean { return this.mode === 2 || (this.mode === 0 && this.systemDark); }
  private colors(): Palette { return Palette.forMode(this.dark()); }
  private hero(): boolean { return this.step === GuideStep.Welcome || this.step === GuideStep.Ready; }
  private compact(): boolean {
    return this.viewHeight < 650 || this.viewWidth < 330;
  }
  private paint(): void {
    if (!this.shown) return;
    this.lights.dark = this.dark(); this.lights.draw();
    try {
      const ui = this.getUIContext();
      this.safe = InstallerWindow.insets(ui);
      InstallerWindow.paint(window.findWindow(ui.getWindowName() ?? ''), this.colors().bg, this.dark());
    } catch (_) {}
  }
  private motion = (reduce: boolean): void => {
    this.reduced = reduce; this.lights.reduced = reduce;
    if (this.shown && this.active && this.owner === this.own) { this.lights.start(); this.tutorial(); }
  };
  aboutToAppear(): void {
    this.own = this.ctx().abilityInfo.name;
    const options = this.getUIContext().getRouter().getParams() as GuideOptions;
    this.replay = options?.replay === true && this.own === 'EntryAbility' && FirstRun.complete(this.ctx());
    this.supported = StoreMaterial.supported(); this.lights.lite = !this.supported;
    try {
      this.motion(accessibility.isAnimationReduceEnabledSync());
      accessibility.onAnimationReduceStateChange(this.motion);
    } catch (_) {}
  }
  onPageShow(): void {
    this.shown = true; this.paint(); this.frame.watch(this.getUIContext(), () => this.paint());
    this.ownerChanged();
  }
  private ownerChanged(): void {
    if (!this.shown || this.routing) return;
    if (!this.owner) { this.stop(); return; }
    this.active = this.own === this.owner;
    if (!this.active) {
      this.generation++; this.work = ''; this.stop();
      this.account = undefined; this.name = ''; this.certificate = ''; this.linked = false;
      return;
    }
    if (this.leaving) { this.enter(); return; }
    this.lights.start();
    if (this.work) return;
    const checkpoint = this.replay ? this.step : FirstRun.read(this.ctx());
    if (checkpoint === GuideStep.Complete) { this.enter(); return; }
    if (this.returning && checkpoint === GuideStep.Verify) {
      this.returning = false; this.run('正在核对认证状态', async (token: number) => {
        await this.validate(token);
        if (token !== this.generation) return;
        if (this.account?.realNameVerified === true) this.go(GuideStep.Prepare);
        else this.message = '暂未确认认证完成，你可以稍后再认证。';
      });
      return;
    }
    if (this.step !== checkpoint) this.show(checkpoint);
    else this.tutorial();
    if (checkpoint >= GuideStep.Login && !this.account) this.restore(checkpoint);
  }
  private stop(): void {
    this.lights.stop(); clearInterval(this.demoTimer); this.demoTimer = -1;
  }
  onPageHide(): void { this.shown = false; this.frame.stop(); this.stop(); }
  aboutToDisappear(): void {
    this.generation++; this.onPageHide(); clearTimeout(this.exitTimer);
    try { accessibility.offAnimationReduceStateChange(this.motion); } catch (_) {}
  }
  private tutorial(): void {
    clearInterval(this.demoTimer); this.demoTimer = -1;
    if (this.step !== GuideStep.Tutorial || this.reduced || !this.shown || this.owner !== this.own) return;
    this.demoTimer = setInterval(() => {
      this.getUIContext().animateTo({ duration: 240 }, () => { this.demoStep = (this.demoStep + 1) % demo.length; });
    }, 1750);
  }
  private show(step: GuideStep): void {
    this.message = ''; this.step = step; this.readyAt = Date.now(); this.lights.hero = this.hero(); this.lights.draw();
    this.demoStep = 0; this.tutorial();
    if (step === GuideStep.Retain) this.retain = InstallationHistory.defaultRetention(this.ctx());
    if (this.shown) this.scroll.scrollEdge(Edge.Top);
    if (!this.reduced && this.shown) {
      this.reveal = 0;
      this.getUIContext().animateTo({ duration: 370, curve: curves.springMotion(0.4, 0.87) }, () => { this.reveal = 1; });
    }
  }
  private go(next: GuideStep): void {
    if (!this.active || this.leaving) return;
    try {
      if (!this.replay) FirstRun.save(this.ctx(), next);
      this.show(next);
    }
    catch (_) { this.message = '无法保存设置，请重新尝试。'; }
  }
  private async run(title: string, body: (token: number) => Promise<void>): Promise<void> {
    if (this.work || !this.active || this.leaving) return;
    const token = ++this.generation;
    this.work = title; this.message = '';
    try { await body(token); }
    catch (error) {
      if (token !== this.generation) return;
      if (AppStorage.get<boolean>('accountReauthRequired')) {
        this.account = undefined; this.name = ''; this.avatar = ''; this.certificate = ''; this.linked = false;
        this.go(GuideStep.Login);
      }
      this.message = String(error).replace(/^(Error: )+/, '').substring(0, 185);
    } finally { if (token === this.generation) this.work = ''; }
  }
  private remember(account: DeveloperAccount): void {
    this.account = account; this.name = account.label || '华为账号'; this.avatar = account.avatarUrl;
  }
  private async validate(token: number): Promise<void> {
    const context = this.ctx();
    const account = await AccountService.current(context);
    if (token !== this.generation) return;
    if (!account || AppStorage.get<boolean>('accountReauthRequired')) {
      this.go(GuideStep.Login); throw new Error('请登录华为账号后继续。');
    }
    const fresh = await AccountService.refresh(account, true);
    if (token === this.generation) this.remember(fresh);
  }
  private restore(checkpoint: GuideStep): void {
    this.run('正在核对账号', async (token: number) => {
      const context = this.ctx();
      PrivacyConsent.configure(context);
      try { await this.validate(token); }
      catch (e) {
        if (token !== this.generation) return;
        this.go(GuideStep.Login);
        if (checkpoint !== GuideStep.Login || !await AccountService.current(context)) return;
        throw e as Error;
      }
      if (token !== this.generation) return;
      if (checkpoint === GuideStep.Verify && this.account?.realNameVerified !== false) this.go(GuideStep.Prepare);
      if (checkpoint > GuideStep.Prepare) {
        this.show(GuideStep.Prepare);
        try { await this.prepare(token); }
        catch (e) {
          if (token === this.generation) this.go(GuideStep.Prepare);
          throw e as Error;
        }
        if (token === this.generation && this.linked) this.show(checkpoint);
      }
    });
  }
  private async prepare(token: number): Promise<void> {
    const context = this.ctx();
    if (!this.account) { this.go(GuideStep.Login); return; }
    if (!this.certificate) {
      this.work = '正在核对签名身份';
      const identity = await SigningIdentityRecovery.ensureForInstall(context, this.account);
      if (token !== this.generation) return;
      this.certificate = identity.certExpiry > 0 ? '有效至 ' + new Date(identity.certExpiry * 1000).toLocaleDateString() : '签名身份已就绪';
    }
    this.work = '正在连接本机'; this.linked = false;
    await InstallerSetup.connect(context, this.port.trim());
    if (token === this.generation) this.linked = true;
  }
  private link(url: string, verify: boolean = false): void {
    this.returning = verify;
    this.ctx().startAbility({ action: 'ohos.want.action.viewData', uri: url }).catch(() => {
      this.returning = false; this.message = '无法打开网页，请检查浏览器设置。';
    });
  }
  private keep(enabled: boolean): void {
    this.run('正在保存', async (token: number) => {
      if (this.retain !== enabled) await InstallationHistory.setDefaultRetention(this.ctx(), enabled);
      if (token === this.generation) this.go(GuideStep.Tutorial);
    });
  }
  private enter(): void {
    if (!this.shown || this.routing || this.owner !== this.own) return;
    this.routing = true;
    clearTimeout(this.exitTimer);
    const context = this.ctx();
    const external = this.own === 'InstallAbility';
    if (!InstallerRuntime.visible(context)) InstallerRuntime.foreground(context);
    AppStorage.setOrCreate<boolean>('guideReveal', !external && !this.reduced);
    if (this.replay) { this.getUIContext().getRouter().back(); return; }
    this.getUIContext().getRouter().replaceUrl({ url: external ? 'pages/Installer' : 'pages/Index' })
      .then(() => { if (!external && InstallerRuntime.visible(context)) InstallerSetup.resume(context); })
      .catch(() => { this.routing = false; this.leaving = false; this.step = GuideStep.Ready; this.reveal = 1; this.message = '页面未能打开，请轻触重试。'; });
  }
  private finish(x: number, y: number): void {
    if (this.step !== GuideStep.Ready || Date.now() - this.readyAt < 240 || this.work || this.leaving || !this.active) return;
    if (!this.replay && FirstRun.complete(this.ctx())) { this.enter(); return; }
    if (!this.account || !this.linked || !this.certificate) { this.restore(GuideStep.Ready); return; }
    try { if (!this.replay) FirstRun.save(this.ctx(), GuideStep.Complete); }
    catch (_) { this.message = '设置保存失败，请轻触重试。'; return; }
    this.leaving = true;
    if (this.reduced) { this.enter(); return; }
    this.lights.reveal(x, y);
    this.getUIContext().animateTo({ duration: 590, curve: Curve.EaseInOut }, () => { this.reveal = 0; });
    this.exitTimer = setTimeout(() => this.enter(), 695);
  }
  onBackPress(): boolean {
    if (this.leaving) return true;
    if (this.replay) return false;
    if (this.work) return true;
    if (this.step === GuideStep.Privacy) this.go(GuideStep.Welcome);
    else if (this.step === GuideStep.Ready) this.go(GuideStep.Tutorial);
    else if (this.step === GuideStep.Tutorial) this.go(GuideStep.Retain);
    else this.ctx().terminateSelf().catch(() => {});
    return true;
  }
  @Builder private textLine(value: string) {
    Text(value).fontSize(15).lineHeight('23fp').textAlign(TextAlign.Center).fontColor(this.colors().textBody).width('100%')
  }
  @Builder private item(title: string, detail: string) {
    Column({ space: 5 }) {
      Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
      Text(detail).fontSize(14).lineHeight('21fp').fontColor(this.colors().textBody)
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
  @Builder private surface() {
    if (deviceInfo.sdkApiVersion >= 26 && this.supported) {
      Column().width('100%').height('100%').borderRadius(26).backgroundColor(this.dark() ? '#50233048' : '#70FFFFFF').systemMaterial(StoreMaterial.dock('adaptive', this.dark()))
        .hitTestBehavior(HitTestMode.None)
    } else {
      Column().width('100%').height('100%').borderRadius(26).backgroundBlurStyle(BlurStyle.Thin)
        .backgroundColor(this.dark() ? '#80233048' : '#AAFFFFFF').hitTestBehavior(HitTestMode.None)
    }
  }
  @Builder private action(label: string, click: () => void) {
    Stack() {
      this.surface()
      Button(label).width('100%').height(52).borderRadius(26).fontSize(17).fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF').backgroundColor('#ED195FEE').onClick(click)
    }.width('100%').height(52).borderRadius(26)
  }
  @Builder private secondary(label: string, click: () => void) {
    Button(label).height(44).width('100%').fontSize(16).fontColor(this.colors().accent)
      .backgroundColor(Color.Transparent).onClick(click)
  }
  @Builder private actions() {
    if (this.work) {
      Row({ space: 10 }) {
        LoadingProgress().width(22).height(22).color(this.colors().accent)
        Text(this.work).fontSize(15).fontColor(this.colors().textBody)
      }.height(52)
    } else if (this.step === GuideStep.Welcome) {
      this.action('开始使用', () => this.go(GuideStep.Privacy))
    } else if (this.step === GuideStep.Privacy) {
      this.action(this.replay ? '继续' : '同意并继续', () => this.go(GuideStep.Credits))
      if (this.replay) { this.secondary('返回我的', () => { this.getUIContext().getRouter().back(); }) }
      else { this.secondary('不同意并退出', () => { this.ctx().terminateSelf().catch(() => {}); }) }
    } else if (this.step === GuideStep.Credits) {
      this.action('继续', () => { this.go(GuideStep.Login); if (this.step === GuideStep.Login) this.restore(this.step); })
    } else if (this.step === GuideStep.Login) {
      if (this.name) {
        this.action('继续', () => this.go(FirstRun.afterLogin(this.account?.realNameVerified)))
      } else {
        this.action('登录华为账号', () => {
          this.run('请在浏览器中完成登录', async (token: number) => {
            const account = await InstallerSetup.login(this.ctx());
            if (token === this.generation) this.remember(account);
          });
        })
        if (this.message) { this.secondary('重新核对已有账号', () => this.restore(GuideStep.Login)) }
      }
    } else if (this.step === GuideStep.Verify) {
      this.action('前往认证', () => this.link('https://developer.huawei.com/consumer/cn/console', true))
      this.secondary('暂不升级', () => this.go(GuideStep.Prepare))
    } else if (this.step === GuideStep.Prepare) {
      if (this.linked && this.certificate) {
        this.action('继续', () => this.go(GuideStep.Retain))
      } else {
        this.action(this.certificate ? '重新连接' : this.message ? '重试' : '开始准备', () => {
          this.run('正在准备', async (token: number) => { await this.prepare(token); });
        })
        if (this.message && this.certificate) {
          this.secondary('打开无线调试设置', () => {
            new HdcDeviceBridge(this.ctx()).openWirelessSettings().catch(() => { this.message = '请在系统设置的开发者选项中开启无线调试。'; });
          })
        }
      }
    } else if (this.step === GuideStep.Retain) {
      this.action(this.retain ? '保持开启' : '启用自动续期', () => this.keep(true))
      this.secondary(this.retain ? '关闭默认续期' : '暂不开启', () => this.keep(false))
    } else if (this.step === GuideStep.Tutorial) {
      this.action('我知道了', () => this.go(GuideStep.Ready))
    }
  }
  @Builder private info() {
    if (this.step === GuideStep.Privacy) {
      this.item('更新与网络', '检查更新会访问 GitHub，外部更新会访问指定下载站。对方可见 IP 和请求路径。订阅、摘要和调用结果保存在本机。仅在你信任仓库后，才会自动下载、签名并更新。')
      this.item('应用权限', '安装包权限在本机解析，权限快照随安装记录保存。打开安装包后会自动准备签名。申请调试授权时会向华为提交所需的权限声明。')
      this.item('华为账号与签名', '登录和申请调试授权时会访问华为服务，提交公钥、应用包名及设备标识。账号授权和签名私钥保存在本机，请妥善备份原签名材料。')
      this.item('本机无线调试', '通过你授权的本机连接，读取设备和已安装应用信息，用于检查版本、安装、打开和续期。')
      this.item('安装包与记录', '安装历史保存在本机。启用自动续期会保留原包，可在「管理」中删除。安装器会单独保留自身原包，必要时从 GitHub 获取并校验。')
      this.item('你的选择', '可在「我的」中退出账号或更改续期设置。' + (this.replay ? '重看时可随时返回。' : '不同意将退出向导。'))
    } else if (this.step === GuideStep.Credits) {
      ForEach(credits, (credit: Credit) => {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.square_stack_3d')).fontSize(21).fontColor([this.colors().accent])
          Column({ space: 4 }) {
            Text(credit.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
            Text(credit.author + ' · ' + credit.license).fontSize(12).fontColor(this.colors().textBody)
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Text('↗').fontSize(17).fontColor(this.colors().accent)
        }.width('100%').constraintSize({ minHeight: 44 }).onClick(() => this.link(credit.url))
      }, (item: Credit) => item.name)
    } else if (this.step === GuideStep.Login) {
      if (this.name) {
        Row({ space: 12 }) {
          if (this.avatar) { Image(this.avatar).width(48).height(48).borderRadius(24) }
          else { SymbolGlyph($r('sys.symbol.person_fill')).fontSize(34).fontColor([this.colors().accent]) }
          Column() { this.item(this.name, '已登录') }.layoutWeight(1)
          Image($r('app.media.install_ok')).width(24).height(24)
        }.width('100%')
      } else {
        this.item('使用自己的华为账号', '我们将打开华为授权页。完成登录后，请返回这里继续。')
      }
    } else if (this.step === GuideStep.Verify) {
      this.item('推荐完成开发者实名认证', '当前账号尚未实名，调试授权的有效期可能较短。前往华为开发者联盟完成个人或企业认证，可以减少重新签名的次数。')
      this.item('仍可继续使用', '你可以暂时跳过认证。具体有效期以实际签发的证书和调试授权为准。')
    } else if (this.step === GuideStep.Prepare) {
      PreparationRow({ title: '调试证书', value: this.certificate || '优先复用已有签名，必要时申请新证书',
        done: !!this.certificate, pending: !!this.work && !this.certificate, dark: this.dark() })
      Divider().color(this.colors().borderStrong).opacity(0.45)
      PreparationRow({ title: '本机设备', value: this.linked ? '本机已连接' : '通过无线调试连接这台设备',
        done: this.linked, pending: !!this.work && !!this.certificate, dark: this.dark() })
      if (this.certificate && !this.linked && !this.work) {
        this.item('连接本机', '在「设置 → 系统和更新 → 开发者选项」中开启无线调试，按提示确认授权。自动连接失败时，可填写设备显示的端口。')
        TextInput({ placeholder: '本机端口（可选）', text: this.port }).type(InputType.Number).maxLength(5)
          .onChange((port: string) => { this.port = port; })
      }
    } else if (this.step === GuideStep.Retain) {
      this.item('保留原始安装包', '启用后，新安装的应用会在本机保留一份原包，占用部分存储空间。安装器自身的原包单独管理。')
      this.item('提前 7 天检查', '请在授权到期前打开安装器并保持无线调试可用。安装器会检查 7 天内到期的授权，尝试重新签名并覆盖安装。')
      this.item('随时可以关闭', '可在「我的」中调整默认设置。已有应用的续期选择不变，可在「管理」中单独关闭或删除原包。')
    } else if (this.step === GuideStep.Tutorial) {
      ForEach(demo, (label: string, index: number) => {
        Row({ space: 12 }) {
          Text((index + 1).toString()).fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.demoStep === index ? '#FFFFFF' : this.colors().accent)
            .width(28).height(28).borderRadius(14).textAlign(TextAlign.Center)
            .backgroundColor(this.demoStep === index ? '#2463E9' : this.colors().accentSoft)
          Text(label).fontSize(15).layoutWeight(1).fontColor(this.demoStep === index ? this.colors().accent : this.colors().textBody)
        }.width('100%').onClick(() => { this.demoStep = index; })
      }, (s: string) => s)
    }
  }
  @Builder private detailPanel() {
    Column({ space: this.step === GuideStep.Credits ? 8 : this.compact() || this.step === GuideStep.Privacy ? 12 : 18 }) { this.info() }
      .padding(this.compact() || this.step === GuideStep.Privacy || this.step === GuideStep.Credits ? 16 : 22).width('100%')
  }
  @Builder private illustration() {
    if (this.step === GuideStep.Login || this.step === GuideStep.Verify) {
      SymbolGlyph($r('sys.symbol.person_fill')).fontSize(38).fontColor([this.colors().accent])
    } else if (this.step === GuideStep.Privacy) {
      SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(38).fontColor([this.colors().accent])
    } else if (this.step === GuideStep.Credits) {
      SymbolGlyph($r('sys.symbol.heart_fill')).fontSize(38).fontColor([this.colors().accent])
    } else if (this.step === GuideStep.Retain) {
      SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(38).fontColor([this.colors().accent])
    } else if (this.step === GuideStep.Tutorial && this.demoStep < 2) {
      SymbolGlyph($r('sys.symbol.folder_fill')).fontSize(38).fontColor([this.colors().accent])
    } else if (this.step === GuideStep.Tutorial && this.demoStep === 3) {
      LoadingProgress().width(40).height(40).color(this.colors().accent)
    } else if (this.step === GuideStep.Tutorial && this.demoStep === 5) {
      Image($r('app.media.install_ok')).width(40).height(40)
    } else {
      Image($r('app.media.app_icon')).width(54).height(54).borderRadius(15)
    }
  }
  @Builder private content() {
    if (this.hero()) {
      Column({ space: 10 }) {
        Image($r('app.media.app_icon')).width(this.compact() ? 76 : 104).aspectRatio(1).borderRadius(this.compact() ? 21 : 28)
          .shadow({ radius: 36, color: '#48365CFF', offsetY: 12 })
          .scale({ x: this.reveal, y: this.reveal })
          .onAreaChange((_old: Area, area: Area) => {
            this.lights.center = Number(area.globalPosition.y) + Number(area.height) / 2; this.lights.draw();
          })
        Text(titles[this.step]).fontSize(this.compact() ? 29 : 36).fontWeight(FontWeight.Bold).fontColor(this.colors().text)
          .margin({ top: this.compact() ? 46 : 86 }).textAlign(TextAlign.Center)
        Text('HAP调测安装器').fontSize(21).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
        this.textLine(this.step === GuideStep.Ready ? '轻触屏幕，开始体验' : '安装、管理和续期，都在这台设备上完成。')
      }.width('100%').padding({ top: Math.max(56, this.viewHeight * 0.23), bottom: 24 })
    } else {
      Stack() { this.surface(); this.illustration() }.width(56).height(56).margin({ top: 6 })
      Text(titles[this.step]).fontSize(26).fontWeight(FontWeight.Bold).fontColor(this.colors().text).textAlign(TextAlign.Center)
      if (this.step === GuideStep.Credits) { this.textLine('感谢这些开源项目与贡献者，轻触可访问项目。') }
      if (this.step === GuideStep.Tutorial) { this.textLine('在文件管理中打开 HAP，按系统提示选择默认打开方式。') }
      if (this.step === GuideStep.Prepare) { this.textLine('准备好签名和本机连接，就可以安装应用了。') }
      if (deviceInfo.sdkApiVersion >= 26 && this.supported) {
        Column() { this.detailPanel() }.width('100%').borderRadius(26)
          .backgroundColor(this.dark() ? '#50233048' : '#70FFFFFF').systemMaterial(StoreMaterial.dock('adaptive', this.dark()))
      } else {
        Column() { this.detailPanel() }.width('100%').borderRadius(26).backgroundBlurStyle(BlurStyle.Thin)
          .backgroundColor(this.dark() ? '#99233048' : '#AAFFFFFF')
      }
    }
  }
  build() {
    Stack() {
      Canvas(this.lights.canvas).width('100%').height('100%').hitTestBehavior(HitTestMode.None)
        .onReady(() => { this.lights.ready = true; if (this.shown && this.active && this.owner === this.own) this.lights.start(); })

      if (this.active) {
        Column() {
          Scroll(this.scroll) {
            Column({ space: 12 }) {
              this.content()
              if (this.message) { Text(this.message).fontSize(14).fontColor(this.colors().danger).textAlign(TextAlign.Center) }
            }.width('100%').opacity(this.reveal).translate({ y: (1 - this.reveal) * 18 })
          }.layoutWeight(1).width('100%').scrollBar(BarState.Auto).align(Alignment.Top)
          if (!this.hero()) {
            Row({ space: 6 }) {
              ForEach([1, 2, 3, 4, 5, 6, 7], (id: number) => {
                if (id !== GuideStep.Verify || this.account?.realNameVerified === false) {
                  Row().width(this.step === id ? 18 : 6).height(6).borderRadius(3)
                    .backgroundColor(this.step === id ? this.colors().accent : this.colors().textTertiary)
                    .opacity(this.step === id ? 1 : 0.38)
                }
              })
            }.margin({ top: 10, bottom: 20 })
          }
          if (this.step !== GuideStep.Ready || this.work) {
            // Reserve the optional second row even when only the primary action is visible.
            Column({ space: 6 }) {
              this.actions()
            }.width('100%').constraintSize({ maxWidth: 380 }).height(52 + 6 + 44).justifyContent(FlexAlign.Start)
          }
        }.height('100%').width(Math.min(556, this.viewWidth))
          .padding({ top: this.safe.top + 16, bottom: this.safe.bottom + (this.viewHeight < 520 ? 8 : 30),
            left: 22 + this.safe.left, right: 22 + this.safe.right })
      }
    }.height('100%').width('100%').backgroundColor(this.colors().bg)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM, LayoutSafeAreaEdge.START, LayoutSafeAreaEdge.END])
      .onAreaChange((_old: Area, area: Area) => {
        this.viewWidth = Number(area.width); this.viewHeight = Number(area.height); this.paint();
      })
      .onClick((event: ClickEvent) => this.finish(event.x, event.y))
  }
}
