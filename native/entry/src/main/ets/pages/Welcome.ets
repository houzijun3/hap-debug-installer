import { IdentitySettings } from '../components/IdentitySettings';
import { IdentityForm } from '../components/IdentityForm';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { KeyCode } from '@kit.InputKit';
import { localDate } from '../data/LocalDate';
import { GuideLayout } from '../theme/GuideLayout';
import { common } from '@kit.AbilityKit';
import { Motion } from '../theme/Motion';
import { window } from '@kit.ArkUI';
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
import { GuideLights } from '../theme/GuideLights';
import { Palette } from '../theme/Palette';
import { PRIVACY, PrivacySection } from './PrivacyText';

const titles: Map<GuideStep, string> = new Map<GuideStep, string>([
  [GuideStep.Privacy, '隐私声明'], [GuideStep.Login, '登录华为账号'],
  [GuideStep.Verify, '开发者认证'], [GuideStep.Prepare, '准备签名'],
  [GuideStep.Retain, '自动续期'], [GuideStep.Tutorial, '打开，即可安装']
]);
const demo: string[] = ['找到 HAP 文件', '轻触安装包', '选择打开方式', '选择 HAP调测安装器', '检查通过，点击安装', '安装完成'];
const frames: Resource[] = [
  $r('app.media.guide_0'), $r('app.media.guide_1'), $r('app.media.guide_2'),
  $r('app.media.guide_3'), $r('app.media.guide_4'), $r('app.media.guide_5')
];

@Component
struct PreparationRow {
  title: string = '';
  @Prop value: string = '';
  @Prop done: boolean = false;
  @Prop pending: boolean = false;
  @Prop reduced: boolean = false;
  @Prop dark: boolean = false;
  build() {
    Row({ space: 14 }) {
      Stack() {
        if (this.done) { Image($r('app.media.install_ok')).width(26).height(26).transition(Motion.appear(this.reduced, 0, 0.76)) }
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
  @State private badge: number = 1;
  @State private card: number = 1;
  @State private stepShift: number = 0;
  @State private demoReveal: number = 1;
  @State private actionPressed: boolean = false;
  private introduced: boolean = false;
  @State private leaving: boolean = false;
  @State private retain: boolean = false;
  private savedRetention: boolean = false;
  @State private reduced: boolean = false;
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
  private preparationPending: boolean = false;
  private ctx(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  @State private recoverySource: string = '';
  @State private importingIdentity: boolean = false;
  private dark(): boolean { return this.mode === 2 || (this.mode === 0 && this.systemDark); }
  private colors(): Palette { return Palette.forMode(this.dark()); }
  private hero(): boolean { return this.step === GuideStep.Welcome || this.step === GuideStep.Ready; }
  private layout(): GuideLayout {
    return new GuideLayout(this.viewWidth - this.safe.left - this.safe.right,
      this.viewHeight, this.safe.top, this.safe.bottom);
  }
  private tile(): string { return this.dark() ? '#1AB9D7FF' : '#80FFFFFF'; }
  private ink(): string { return this.dark() ? '#F5F7FF' : '#10131B'; }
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
    if (reduce) {
      this.resetMotion();
      if (this.leaving && this.shown && this.active && this.owner === this.own) { this.enter(); return; }
    }
    if (this.shown && !this.routing && this.active && this.owner === this.own) { this.lights.start(); this.tutorial(); }
  };
  aboutToAppear(): void {
    this.own = this.ctx().abilityInfo.name;
    const options = this.getUIContext().getRouter().getParams() as GuideOptions;
    this.replay = options?.replay === true && this.own === 'EntryAbility' && FirstRun.complete(this.ctx());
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
      this.preparationPending = this.step === GuideStep.Prepare;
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
    else {
      if (!this.introduced) this.introduce(0);
      this.tutorial();
    }
    if (checkpoint >= GuideStep.Login && !this.account) this.restore(checkpoint);
    else this.startPreparation();
  }
  private stop(): void {
    this.lights.stop(); clearInterval(this.demoTimer); this.demoTimer = -1;
    clearTimeout(this.exitTimer); this.exitTimer = -1;
    if (!this.leaving) this.resetMotion();
  }
  onPageHide(): void { this.shown = false; this.frame.stop(); this.stop(); }
  aboutToDisappear(): void {
    this.generation++; this.preparationPending = false; this.onPageHide();
    try { accessibility.offAnimationReduceStateChange(this.motion); } catch (_) {}
  }
  private resetMotion(): void {
    this.badge = 1; this.reveal = 1; this.card = 1; this.stepShift = 0; this.demoReveal = 1;
    this.actionPressed = false;
  }
  private introduce(direction: number): void {
    this.introduced = true;
    if (this.reduced || !this.shown || !this.active || this.owner !== this.own) {
      this.resetMotion(); return;
    }
    this.reveal = 0; this.badge = 0; this.card = 0; this.stepShift = direction;
    const ui = this.getUIContext();
    ui.animateTo(Motion.spring(false), () => { this.badge = 1; });
    ui.animateTo(Motion.ease(direction < 0 ? Motion.pop : Motion.guideTitle, false, 24),
      () => { this.reveal = 1; this.stepShift = 0; });
    ui.animateTo(Motion.ease(Motion.guideContent, false, 76), () => { this.card = 1; });
  }
  private selectDemo(index: number): void {
    if (this.demoStep === index) return;
    this.demoStep = index;
    if (this.reduced) return;
    this.demoReveal = 0;
    this.getUIContext().animateTo(Motion.ease(Motion.guideItem, false), () => { this.demoReveal = 1; });
  }
  private tutorial(): void {
    clearInterval(this.demoTimer); this.demoTimer = -1;
    if (this.step !== GuideStep.Tutorial || this.reduced || !this.shown || !this.active || this.owner !== this.own) return;
    this.demoTimer = setInterval(() => {
      this.selectDemo((this.demoStep + 1) % demo.length);
    }, 1750);
  }
  private show(step: GuideStep): void {
    const wasPanel = !this.hero();
    const direction = step === this.step ? 0 : step > this.step ? 1 : -1;
    if (step !== this.step) {
      if (this.step === GuideStep.Prepare) {
        this.generation++; this.work = ''; this.importingIdentity = false; this.recoverySource = '';
      }
      this.preparationPending = step === GuideStep.Prepare;
    }
    this.message = ''; this.step = step; this.readyAt = Date.now(); this.lights.hero = this.hero(); this.lights.draw();
    this.demoStep = 0; this.tutorial();
    if (step === GuideStep.Retain) {
      this.savedRetention = InstallationHistory.defaultRetention(this.ctx());
      this.retain = this.savedRetention;
    }
    if (wasPanel && this.shown && !this.hero()) this.scroll.scrollEdge(Edge.Top);
    if (direction || !this.introduced) this.introduce(direction);
    this.startPreparation();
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
    } finally {
      if (token === this.generation) {
        this.work = '';
        this.startPreparation();
      }
    }
  }
  private startPreparation(): void {
    if (!this.preparationPending || this.step !== GuideStep.Prepare || this.importingIdentity ||
      !this.shown || !this.active || this.owner !== this.own || this.leaving || this.routing ||
      this.work || this.message || !this.account) return;
    this.preparationPending = false;
    if (this.certificate && this.linked) return;
    this.run('正在准备', async (token: number) => { await this.prepare(token); });
  }
  private identityImported(): void {
    if (this.step !== GuideStep.Prepare || !this.importingIdentity || !this.active || this.owner !== this.own) return;
    this.importingIdentity = false; this.certificate = ''; this.linked = false; this.message = '';
    this.preparationPending = true;
    this.startPreparation();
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
    if (token !== this.generation || this.step !== GuideStep.Prepare || !this.active || this.owner !== this.own) return;
    this.preparationPending = false;
    const context = this.ctx();
    if (!this.account) { this.go(GuideStep.Login); return; }
    if (!this.certificate) {
      this.work = '正在核对签名身份';
      const identity = await SigningIdentityRecovery.ensureForInstall(context, this.account);
      if (token !== this.generation) return;
      this.certificate = identity.certExpiry > 0 ? '有效至 ' + localDate(identity.certExpiry * 1000) : '签名身份已就绪';
    }
    this.work = '正在连接本机'; this.linked = false;
    await InstallerSetup.connect(context, this.port.trim());
    if (token === this.generation) this.linked = true;
  }
  private openVerification(): void {
    this.returning = true;
    this.ctx().startAbility({ action: 'ohos.want.action.viewData', uri: 'https://developer.huawei.com/consumer/cn/console' }).catch(() => {
      this.returning = false; this.message = '无法打开网页，请检查浏览器设置。';
    });
  }
  private keep(enabled: boolean): void {
    this.run('正在保存', async (token: number) => {
      if (this.savedRetention !== enabled) {
        await InstallationHistory.setDefaultRetention(this.ctx(), enabled);
        if (token !== this.generation) return;
        this.savedRetention = enabled;
      }
      if (token === this.generation) this.go(GuideStep.Tutorial);
    });
  }
  private enter(): void {
    if (!this.shown || this.routing || this.owner !== this.own) return;
    this.routing = true;
    this.stop();
    const context = this.ctx();
    const external = this.own === 'InstallAbility';
    if (!InstallerRuntime.visible(context)) InstallerRuntime.foreground(context);
    AppStorage.setOrCreate<boolean>('guideReveal', !external && !this.reduced);
    if (this.replay) { this.getUIContext().getRouter().back(); return; }
    this.getUIContext().getRouter().replaceUrl({ url: external ? 'pages/Installer' : 'pages/Index' })
      .then(() => { if (!external && InstallerRuntime.visible(context)) InstallerSetup.resume(context); })
      .catch(() => { this.routing = false; this.leaving = false; this.step = GuideStep.Ready; this.lights.resetBurst(); this.resetMotion(); if (this.shown && this.owner === this.own) this.lights.start(); this.message = '页面未能打开，请轻触重试。'; });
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
    this.exitTimer = setTimeout(() => {
      if (this.shown && this.active && this.owner === this.own) this.enter();
    }, Motion.burst);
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
  @Builder private action(label: string, click: () => void) {
    Button(label).width('100%').height(this.layout().button).borderRadius(30)
      .fontSize(17).fontWeight(FontWeight.Medium).fontColor('#FFFFFF').backgroundColor('#0A59F7')
      .shadow({ radius: 16, color: '#1820304F', offsetY: 8 })
      .scale({ x: this.actionPressed ? 0.975 : 1, y: this.actionPressed ? 0.975 : 1 })
      .animation(Motion.ease(120, this.reduced))
      .clickEffect(Motion.press(this.reduced)).onTouch((event: TouchEvent) => {
        if (this.reduced) return;
        if (event.type === TouchType.Down) this.actionPressed = true;
        else if (event.type === TouchType.Up || event.type === TouchType.Cancel) this.actionPressed = false;
      }).onClick(() => { this.actionPressed = false; click(); })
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
      }.height(this.layout().button)
    } else if (this.step === GuideStep.Welcome) {
      this.action('开始使用', () => this.go(GuideStep.Privacy))
    } else if (this.step === GuideStep.Privacy) {
      this.action(this.replay ? '继续' : '同意并继续', () => {
        this.go(GuideStep.Login);
        if (this.step === GuideStep.Login) this.restore(this.step);
      })
      if (this.replay) { this.secondary('返回我的', () => { this.getUIContext().getRouter().back(); }) }
      else { this.secondary('不同意并退出', () => { this.ctx().terminateSelf().catch(() => {}); }) }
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
      this.action('前往认证', () => this.openVerification())
      this.secondary('暂不升级', () => this.go(GuideStep.Prepare))
    } else if (this.step === GuideStep.Prepare) {
      if (this.importingIdentity) {
        this.secondary('返回准备签名', () => { this.importingIdentity = false; })
      } else if (this.linked && this.certificate) {
        this.action('下一步', () => this.go(GuideStep.Retain))
      } else {
        this.action(this.certificate ? '重新连接' : '重试', () => {
          this.run('正在准备', async (token: number) => { await this.prepare(token); });
        })
        if (!this.certificate && !this.work) {
          this.secondary('已有签名身份', () => {
            this.preparationPending = false; this.recoverySource = ''; this.importingIdentity = true; this.message = '';
          })
        }
        if (this.message && this.certificate && !DeviceEnvironment.desktop()) {
          this.secondary('打开无线调试设置', () => {
            new HdcDeviceBridge(this.ctx()).openWirelessSettings().catch(() => { this.message = '请在系统设置的开发者选项中开启无线调试。'; });
          })
        }
      }
    } else if (this.step === GuideStep.Retain) {
      this.action('继续', () => this.keep(this.retain))
    } else if (this.step === GuideStep.Tutorial) {
      this.action('继续', () => this.go(GuideStep.Ready))
    } else if (this.step === GuideStep.Ready) {
      this.action('立即体验', () => this.finish(this.viewWidth / 2, this.viewHeight - this.layout().bottom))
    }
  }
  private artwork(): Resource {
    if (this.step === GuideStep.Login) return DeviceEnvironment.desktop() ? $r('app.media.guide_login_pc') : $r('app.media.guide_login');
    if (this.step === GuideStep.Verify) return $r('app.media.guide_verify');
    if (this.step === GuideStep.Prepare) return DeviceEnvironment.desktop() ? $r('app.media.guide_prepare_pc') : $r('app.media.guide_prepare');
    if (this.step === GuideStep.Retain) return $r('app.media.guide_renew');
    return frames[this.demoStep];
  }
  private imageHeight(): number {
    if (this.step === GuideStep.Prepare) return this.layout().illustration(192);
    if (this.step === GuideStep.Retain || this.step === GuideStep.Tutorial) return this.layout().illustration(202);
    return this.layout().illustration(108);
  }
  @Builder private illustration() {
    Image(this.artwork()).width(this.layout().horizontal ? '39%' : '100%').height(this.imageHeight())
      .objectFit(ImageFit.Contain).interpolation(ImageInterpolation.High)
      .scale({ x: 0.85 + this.badge * 0.10 + this.demoReveal * 0.05, y: 0.85 + this.badge * 0.10 + this.demoReveal * 0.05 })
      .opacity(0.6 + this.demoReveal * 0.4)
      .transition(Motion.appear(this.reduced, 36, 0.94))
      .focusable(this.step === GuideStep.Tutorial)
      .accessibilityLevel(this.step === GuideStep.Tutorial ? 'yes' : 'no')
      .accessibilityText(demo[this.demoStep] + '，点击查看下一步')
      .onClick(() => {
        if (this.step === GuideStep.Tutorial) {
          this.selectDemo((this.demoStep + 1) % demo.length);
          this.tutorial();
        }
      })
  }
  @Builder private paragraph(value: string) {
    Text(value).fontSize(this.layout().compact ? 15 : 17).lineHeight(this.layout().compact ? '22fp' : '26fp')
      .width('100%').fontColor(this.ink()).textAlign(TextAlign.Start)
  }
  @Builder private privacy() {
    ForEach(PRIVACY, (section: PrivacySection) => {
      Column({ space: 6 }) {
        Text(section.title).fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.ink())
        Text(section.text + (section.choice ?
          (this.replay ? '重看时可随时返回。' : '不同意将退出向导。') : ''))
          .fontSize(14).lineHeight('21fp').fontColor(this.colors().textBody)
      }.width('100%').alignItems(HorizontalAlign.Start).padding(15).borderRadius(20).backgroundColor(this.tile())
        .transition(Motion.appear(this.reduced, 40, 0.98))
    }, (section: PrivacySection) => section.title)
  }
  @Builder private preparation() {
    Column({ space: 12 }) {
      PreparationRow({ title: '调试证书', value: this.certificate || (this.work ? '正在核对' : '等待准备'),
        done: !!this.certificate, pending: !!this.work && !this.certificate, reduced: this.reduced, dark: this.dark() })
      Divider().color(this.colors().borderStrong).opacity(0.45)
      PreparationRow({ title: '本机设备', value: this.linked ? '已连接' : this.work && this.certificate ? '正在连接本机' :
        this.certificate ? '等待重连' : '等待连接',
        done: this.linked, pending: !!this.work && !!this.certificate, reduced: this.reduced, dark: this.dark() })
    }.width('100%').padding(14).backgroundColor(this.tile()).borderRadius(20)
      .transition(Motion.appear(this.reduced, 40, 0.98))
    if (this.certificate && !this.linked && !this.work) {
      Column({ space: 12 }) {
        Text(DeviceEnvironment.desktop() ? '在开发者选项中开启本机调试，按系统提示授权。可填写本机显示的端口后重新连接。' :
          '在「设置 → 系统和更新 → 开发者选项」中开启无线调试，按提示确认授权。可填写本机显示的端口后重新连接。')
          .fontSize(15).lineHeight('22fp').fontColor(this.colors().textBody)
        TextInput({ placeholder: '本机端口（可选）', text: this.port }).type(InputType.Number).maxLength(5)
          .onChange((port: string) => { this.port = port; })
      }.width('100%').padding(14).backgroundColor(this.tile()).borderRadius(20)
        .transition(Motion.appear(this.reduced, 80, 0.98))
    }
  }
  @Builder private info() {
    if (this.step === GuideStep.Login) {
      if (this.name) {
        Row({ space: 12 }) {
          if (this.avatar) { Image(this.avatar).width(48).height(48).borderRadius(24) }
          else { SymbolGlyph($r('sys.symbol.person_fill')).fontSize(34).fontColor([this.colors().accent]) }
          Column({ space: 4 }) {
            Text(this.name).fontSize(17).fontColor(this.ink())
            Text('已登录').fontSize(14).fontColor(this.colors().textBody)
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Image($r('app.media.install_ok')).width(24).height(24)
        }.width('100%').padding(14).borderRadius(20).backgroundColor(this.tile()).transition(Motion.appear(this.reduced))
      } else {
        this.paragraph('使用华为账号申请调试证书，为本机应用签名。')
      }
    } else if (this.step === GuideStep.Verify) {
      this.paragraph('完成开发者实名认证后，可延长调试有效期，减少续签次数。')
    } else if (this.step === GuideStep.Prepare) {
      if (this.importingIdentity) {
        if (this.recoverySource === 'dav') {
          IdentitySettings({ guide: true, dark: this.dark(), done: () => {
            this.identityImported();
          } })
        } else if (this.recoverySource === 'file') {
          IdentityForm({ importing: true, dark: this.dark(), done: () => {
            this.identityImported();
          } })
        } else {
          this.action('从文件导入', () => { this.recoverySource = 'file'; })
          this.secondary('从 WebDAV 恢复', () => { this.recoverySource = 'dav'; })
        }
      } else {
        this.preparation()
      }
    } else if (this.step === GuideStep.Retain) {
      this.paragraph('开启后，将保留原始安装包，在调试授权到期前自动续期。可随时在「我的」中关闭。')
      Row({ space: 10 }) {
        Text('自动续期').fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.ink()).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.retain }).selectedColor('#0A59F7').accessibilityText('自动续期')
          .enabled(!this.work).onChange((on: boolean) => { this.retain = on; })
      }.width('100%').padding({ left: 15, right: 12, top: 12, bottom: 12 }).borderRadius(20).backgroundColor(this.tile())
    } else if (this.step === GuideStep.Tutorial) {
      Text(demo[this.demoStep]).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.colors().accent)
        .opacity(this.demoReveal)
      this.paragraph('在文件管理中打开 HAP 文件，选择「HAP调测安装器」，检查通过后点击安装。')
    }
  }
  @Builder private errorText() {
    if (this.message) {
      Text(this.message).fontSize(14).fontColor(this.colors().danger).textAlign(TextAlign.Center)
    }
  }
  @Builder private bodyContent() {
    if (this.step === GuideStep.Privacy) {
      this.privacy()
    } else if (this.importingIdentity || this.message || (this.step === GuideStep.Prepare && this.certificate && !this.linked && !this.work)) {
      this.info()
    } else if (this.layout().horizontal) {
      Row({ space: 16 }) {
        this.illustration()
        Column({ space: 12 }) { this.info() }.layoutWeight(1)
      }.width('100%')
    } else {
      this.illustration()
      this.info()
    }
  }
  @Builder private sheet() {
    Column() {
      Text(titles.get(this.step) || '').fontSize(this.layout().compact ? 26 : Math.min(36, this.viewWidth * 0.088))
        .fontWeight(FontWeight.Bold).fontColor(this.ink()).textAlign(TextAlign.Center)
        .maxLines(2).minFontSize(18).maxFontSize(this.layout().compact ? 26 : Math.min(36, this.viewWidth * 0.088))
        .height(this.layout().heading).width('94%')
        .opacity(this.reveal).translate({ x: this.stepShift * 22 })
      Scroll(this.scroll) {
        Column({ space: this.layout().compact || this.step === GuideStep.Privacy ? 14 : 24 }) {
          this.errorText()
          this.bodyContent()
        }.width('100%').padding({ left: this.layout().inset, right: this.layout().inset, bottom: this.layout().inset })
          .opacity(this.card).translate({ x: this.stepShift * 22, y: (1 - this.card) * 10 })
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.None)
        .align(this.step === GuideStep.Privacy || this.message ? Alignment.Top : Alignment.Center)
    }.width('100%').height(this.layout().panel).borderRadius(this.layout().compact ? 28 : 38)
      .backgroundBlurStyle(BlurStyle.Thin).backgroundColor(this.dark() ? '#56142139' : '#36FFFFFF')
      .border({ color: this.dark() ? '#45E4EDFF' : '#DCFFFFFF', width: 1 })
      .clip(true).shadow({ radius: 20, color: this.dark() ? '#33010615' : '#14182D4E', offsetY: 10 })
      .transition(Motion.appear(this.reduced, 0, 0.97))
  }
  @Builder private brand() {
    Scroll() {
      Column({ space: this.layout().panel < 160 ? 8 : 20 }) {
        Image($r('app.media.app_icon')).width(this.layout().compact ? 76 : 104).aspectRatio(1)
          .borderRadius(this.layout().compact ? 18 : 24).shadow({ radius: 16, color: '#33275EE4', offsetY: 9 })
          .scale({ x: 0.82 + this.badge * 0.18, y: 0.82 + this.badge * 0.18 })
        Text('HAP调测安装器').fontSize(Math.min(36, this.viewWidth * 0.08)).fontWeight(FontWeight.Medium)
          .fontColor(this.ink()).textAlign(TextAlign.Center)
        this.errorText()
      }.width('100%').opacity(this.reveal).translate({ y: (1 - this.reveal) * 10 })
    }.width('100%').height(this.layout().panel).align(Alignment.Center).scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
  }
  build() {
    Stack() {
      Canvas(this.lights.canvas).width('100%').height('100%').hitTestBehavior(HitTestMode.None)
        .onReady(() => {
          this.lights.ready = true;
          if (this.shown && !this.routing && this.active && this.owner === this.own) this.lights.start();
        })
      if (this.active) {
        Column() {
          if (this.hero()) {
            this.brand()
          } else {
            this.sheet()
          }
          Column() {
            this.actions()
          }.width(Math.min(this.layout().width, Math.max(192, Math.min(268, this.viewWidth * 0.522))))
            .height(this.layout().button + 44).margin({ top: this.layout().gap }).opacity(this.leaving ? 0 : 1)
        }.height('100%').width(this.layout().width).padding({ top: this.layout().top })
          .translate({ x: (this.safe.left - this.safe.right) / 2 })
      }
    }.height('100%').width('100%')
      .linearGradient({ direction: GradientDirection.Bottom,
        colors: this.dark() ? [['#152D57', 0], ['#111D37', 0.56], ['#090E19', 1]] :
          [['#BFD8FF', 0], ['#DDE7F9', 0.53], ['#F1F3F9', 1]] })
      .expandSafeArea(DeviceEnvironment.desktop() ? [] : [SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .ignoreLayoutSafeArea(DeviceEnvironment.desktop() ? [] : [LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM, LayoutSafeAreaEdge.START, LayoutSafeAreaEdge.END])
      .onAreaChange((_old: Area, area: Area) => {
        this.viewWidth = Number(area.width); this.viewHeight = Number(area.height); this.paint();
      })
      .focusable(DeviceEnvironment.desktop() && this.step === GuideStep.Ready)
      .onKeyEvent((event: KeyEvent) => {
        if (!DeviceEnvironment.desktop() || event.type !== KeyType.Down) return;
        if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
          event.stopPropagation();
          if (!this.onBackPress()) this.getUIContext().getRouter().back();
        } else if (event.keyCode === KeyCode.KEYCODE_ENTER && this.step === GuideStep.Ready) {
          this.finish(this.viewWidth / 2, this.viewHeight / 2);
        }
      })
      .onClick((event: ClickEvent) => this.finish(event.x, event.y))
  }
}
