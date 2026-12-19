import { Palette } from '../theme/Palette';
import { PermissionReport } from '../installer/PermissionReport';

@Component
export struct PermissionCard {
  @Prop report: PermissionReport = new PermissionReport();
  @Prop dark: boolean = false;
  @Prop desktop: boolean = false;

  private ink(): string { return this.desktop ? Palette.forMode(this.dark).text : this.dark ? '#EBEBEB' : '#191919'; }
  private sub(): string { return this.desktop ? Palette.forMode(this.dark).textSecondary : this.dark ? '#BDBDBD' : '#626569'; }
  private cardBackground(): string { return this.desktop ? Palette.forMode(this.dark).fill : this.dark ? '#191919' : '#FFFFFF'; }
  build() {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.lock_fill')).fontSize(18).fontColor([this.ink()])
        Text('应用权限').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.ink()).layoutWeight(1)
        if (this.desktop) {
          Text(this.report.summary).fontSize(14).fontColor(this.sub()).constraintSize({ maxWidth: '48%' })
        } else {
          Text(this.report.summary).fontSize(14).fontColor(this.sub())
        }
        if (this.report.entries.length) {
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(12).fontColor([this.sub()])
        }
      }.width('100%')
      if (this.report.difference) {
        Text(this.report.difference).fontSize(14).fontColor(this.sub())
      }
    }.width('100%').padding(16).alignItems(HorizontalAlign.Start).borderRadius(this.desktop ? 16 : 20).backgroundColor(this.cardBackground())
      .focusable(this.desktop && this.report.entries.length > 0)
      .hoverEffect(this.desktop && this.report.entries.length > 0 ? HoverEffect.Highlight : HoverEffect.Auto)
      .onClick(() => {
        if (this.report.entries.length) {
          this.getUIContext().getRouter().pushUrl({ url: 'pages/Permissions',
            params: { entries: this.report.entries, dark: this.dark } });
        }
      })
  }
}
