import { LengthMetrics } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { DeviceSupportDisplay } from '../data/DeviceSupportDisplay';
import { DetailField, DetailGroup, PackageDetails } from '../installer/PackageDetails';
import { InstallerLayout } from '../installer/InstallerLayout';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { Palette } from '../theme/Palette';
import { InstallerWindow } from '../theme/InstallerWindow';

// Mounted inside this installer window so the preview and icon stay with their owner.
@Component
export struct PackageDetailsPage {
  details: PackageDetails = new PackageDetails();
  title: string = '';
  pixels?: image.PixelMap;
  @Prop dark: boolean = false;
  @Prop layout: InstallerLayout = new InstallerLayout(360, 780);
  back: () => void = () => {};
  private current: string = '';

  aboutToAppear(): void {
    try { this.current = DeviceEnvironment.localType(); } catch (_) {}
  }

  private palette(): Palette { return Palette.forMode(this.dark); }
  private card(): string { return DeviceEnvironment.desktop() ? this.palette().surface : this.dark ? '#191919' : '#FFFFFF'; }
  private ink(): string { return DeviceEnvironment.desktop() ? this.palette().text : this.dark ? '#EBEBEB' : '#191919'; }
  private sub(): string { return DeviceEnvironment.desktop() ? this.palette().textSecondary : this.dark ? '#BDBDBD' : '#626569'; }
  private symbol(type: string): Resource {
    switch (type) {
      case 'phone': return $r('sys.symbol.rectangle_portrait');
      case 'tablet': return $r('sys.symbol.pad');
      case '2in1': return $r('sys.symbol.computer');
      case 'wearable': return $r('sys.symbol.watch');
      case 'tv': return $r('sys.symbol.smartscreen');
      case 'car': return $r('sys.symbol.car');
      default: return $r('sys.symbol.device_2');
    }
  }

  private async copy(value: string): Promise<void> {
    let message = '已复制';
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
      await pasteboard.getSystemPasteboard().setData(data);
    } catch (_) { message = '复制失败'; }
    try { this.getUIContext().getPromptAction().showToast({ message: message }); } catch (_) {}
  }

  @Builder private overview() {
    Column({ space: 16 }) {
      Row({ space: 14 }) {
        Image(this.pixels ?? $r('app.media.app_icon')).width(56).height(56).objectFit(ImageFit.Contain).borderRadius(12)
        Column({ space: 4 }) {
          Text(this.title).fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.ink())
            .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
          Text(this.details.version).fontSize(14).fontColor(this.sub())
            .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%')
      Divider().color(this.dark ? '#333333' : '#EDEEF0').strokeWidth(0.5)
      Text('支持终端').fontSize(14).fontColor(this.sub()).fontWeight(FontWeight.Medium)
      if (this.details.devices.length) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          ForEach(this.details.devices, (type: string) => {
            Row({ space: 5 }) {
              SymbolGlyph(this.symbol(type)).fontSize(19)
                .fontColor([type === this.current ? this.palette().accent : this.ink()])
              Text(DeviceSupportDisplay.labels([type])[0]).fontSize(14).flexShrink(1)
                .wordBreak(WordBreak.BREAK_ALL).fontColor(type === this.current ? this.palette().accent : this.ink())
            }.padding({ left: 10, right: 10, top: 8, bottom: 8 }).borderRadius(14)
              .constraintSize({ maxWidth: '100%' })
              .backgroundColor(type === this.current ? this.palette().accentSoft : this.dark ? '#282828' : '#F4F5F7')
          }, (type: string) => type)
        }.width('100%')
      } else {
        Text('未声明').fontSize(15).fontColor(this.ink())
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(this.card()).borderRadius(22)
  }

  @Builder private field(row: DetailField) {
    if (row.copy || row.value.length > 14 || this.layout.contentWidth < 320) {
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text(row.label).fontSize(14).fontColor(this.sub()).layoutWeight(1)
          if (row.copy) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(18).fontColor([this.palette().accent])
            }.width(40).height(40).backgroundColor(Color.Transparent).accessibilityText('复制' + row.label)
              .onClick(() => { this.copy(row.value); })
          }
        }.width('100%')
        Text(row.value).fontSize(15).fontColor(this.ink()).wordBreak(WordBreak.BREAK_ALL)
          .copyOption(CopyOptions.LocalDevice).width('100%')
      }.width('100%').padding({ top: row.copy ? 4 : 14, bottom: 14 })
    } else {
      Row({ space: 12 }) {
        Text(row.label).fontSize(15).fontColor(this.sub()).constraintSize({ maxWidth: '46%' })
        Text(row.value).fontSize(15).fontColor(this.ink()).layoutWeight(1).textAlign(TextAlign.End)
          .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
      }.width('100%').padding({ top: 14, bottom: 14 })
    }
  }

  @Builder private section(group: DetailGroup) {
    Column({ space: 8 }) {
      Text(group.title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.sub()).margin({ left: 12 })
      Column() {
        ForEach(group.rows, (row: DetailField, index: number) => {
          if (index > 0) {
            Divider().strokeWidth(0.5).color(this.dark ? '#333333' : '#EDEEF0')
          }
          this.field(row)
        }, (row: DetailField) => row.label)
      }.width('100%').padding({ left: 16, right: 16 }).borderRadius(22).backgroundColor(this.card())
    }.alignItems(HorizontalAlign.Start).width('100%')
  }

  build() {
    Column() {
      Row({ space: 14 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(21).fontColor([this.ink()])
        }.width(44).height(44).backgroundColor(this.card()).accessibilityText('返回').defaultFocus(true)
          .onClick(this.back)
        Text('安装包详情').fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.ink()).layoutWeight(1)
      }.width('100%').constraintSize({ maxWidth: 640 }).padding({ top: 8, bottom: 16 })
      List({ space: 16 }) {
        ListItem() { this.overview() }
        ForEach(this.details.groups, (group: DetailGroup) => {
          ListItem() { this.section(group) }
        }, (group: DetailGroup) => group.title)
      }.width('100%').constraintSize({ maxWidth: 640 }).layoutWeight(1).scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.None).contentEndOffset(16)
    }.padding({ top: this.layout.topInset, bottom: this.layout.bottomInset,
      left: this.layout.left + 16, right: this.layout.right + 16 })
      .width('100%').height('100%')
      .backgroundColor(DeviceEnvironment.desktop() ? this.palette().bg : InstallerWindow.background(this.dark))
  }
}
