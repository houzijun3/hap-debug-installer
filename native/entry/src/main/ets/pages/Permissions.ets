import { Palette } from '../theme/Palette';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { KeyCode } from '@kit.InputKit';
import { PermissionEntry } from '../installer/PermissionReport';
import { InstallerWindow, WindowInsets } from '../theme/InstallerWindow';

interface PermissionParams {
  entries: PermissionEntry[];
  dark: boolean;
}

@Entry
@Component
struct Permissions {
  @State private entries: PermissionEntry[] = [];
  @State private dark: boolean = false;
  @State private safe: WindowInsets = new WindowInsets();
  private frame: InstallerWindow = new InstallerWindow();

  onPageShow(): void {
    const params = this.getUIContext().getRouter().getParams() as PermissionParams;
    this.entries = params.entries;
    this.dark = params.dark;
    const update = (): void => { this.safe = InstallerWindow.insets(this.getUIContext()); };
    update();
    this.frame.watch(this.getUIContext(), update);
  }
  onPageHide(): void { this.frame.stop(); }
  aboutToDisappear(): void { this.frame.stop(); }

  private ink(): string { return DeviceEnvironment.desktop() ? Palette.forMode(this.dark).text : this.dark ? '#EBEBEB' : '#191919'; }
  private sub(): string { return DeviceEnvironment.desktop() ? Palette.forMode(this.dark).textSecondary : this.dark ? '#BDBDBD' : '#626569'; }
  private cardBackground(): string { return DeviceEnvironment.desktop() ? Palette.forMode(this.dark).surface : this.dark ? '#191919' : '#FFFFFF'; }
  private accent(): string { return DeviceEnvironment.desktop() ? Palette.forMode(this.dark).accent : this.dark ? '#75ACFF' : '#0A59F7'; }
  private icon(entry: PermissionEntry): Resource {
    if (entry.key.endsWith('.CAMERA')) return $r('sys.symbol.camera_fill');
    if (entry.key.endsWith('.MICROPHONE')) return $r('sys.symbol.mic_fill');
    if (entry.key.includes('CONTACT')) return $r('sys.symbol.person_fill');
    if (entry.key.includes('DOCUMENT') || entry.key.includes('DIRECTORY')) return $r('sys.symbol.folder_fill');
    if (entry.key.includes('LOCATION')) return $r('sys.symbol.location_north_up_right_circle_fill');
    if (entry.key.includes('IMAGEVIDEO')) return $r('sys.symbol.picture_fill');
    if (entry.key.includes('CALENDAR')) return $r('sys.symbol.calendar');
    if (entry.key.includes('AUDIO')) return $r('sys.symbol.music_note_circle_fill');
    if (entry.key.includes('BLUETOOTH')) return $r('sys.symbol.bluetooth');
    if (entry.key.includes('PASTEBOARD')) return $r('sys.symbol.doc_plaintext_and_pencil_fill');
    if (entry.key.includes('INTERNET') || entry.key.includes('NETWORK')) return $r('sys.symbol.wifi');
    if (entry.key.includes('WIFI')) return $r('sys.symbol.wifi');
    if (entry.key.includes('CALL')) return $r('sys.symbol.phone_fill');
    if (entry.key.includes('HEALTH')) return $r('sys.symbol.heart_fill');
    return entry.sensitive ? $r('sys.symbol.lock_fill') : $r('sys.symbol.square_stack_3d_fill');
  }
  @Builder private line(entry: PermissionEntry) {
    Row({ space: 14 }) {
      SymbolGlyph(this.icon(entry)).fontSize(36).width(44).height(44)
        .fontColor([entry.sensitive ? (this.dark ? '#FFB866' : '#B65A06') : this.accent()])
      Column({ space: 3 }) {
        Text(entry.label).fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.ink()).lineHeight('22fp')
        Text(entry.use).fontSize(14).fontColor(this.sub()).lineHeight('20fp')
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.alignItems(VerticalAlign.Center).width('100%').padding({ top: 12, bottom: 12 })
  }


  build() {
    Column() {
      Row({ space: 14 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(21).fontColor([this.ink()])
        }.width(44).height(44).backgroundColor(this.cardBackground()).accessibilityText('返回')
          .onClick(() => { this.getUIContext().getRouter().back(); })
        Text('应用权限').fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.ink())
      }.width('100%').constraintSize({ maxWidth: DeviceEnvironment.desktop() ? 640 : '100%' }).padding({ top: DeviceEnvironment.desktop() ? 20 : 8, bottom: 16 })
      List() {
        ForEach(this.entries, (entry: PermissionEntry) => {
          ListItem() {
            this.line(entry)
          }.padding({ left: 18, right: 18 }).backgroundColor(this.cardBackground())
        }, (entry: PermissionEntry) => entry.key)
      }.width('100%').constraintSize({ maxWidth: DeviceEnvironment.desktop() ? 640 : '100%' }).layoutWeight(1).borderRadius(22).clip(true).scrollBar(BarState.Auto)
        .divider({ strokeWidth: 0.5, color: this.dark ? '#333333' : '#EDEEF0', startMargin: 76, endMargin: 18 })
        .backgroundColor(this.cardBackground())
    }.padding({ top: this.safe.top, bottom: this.safe.bottom + 12, left: this.safe.left + 16, right: this.safe.right + 16 })
      .width('100%').height('100%').backgroundColor(DeviceEnvironment.desktop() ? Palette.forMode(this.dark).bg : InstallerWindow.background(this.dark))
      .onKeyEvent((event: KeyEvent) => {
        if (DeviceEnvironment.desktop() && event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
          event.stopPropagation();
          this.getUIContext().getRouter().back();
        }
      })
      .expandSafeArea(DeviceEnvironment.desktop() ? [] : [SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .ignoreLayoutSafeArea(DeviceEnvironment.desktop() ? [] : [LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM, LayoutSafeAreaEdge.START, LayoutSafeAreaEdge.END])
  }
}
