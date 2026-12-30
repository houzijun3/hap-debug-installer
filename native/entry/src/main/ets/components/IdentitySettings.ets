import { common } from '@kit.AbilityKit';
import { Palette } from '../theme/Palette';
import { IdentityManagement, ManagementState } from '../data/IdentityManagement';
import { IdentitySyncService } from '../data/IdentitySyncService';
import { randomId } from '../data/WebDavIdentityBackup';
import { InstallerSetup } from '../installer/InstallerSetup';
import { RotationCertificate } from '../data/SigningIdentity';
import { localDate } from '../data/LocalDate';

@Component
export struct IdentitySettings {
  @Prop dark: boolean = false;
  @Prop management: boolean = false;
  @Prop guide: boolean = false;
  done: () => void = () => {};
  openManagement: () => void = () => {};
  @State private model: ManagementState = new ManagementState();
  @State private login: string = '';
  @State private password: string = '';
  @State private repeat: string = '';
  @State private code: string = '';
  @State private message: string = '';
  @State private busy: boolean = false;
  @State private davEnabled: boolean = false;
  @State private automatic: boolean = true;
  @State private failed: boolean = false;
  @State private candidates: RotationCertificate[] = [];
  private colors(): Palette { return Palette.forMode(this.dark); }
  private ctx(): common.UIAbilityContext { return this.getUIContext().getHostContext() as common.UIAbilityContext; }
  aboutToAppear(): void { this.load(); }
  aboutToDisappear(): void { this.clear(); }
  private clear(): void { this.login = ''; this.password = ''; this.repeat = ''; this.code = ''; }

  private async load(): Promise<void> {
    try {
      this.model = await IdentityManagement.state(this.ctx());
      this.davEnabled = this.model.config.enabled || this.guide;
      this.automatic = this.model.config.automatic;
    } catch (_) { this.message = '请先核对华为账号'; }
  }

  private async confirm(action: string, token: string, recovery: string): Promise<boolean> {
    const title = action === 'disable' ? '关闭管理权协调？' : action === 'transfer' ? '转移管理权？' :
      action === 'receive' ? '接收管理权？' : action === 'recover' ? '接管主设备？' :
        action === 'bind' ? '设置自动轮换证书？' : '请单独保存恢复码';
    const body = token ? '核对新设备的接管码：' + token + '。确认后本机将转为共享设备。' :
      recovery ? '新恢复码：\n' + recovery + '\n\n请抄录并单独保管。确认后原恢复码失效。' :
        action === 'disable' ? '关闭后，主设备丢失时将无法自动接管。' :
          action === 'bind' ? '续签时仅替换所选证书。' : '本机将负责管理和轮换调试证书。';
    const result = await this.getUIContext().getPromptAction().showDialog({ title, message: body,
      buttons: [{ text: '取消', color: this.colors().textSecondary },
        { text: recovery ? '已保存，继续' : '确认', color: this.colors().accent }] });
    return result.index === 1;
  }

  private async act(action: string, selected?: RotationCertificate): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.message = '';
    this.failed = false;
    try {
      if (action === 'choose') {
        this.candidates = await IdentityManagement.certificates(this.ctx());
        return;
      }
      if (action === 'configure' && this.davEnabled && this.password !== this.repeat) throw new Error('两次输入的密码不一致');
      if (action === 'configure' && !this.davEnabled && !await this.confirmOff()) return;
      if (['receive', 'fileRequest', 'resume'].includes(action) || (action === 'transfer' && !this.model.coordinated)) {
        if (this.password.length < 12) throw new Error('请输入至少 12 位交接密码');
      }
      if (action === 'configure') {
        this.model.config.enabled = this.davEnabled;
        this.model.config.automatic = this.automatic;
      }
      const recovery = ['enable', 'renew', 'recover'].includes(action) ? await randomId() : '';
      this.message = await IdentityManagement.execute(this.getUIContext(), this.model, action, this.login,
        this.password, this.code, recovery, (token: string) => this.confirm(action, token, recovery), selected);
      this.candidates = [];
      this.clear();
      await this.load();
      if (action === 'restore') {
        if (!this.guide) InstallerSetup.resume(this.ctx(), true).catch(() => {});
        this.done();
      }
    } catch (error) {
      this.failed = true;
      const msg = String(error).replace(/^Error: /, '');
      this.message = /^[\u4e00-\u9fff]/.test(msg) && msg.length <= 48 ? msg : IdentitySyncService.describe(error as Object);
    } finally { this.busy = false; }
  }

  private async confirmOff(): Promise<boolean> {
    return (await this.getUIContext().getPromptAction().showDialog({ title: '关闭 WebDAV？',
      message: '本机将清除服务器设置和保存的密码。远程文件会保留。',
      buttons: [{ text: '取消', color: this.colors().textSecondary }, { text: '关闭', color: this.colors().danger }] })).index === 1;
  }

  @Builder private button(title: string, action: string) {
    Button(title, { type: ButtonType.Normal }).fontSize(16).width('100%').constraintSize({ minHeight: 48 })
      .padding(10).fontColor(this.colors().accent).backgroundColor(this.colors().surface).borderRadius(16)
      .onClick(() => { this.act(action); })
  }
  @Builder private caption(label: string) {
    Text(label).fontColor(this.colors().textSecondary).fontSize(14).width('100%').padding({ left: 10, right: 10 })
  }
  @Builder private toggle(title: string, on: boolean, change: (value: boolean) => void) {
    Row({ space: 12 }) {
      Text(title).fontSize(16).fontColor(this.colors().text).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: on }).selectedColor(this.colors().accent).onChange(change)
    }.width('100%').padding(14).borderRadius(18).backgroundColor(this.colors().surface)
  }
  @Builder private webdav() {
    if (!this.guide) { this.toggle('启用 WebDAV', this.davEnabled, (on: boolean) => { this.davEnabled = on; }) }
    if (this.davEnabled) {
      this.caption('服务器 · 请使用已有目录')
      Column({ space: 10 }) {
        TextInput({ text: this.model.config.server, placeholder: 'HTTPS 服务器地址' })
          .onChange((text: string) => { this.model.config.server = text; })
        TextInput({ text: this.model.config.username, placeholder: '用户名' })
          .onChange((text: string) => { this.model.config.username = text; })
        TextInput({ text: this.login, placeholder: this.model.config.enabled ? '登录密码（留空沿用）' : '登录密码或应用专用密码' })
          .type(InputType.Password).onChange((text: string) => { this.login = text; })
        TextInput({ text: this.model.config.directory, placeholder: '远程目录' })
          .onChange((text: string) => { this.model.config.directory = text; })
      }.padding(14).borderRadius(20).backgroundColor(this.colors().surface)
      this.caption('备份密码 · 单独保管，用于恢复签名身份')
      Column({ space: 10 }) {
        TextInput({ text: this.password, placeholder: this.model.config.enabled ? '备份密码（留空沿用）' : '备份密码，至少 12 位' })
          .type(InputType.Password).maxLength(128).onChange((text: string) => { this.password = text; })
        TextInput({ text: this.repeat, placeholder: '确认备份密码' })
          .type(InputType.Password).maxLength(128).onChange((text: string) => { this.repeat = text; })
      }.padding(14).borderRadius(20).backgroundColor(this.colors().surface)
      this.toggle('自动同步', this.automatic, (on: boolean) => { this.automatic = on; })
      this.button('测试连接并保存', 'configure')
      if (this.model.config.enabled && this.model.config.username) {
        if (this.model.config.writable && this.model.role === '主设备' && !this.guide) {
          this.button('立即备份', 'backup')
          Button('主设备管理权协调').width('100%').height(48).fontColor(this.colors().accent)
            .backgroundColor(this.colors().surface).onClick(this.openManagement)
        }
        this.button('恢复签名身份', 'restore')
        if (!this.model.config.writable) { this.caption('仅支持恢复') }
      }
    } else if (this.model.config.enabled) {
      this.button('清除本机 WebDAV 设置', 'configure')
    }
  }
  @Builder private owner() {
    Column({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(34).fontColor([this.colors().accent])
      Text(this.model.role).fontSize(20).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
      Text(this.model.coordinated ? '已启用管理权协调' : this.model.config.writable ? 'WebDAV 已连接' : '本地交接')
        .fontColor(this.colors().textSecondary).fontSize(14)
    }.width('100%').padding(20).borderRadius(22).backgroundColor(this.colors().surface)
    if (this.model.role === '主设备') {
      if (this.model.coordinated) {
        this.button('设置或更新恢复码', 'renew')
        this.button('关闭管理权协调', 'disable')
      } else if (this.model.config.writable) {
        this.button('启用协调并设置恢复码', 'enable')
      }
    } else if (this.model.role === '共享设备') {
      if (this.model.token) { this.caption('接管码：' + this.model.token) }
      if (this.model.config.writable) {
        this.button('申请接管', 'request')
        this.button('核对接管结果', 'sync')
        this.caption('主设备已丢失')
        TextInput({ text: this.code, placeholder: '独立恢复码' }).type(InputType.Password)
          .onChange((value: string) => { this.code = value; })
        this.button('使用恢复码接管', 'recover')
      } else {
        this.caption('主设备丢失时，请先连接已登记的 WebDAV。未登记时可继续使用有效证书，换证需找回主设备。')
      }
    }
    if (this.model.role === '身份待核对') {
      this.button('选择自动轮换证书', 'choose')
      ForEach(this.candidates, (item: RotationCertificate) => {
        Button({ type: ButtonType.Normal }) {
          Column({ space: 6 }) {
            Text(item.name).fontSize(16).fontColor(this.colors().text).width('100%')
            Text(item.expiry ? '有效期至 ' + localDate(item.expiry * 1000) : '有效期待核对')
              .fontSize(13).fontColor(this.colors().textSecondary).width('100%')
          }.padding(16).width('100%').alignItems(HorizontalAlign.Start)
        }.width('100%').backgroundColor(this.colors().surface).borderRadius(18)
          .onClick(() => { this.act('bind', item); })
      }, (item: RotationCertificate) => item.id)
    }
    if (this.model.role === '管理权待核对') { this.button('重新核对管理权', 'sync') }
    if (!this.model.coordinated && ['主设备', '共享设备'].includes(this.model.role)) {
      this.caption('文件交接 · 两台设备使用相同的交接密码')
      TextInput({ text: this.password, placeholder: '交接密码，至少 12 位' }).type(InputType.Password)
        .maxLength(128).onChange((value: string) => { this.password = value; })
      if (this.model.role === '共享设备') {
        this.button('导出接管请求', 'fileRequest')
        this.button('接收管理权', 'receive')
        if (this.model.unfinished) { this.button('重新导出交接文件', 'resume') }
      }
    }
    if (this.model.role === '主设备') { this.button('转移管理权', 'transfer') }
  }

  build() {
    Column({ space: 12 }) {
      if (this.management) { this.owner() } else { this.webdav() }
      if (this.busy) { LoadingProgress().width(28).height(28).color(this.colors().accent) }
      if (this.message) {
        Text(this.message).fontColor(this.failed ? this.colors().danger : this.colors().brand).fontSize(15)
      }
    }.width('100%').enabled(!this.busy)
  }
}
