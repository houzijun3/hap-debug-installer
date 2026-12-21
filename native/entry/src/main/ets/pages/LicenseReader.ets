import { Motion } from '../theme/Motion';
import { util } from '@kit.ArkTS';
import { Palette } from '../theme/Palette';

interface LicenseEntry {
  name: string;
  version: string;
  license: string;
  documents: number[];
}

interface LicenseCatalog {
  entries: LicenseEntry[];
  texts: string[];
}

@Component
export struct LicenseReader {
  @Consume('quietMotion') quiet: boolean;
  @Link title: string;
  @Prop dark: boolean = false;
  @Prop bottom: number = 0;
  @State private entries: LicenseEntry[] = [];
  @State private query: string = '';
  @State private documents: string[] = [];
  @State private error: boolean = false;
  private texts: string[] = [];
  private active: boolean = false;
  private list: Scroller = new Scroller();

  private colors(): Palette { return Palette.forMode(this.dark); }

  aboutToAppear(): void {
    this.active = true;
    this.load();
  }
  aboutToDisappear(): void { this.active = false; }

  private async load(): Promise<void> {
    this.error = false;
    try {
      const context = this.getUIContext().getHostContext();
      if (!context) throw new Error('No context');
      const data = await context.resourceManager.getRawFileContent('licenses/catalog.json');
      if (!this.active) return;
      const catalog = JSON.parse(new util.TextDecoder('utf-8', { fatal: true }).decodeToString(data)) as LicenseCatalog;
      if (!catalog.entries.length || !catalog.texts.length) throw new Error('Empty catalog');
      this.texts = catalog.texts;
      this.entries = catalog.entries;
    } catch (_) {
      if (this.active) this.error = true;
    }
  }

  private filtered(): LicenseEntry[] {
    const term = this.query.trim().toLowerCase();
    return term ? this.entries.filter((entry: LicenseEntry) =>
      (entry.name + ' ' + entry.version + ' ' + entry.license).toLowerCase().includes(term)) : this.entries;
  }

  private name(entry: LicenseEntry): string {
    return entry.name + (entry.version ? '  ' + entry.version : '');
  }

  @Builder private indexPanel() {
    Column({ space: 12 }) {
      Search({ value: this.query, placeholder: '搜索项目或许可' }).height(46)
        .fontColor(this.colors().text).backgroundColor(this.colors().surface)
        .onChange((value: string) => { this.query = value; this.list.scrollEdge(Edge.Top); })
      if (this.error) {
        Button('重新读取许可').fontColor(this.colors().accent).backgroundColor(this.colors().accentSoft)
          .onClick(() => { this.load(); })
      } else if (!this.entries.length) {
        LoadingProgress().width(32).height(32).color(this.colors().accent)
      } else if (!this.filtered().length) {
        Text('没有匹配的许可').fontSize(15).fontColor(this.colors().textSecondary).margin({ top: 24 })
      }
      List({ scroller: this.list }) {
        ForEach(this.filtered(), (entry: LicenseEntry) => {
          ListItem() {
            Row({ space: 12 }) {
              Column({ space: 5 }) {
                Text(this.name(entry)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors().text)
                  .wordBreak(WordBreak.BREAK_ALL)
                Text(entry.license).fontSize(13).fontColor(this.colors().textSecondary)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.colors().textTertiary])
            }.width('100%').padding(16).clickEffect(Motion.press(this.quiet)).focusable(true).hoverEffect(HoverEffect.Highlight).onClick(() => {
              this.documents = entry.documents.map((id: number) => this.texts[id]);
              this.title = this.name(entry);
            })
          }
        }, (entry: LicenseEntry) => this.name(entry))
      }.layoutWeight(1).width('100%').borderRadius(22).clip(true)
        .backgroundColor(this.colors().surface).divider({ strokeWidth: 1, color: this.colors().border,
          startMargin: 16, endMargin: 16 })
    }.width('100%').height('100%').padding({ bottom: this.bottom + 12 })
      .visibility(this.title ? Visibility.Hidden : Visibility.Visible)
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      this.indexPanel()
      if (this.title) {
        Scroll() {
          Column({ space: 12 }) {
            ForEach(this.documents, (text: string) => {
              Text(text).fontSize(14).lineHeight('22fp').fontColor(this.colors().textBody)
                .copyOption(CopyOptions.LocalDevice).width('100%').padding(16)
                .backgroundColor(this.colors().surface).borderRadius(20)
            }, (_text: string, index: number) => String(index))
          }.width('100%').padding({ bottom: this.bottom + 24 })
        }.width('100%').height('100%').align(Alignment.Top)
          .backgroundColor(this.colors().bg).transition(Motion.slide(false, this.quiet))
      }
    }.width('100%').height('100%')
  }
}
