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
    if (this.pixels || this.bundleName === SelfRenewal.BUNDLE) {
      Image(this.pixels ?? $r('app.media.app_icon')).width(this.iconSize).height(this.iconSize).borderRadius(this.iconSize * 12 / 46)
    } else {
      SymbolGlyph($r('sys.symbol.square_stack_3d_fill')).fontSize(this.iconSize * 28 / 46).fontColor(['#6788C6'])
        .width(this.iconSize).height(this.iconSize)
    }
  }
}

@Component
export struct OptionStrip {
  labels: string[] = [];
  @Prop active: number = 0;
  @Prop dark: boolean = false;
  select: (index: number) => void = () => {};
  build() {
    Row({ space: 4 }) {
      ForEach(this.labels, (label: string, index: number) => {
        Button(label).labelStyle({ minFontSize: 10, maxFontSize: 14, maxLines: 1 })
          .layoutWeight(1).height(36).padding(0).fontSize(14)
          .backgroundColor(this.active === index ? Palette.forMode(this.dark).accentSoft : Color.Transparent)
          .fontColor(this.active === index ? Palette.forMode(this.dark).accent : Palette.forMode(this.dark).textSecondary)
          .animation({ duration: 150, curve: Curve.EaseOut })
          .accessibilitySelected(this.active === index).onClick(() => this.select(index))
      }, (label: string) => label)
    }.width('100%').padding(4).backgroundColor(Palette.forMode(this.dark).surface).borderRadius(22)
  }
}

@Component
export struct RecordList {
  @Prop desktop: boolean = false;
  @Prop leadDays: number = 7;
  @Prop rows: InstallationRecord[] = [];
  @Prop dark: boolean = false;
  @Prop compact: boolean = false;
  @Prop selected: string = '';
  show: (bundle: string) => void = () => {};
  private colors(): Palette { return Palette.forMode(this.dark); }

  @Builder private expiry(row: InstallationRecord) {
    Text(HomeModel.remaining(row)).fontSize(13).fontColor(!row.expiresAt ? this.colors().textSecondary :
      HomeModel.days(row) <= 0 ? this.colors().danger : RenewalPolicy.dueSoon(row.expiresAt, row.installedAt, this.leadDays) ? this.colors().star : this.colors().textSecondary)
  }

  build() {
    Column() {
      ForEach(this.rows, (row: InstallationRecord, index: number) => {
        if (index) { Divider().color(this.colors().border).padding({ left: 74, right: 16 }) }
        Row({ space: 12 }) {
          HistoryIcon({ bundleName: row.bundleName, version: row.versionCode, abilityName: row.mainAbility })
          Column({ space: 5 }) {
            Text(row.name || row.bundleName).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text((row.versionName || String(row.versionCode)) + '  ·  ' + HomeModel.retention(row))
              .fontSize(13).fontColor(HomeModel.problem(row) ? this.colors().danger : this.colors().textSecondary)
            if (this.compact) { this.expiry(row) }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          if (!this.compact) { this.expiry(row) }
          SymbolGlyph($r('sys.symbol.chevron_right')).fontColor([this.colors().textTertiary]).fontSize(14)
        }.width('100%').padding(this.desktop ? { top: 12, bottom: 12, left: 14, right: 14 } : 16)
          .accessibilitySelected(this.selected === row.bundleName)
          .backgroundColor(this.selected === row.bundleName ? this.colors().accentSoft : Color.Transparent)
          .focusable(true).hoverEffect(HoverEffect.Highlight).onClick(() => this.show(row.bundleName))
      }, (row: InstallationRecord, i: number) => [row.bundleName, row.name, row.versionName, row.mainAbility,
        HomeModel.retention(row), HomeModel.remaining(row), String(row.installedAt), String(i)].join(':'))
    }.width('100%').backgroundColor(this.colors().surface).borderRadius(this.desktop ? 18 : 22).clip(true)
  }
}

@Component
export struct SubscriptionList {
  @Prop desktop: boolean = false;
  @Prop records: InstallationRecord[] = [];
  private record(bundle: string): InstallationRecord | undefined {
    return this.records.find((item: InstallationRecord) => item.bundleName === bundle);
  }
  @Prop rows: Source[] = [];
  @Prop dark: boolean = false;
  @Prop selected: string = '';
  @Prop checking: string = '';
  @Prop blocked: boolean = false;
  show: (bundle: string) => void = () => {};
  run: (row: Source) => void = () => {};
  private colors(): Palette { return Palette.forMode(this.dark); }
  private groups: string[] = ['可用更新', '需要处理', '已暂停', '已是最新'];
  private members(label: string): Source[] {
    return this.rows.filter((s: Source) => HomeModel.group(s) === label);
  }

  @Builder private entry(row: Source) {
    Row({ space: 8 }) {
      Row({ space: 12 }) {
        HistoryIcon({ bundleName: row.bundle, version: this.record(row.bundle)?.versionCode ?? 0,
          abilityName: this.record(row.bundle)?.mainAbility || '' })
        Column({ space: 4 }) {
          Text(row.title || row.bundle).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(row.current + (row.latest && row.latest !== row.current ? ' → ' + row.latest : ''))
            .fontSize(13).fontColor(this.colors().textSecondary).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (HomeModel.group(row) === '需要处理') {
            Text(HomeModel.status(row)).fontSize(13).fontColor(this.colors().star)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          } else {
            Text(row.repo).fontSize(13).fontColor(this.colors().textSecondary).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).padding({ top: this.desktop ? 9 : 14, bottom: this.desktop ? 9 : 14 })
        .accessibilitySelected(this.selected === row.bundle).focusable(true).hoverEffect(HoverEffect.Highlight).onClick(() => this.show(row.bundle))
      if (this.checking === row.bundle) {
        LoadingProgress().width(26).height(26).color(this.colors().accent)
      } else if (HomeModel.shortcut(row)) {
        Button(HomeModel.shortcut(row)).labelStyle({ maxLines: 1, minFontSize: 11, maxFontSize: 14 })
          .padding({ left: 12, right: 12 }).height(36).constraintSize({ maxWidth: '36%' })
          .backgroundColor(this.colors().accentSoft).fontColor(this.colors().accent)
          .enabled(!this.blocked).onClick(() => this.run(row))
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontColor([this.colors().textTertiary]).fontSize(14)
          .onClick(() => this.show(row.bundle))
      }
    }.width('100%').padding({ left: 16, right: 16 })
      .backgroundColor(this.selected === row.bundle ? this.colors().accentSoft : Color.Transparent)
  }

  build() {
    Column({ space: 18 }) {
      ForEach(this.groups, (label: string) => {
        if (this.members(label).length) {
          Column({ space: 8 }) {
            Text(label).fontSize(14).fontColor(this.colors().textSecondary).width('100%').padding({ left: 12 })
            Column() {
              ForEach(this.members(label), (row: Source, index: number) => {
                if (index) { Divider().color(this.colors().border).padding({ left: 74, right: 16 }) }
                this.entry(row)
              }, (row: Source, i: number) => row.bundle + ':' + row.revision + ':' + i)
            }.width('100%').backgroundColor(this.colors().surface).borderRadius(this.desktop ? 18 : 22).clip(true)
          }.width('100%')
        }
      }, (label: string) => label)
    }.width('100%')
  }
}
