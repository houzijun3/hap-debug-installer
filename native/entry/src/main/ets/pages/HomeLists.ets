import { UpdateFrame } from '../updates/UpdateProgress';
import { UpdateMeter } from '../components/UpdateMeter';
import { Motion } from '../theme/Motion';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { RenewalPolicy } from '../installer/RenewalPolicy';
import { SelfRenewal } from '../installer/SelfRenewal';
import { InstallationHistory, InstallationRecord } from '../installer/InstallationHistory';
import { Source } from '../updates/Policy';
import { HistoryIcons } from '../installer/HistoryIcons';
import { Palette } from '../theme/Palette';
import { HomeModel } from './HomeModel';

@Component
export struct HistoryIcon {
  @Consume('quietMotion') quiet: boolean;
  @Prop @Watch('refresh') bundleName: string = '';
  @Prop @Watch('refresh') version: number = 0;
  @Prop abilityName: string = '';
  @Prop iconSize: number = 46;
  @State private pixels: image.PixelMap | undefined = undefined;
  private generation: number = 0;
  aboutToAppear(): void { this.refresh(); }
  private refresh(): void {
    const ticket = ++this.generation;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const bundle = this.bundleName;
    const version = this.version;
    this.pixels?.release(); this.pixels = undefined;
    HistoryIcons.load(context, bundle, this.abilityName, version, async (): Promise<string> => {
      const row = (await InstallationHistory.list(context)).find((item: InstallationRecord) =>
        item.bundleName === bundle && item.versionCode === version);
      return row && await InstallationHistory.validOriginal(context, row) ? row.originalPath : '';
    }).then((pixels?: image.PixelMap) => {
      if (ticket === this.generation) this.pixels = pixels;
      else pixels?.release();
    }).catch(() => {});
  }
  aboutToDisappear(): void { this.generation++; this.pixels?.release(); this.pixels = undefined; }
  build() {
    Stack() {
      if (!this.pixels && this.bundleName !== SelfRenewal.BUNDLE) {
        SymbolGlyph($r('sys.symbol.square_stack_3d_fill')).fontSize(this.iconSize * 28 / 46).fontColor(['#6788C6'])
      } else {
        Image(this.pixels ?? $r('app.media.app_icon')).width(this.iconSize).height(this.iconSize).borderRadius(this.iconSize * 12 / 46)
          .transition(this.quiet ? TransitionEffect.IDENTITY : TransitionEffect.opacity(0).animation(Motion.ease(Motion.color, false)))
      }
    }.width(this.iconSize).height(this.iconSize)
  }
}

@Component
export struct OptionStrip {
  @Consume('quietMotion') quiet: boolean;
  @State private span: number = 0;
  private segmentWidth(): number { return Motion.indicatorWidth(this.span, this.labels.length); }
  labels: string[] = [];
  @Prop @Watch('move') active: number = 0;
  @State private positionIndex: number = 0;
  aboutToAppear(): void { this.positionIndex = this.active; }
  private move(): void {
    this.getUIContext().animateTo(Motion.spring(this.quiet), () => { this.positionIndex = this.active; });
  }
  @Prop dark: boolean = false;
  select: (index: number) => void = () => {};
  build() {
    Stack({ alignContent: Alignment.Start }) {
      Row().width(this.segmentWidth()).height(36).borderRadius(18)
        .backgroundColor(Palette.forMode(this.dark).accentSoft)
        .translate({ x: this.positionIndex * (this.segmentWidth() + 4) })
        .hitTestBehavior(HitTestMode.None)
      Row({ space: 4 }) {
        ForEach(this.labels, (label: string, index: number) => {
          Button(label).labelStyle({ minFontSize: 10, maxFontSize: 14, maxLines: 1 })
            .layoutWeight(1).height(36).padding(0).fontSize(14)
            .backgroundColor(Color.Transparent)
            .fontColor(this.active === index ? Palette.forMode(this.dark).accent : Palette.forMode(this.dark).textSecondary)
            .animation(Motion.ease(Motion.color, this.quiet))
            .accessibilitySelected(this.active === index).onClick(() => this.select(index))
        }, (label: string) => label)
      }.width('100%').onAreaChange((_old: Area, area: Area) => { this.span = Number(area.width); })
    }.width('100%').padding(4).backgroundColor(Palette.forMode(this.dark).surface).borderRadius(22).clip(true)
  }
}

@Component
export struct RecordList {
  @Consume('quietMotion') quiet: boolean;
  claimEntrance: () => boolean = () => false;
  private first: boolean = false;
  aboutToAppear(): void { this.first = this.claimEntrance(); }
  onDidBuild(): void { this.first = false; }
  @Prop desktop: boolean = false;
  @Prop leadDays: number = 7;
  @Prop rows: InstallationRecord[] = [];
  @Prop dark: boolean = false;
  @Prop compact: boolean = false;
  @Prop selected: string = '';
  show: (bundle: string) => void = () => {};
  private colors(): Palette { return Palette.forMode(this.dark); }

  @Builder private expiry(cell: RepeatItem<InstallationRecord>) {
    Text(HomeModel.remaining(cell.item)).fontSize(13).fontColor(!cell.item.expiresAt ? this.colors().textSecondary :
      HomeModel.days(cell.item) <= 0 ? this.colors().danger : RenewalPolicy.dueSoon(cell.item.expiresAt, cell.item.installedAt, this.leadDays) ? this.colors().star : this.colors().textSecondary)
  }

  build() {
    Column() {
      Repeat<InstallationRecord>(this.rows).each((cell: RepeatItem<InstallationRecord>) => {
        Column() {
          if (cell.index) { Divider().color(this.colors().border).padding({ left: 74, right: 16 }) }
          Row({ space: 12 }) {
            HistoryIcon({ bundleName: cell.item.bundleName, version: cell.item.versionCode, abilityName: cell.item.mainAbility })
            Column({ space: 5 }) {
              Text(cell.item.name || cell.item.bundleName).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text((cell.item.versionName || String(cell.item.versionCode)) + '  ·  ' + HomeModel.retention(cell.item))
                .fontSize(13).fontColor(HomeModel.problem(cell.item) ? this.colors().danger : this.colors().textSecondary)
              if (this.compact) { this.expiry(cell) }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            if (!this.compact) { this.expiry(cell) }
            SymbolGlyph($r('sys.symbol.chevron_right')).fontColor([this.colors().textTertiary]).fontSize(14)
          }.width('100%').padding(this.desktop ? { top: 12, bottom: 12, left: 14, right: 14 } : 16)
            .accessibilitySelected(this.selected === cell.item.bundleName)
            .backgroundColor(this.selected === cell.item.bundleName ? this.colors().accentSoft : Color.Transparent)
            .animation(Motion.ease(Motion.color, this.quiet))
            .clickEffect(Motion.press(this.quiet)).focusable(true).hoverEffect(HoverEffect.Highlight).onClick(() => this.show(cell.item.bundleName))
        }.width('100%').transition(Motion.row(cell.index, this.first, this.quiet))
      }).key((row: InstallationRecord) => row.bundleName)
    }.width('100%').backgroundColor(this.colors().surface).borderRadius(this.desktop ? 18 : 22).clip(true)
  }
}

@Component
export struct SubscriptionList {
  @Consume('quietMotion') quiet: boolean;
  claimEntrance: () => boolean = () => false;
  private first: boolean = false;
  aboutToAppear(): void { this.first = this.claimEntrance(); }
  onDidBuild(): void { this.first = false; }
  @Prop desktop: boolean = false;
  @Prop records: InstallationRecord[] = [];
  private record(bundle: string): InstallationRecord | undefined {
    return this.records.find((item: InstallationRecord) => item.bundleName === bundle);
  }
  @Prop rows: Source[] = [];
  @Prop dark: boolean = false;
  @Prop selected: string = '';
  @Prop showing: boolean = true;
  @Prop frames: UpdateFrame[] = [];
  private progressFor(bundle: string): UpdateFrame | undefined {
    return this.frames.find((frame: UpdateFrame) => frame.bundle === bundle);
  }
  cancel: (bundle: string) => void = () => {};
  show: (bundle: string) => void = () => {};
  run: (row: Source) => void = () => {};
  private colors(): Palette { return Palette.forMode(this.dark); }
  private groups: string[] = ['可用更新', '需要处理', '已暂停', '已是最新'];
  private members(label: string): Source[] {
    return this.rows.filter((s: Source) => HomeModel.group(s) === label);
  }

  private order(label: string, index: number): number {
    if (!this.first || index >= 6) return index;
    for (const group of this.groups) {
      if (group === label || index >= 6) break;
      index += this.members(group).length;
    }
    return index;
  }

  @Builder private entry(cell: RepeatItem<Source>) {
    Row({ space: 8 }) {
      Row({ space: 12 }) {
        HistoryIcon({ bundleName: cell.item.bundle, version: this.record(cell.item.bundle)?.versionCode ?? 0,
          abilityName: this.record(cell.item.bundle)?.mainAbility || '' })
        Column({ space: 4 }) {
          Text(cell.item.title || cell.item.bundle).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(cell.item.current + (cell.item.latest && cell.item.latestCode > cell.item.installedCode ? ' → ' + cell.item.latest : ''))
            .fontSize(13).fontColor(this.colors().textSecondary).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (cell.item.tag && cell.item.tag.replace(/^v/, '') !== cell.item.latest) {
            Text('GitHub  ' + cell.item.tag).fontSize(13).fontColor(this.colors().textSecondary)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (!this.progressFor(cell.item.bundle) && HomeModel.group(cell.item) === '需要处理') {
            Text(HomeModel.status(cell.item)).fontSize(13).fontColor(this.colors().star)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          } else {
            Text(cell.item.repo).fontSize(13).fontColor(this.colors().textSecondary).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).padding({ top: this.desktop ? 9 : 14, bottom: this.desktop ? 9 : 14 })
        .accessibilitySelected(this.selected === cell.item.bundle).clickEffect(Motion.press(this.quiet)).focusable(true).hoverEffect(HoverEffect.Highlight).onClick(() => this.show(cell.item.bundle))
      if (this.progressFor(cell.item.bundle)?.cancellable) {
        Button('取消').height(36).fontSize(14).fontColor(this.colors().accent)
          .backgroundColor(this.colors().accentSoft).onClick(() => this.cancel(cell.item.bundle))
      } else if (!this.progressFor(cell.item.bundle) && HomeModel.shortcut(cell.item)) {
        Button(HomeModel.shortcut(cell.item)).labelStyle({ maxLines: 1, minFontSize: 11, maxFontSize: 14 })
          .padding({ left: 12, right: 12 }).height(36).constraintSize({ maxWidth: '36%' })
          .backgroundColor(this.colors().accentSoft).fontColor(this.colors().accent)
          .onClick(() => this.run(cell.item))
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontColor([this.colors().textTertiary]).fontSize(14)
          .onClick(() => this.show(cell.item.bundle))
      }
    }.width('100%').padding({ left: 16, right: 16 })
      .backgroundColor(this.selected === cell.item.bundle ? this.colors().accentSoft : Color.Transparent)
      .animation(Motion.ease(Motion.color, this.quiet))
  }

  build() {
    Column({ space: 18 }) {
      ForEach(this.groups, (label: string) => {
        if (this.members(label).length) {
          Column({ space: 8 }) {
            Text(label).fontSize(14).fontColor(this.colors().textSecondary).width('100%').padding({ left: 12 })
            Column() {
              Repeat<Source>(this.members(label)).each((cell: RepeatItem<Source>) => {
                Column() {
                  if (cell.index) { Divider().color(this.colors().border).padding({ left: 74, right: 16 }) }
                  this.entry(cell)
                  if (this.progressFor(cell.item.bundle)) {
                    UpdateMeter({ frame: this.progressFor(cell.item.bundle), dark: this.dark, showing: this.showing })
                  }
                }.width('100%').transition(Motion.row(this.order(label, cell.index), this.first, this.quiet))
              }).key((row: Source) => row.bundle)
            }.width('100%').backgroundColor(this.colors().surface).borderRadius(this.desktop ? 18 : 22).clip(true)
          }.width('100%')
        }
      }, (label: string) => label)
    }.width('100%')
  }
}
