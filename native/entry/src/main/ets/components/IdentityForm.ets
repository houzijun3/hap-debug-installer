import { common } from '@kit.AbilityKit';
import { IdentityTransfer } from '../data/IdentityTransfer';
import { Palette } from '../theme/Palette';

@Component
export struct IdentityForm {
  @Prop importing: boolean = true;
  @Prop dark: boolean = false;
  done: () => void = () => {};
  @State private password: string = '';
  @State private repeat: string = '';
  @State private busy: boolean = false;
  @State private message: string = '';
  private colors(): Palette { return Palette.forMode(this.dark); }
  aboutToDisappear(): void { this.password = ''; this.repeat = ''; }

  private async transfer(): Promise<void> {
    if (this.busy) return;
    if (this.password.length < 12 || !this.password.trim()) { this.message = '请输入至少 12 位迁移密码'; return; }
    if (!this.importing && this.repeat !== this.password) { this.message = '两次输入的密码不一致'; return; }
    this.busy = true;
    this.message = '';
    const ui = this.getUIContext();
    try {
      await IdentityTransfer.run(ui.getHostContext() as common.UIAbilityContext, ui, this.password, this.importing);
      ui.getPromptAction().showToast({ message: this.importing ? '已导入签名身份' : '已导出并核验备份' });
      this.done();
    } catch (error) {
      this.message = String(error).replace(/^Error: /, '');
    } finally {
      this.busy = false;
      this.password = '';
      this.repeat = '';
    }
  }

  build() {
    Column({ space: 12 }) {
      Text(this.importing ? '输入迁移密码，选择主设备导出的签名身份文件。' :
        '备份包含签名私钥。请设置至少 12 位迁移密码，并与文件分开保管。')
        .width('100%').fontColor(this.colors().textBody).fontSize(15)
      TextInput({ text: this.password, placeholder: '迁移密码' }).type(InputType.Password)
        .maxLength(128).enabled(!this.busy).onChange((text: string) => { this.password = text; })
      if (!this.importing) {
        TextInput({ text: this.repeat, placeholder: '确认迁移密码' }).type(InputType.Password)
          .maxLength(128).enabled(!this.busy).onChange((text: string) => { this.repeat = text; })
      }
      if (this.message) {
        Text(this.message).fontSize(14).fontColor(this.colors().danger).width('100%')
      }
      Button(this.busy ? '正在核对' : this.importing ? '选择签名身份文件' : '加密并保存')
        .width('100%').height(48).backgroundColor(this.colors().accent).fontColor(this.colors().onAccent)
        .enabled(!this.busy).onClick(() => { this.transfer(); })
    }.width('100%').padding(18).borderRadius(22).backgroundColor(this.colors().surface)
  }
}
