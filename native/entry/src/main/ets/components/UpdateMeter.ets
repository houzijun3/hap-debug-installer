import { UpdateFrame } from '../updates/UpdateProgress';
import { Palette } from '../theme/Palette';
import { Motion } from '../theme/Motion';

// Mount only for visible, indeterminate work. No polling or per-frame JS callbacks.
@Component
struct MovingSegment {
  @Prop dark: boolean = false;
  @State private travel: number = -100;
  build() {
    Row().height(4).width('32%').borderRadius(2).backgroundColor(Palette.forMode(this.dark).accent)
      .translate({ x: this.travel + '%' })
      .onAppear(() => {
        this.getUIContext().animateTo({ duration: 1150, iterations: -1, curve: Curve.EaseInOut }, () => {
          this.travel = 313;
        });
      })
  }
}

@Component
export struct UpdateMeter {
  @Consume('quietMotion') quiet: boolean;
  @Prop frame: UpdateFrame | undefined = undefined;
  @Prop dark: boolean = false;
  @Prop showing: boolean = true;
  private colors(): Palette { return Palette.forMode(this.dark); }
  private done(): boolean { return this.frame?.step === '更新完成'; }
  private known(): boolean { return this.frame?.step === '正在下载' && this.frame.total > 0; }
  private percent(): number {
    if (!this.frame || !this.frame.total) return 0;
    return Math.min(100, Math.floor(this.frame.bytes * 100 / this.frame.total));
  }
  private formatBytes(bytes: number): string {
    if (bytes < 1024) return bytes + ' B';
    return bytes < 1048576 ? (bytes / 1024).toFixed(1) + ' KB' : (bytes / 1048576).toFixed(1) + ' MB';
  }
  build() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(this.frame?.step || '').fontSize(13).fontColor(this.done() ? this.colors().success : this.colors().accent)
          .layoutWeight(1)
        if (this.known()) {
          Text(this.percent() + '%').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.colors().accent)
        }
      }.width('100%')
      Stack({ alignContent: Alignment.Start }) {
        if (this.done()) {
          Row().width('100%').height(4).backgroundColor(this.colors().success)
        } else if (this.known()) {
          Row().height(4).width(this.percent() + '%').borderRadius(2).backgroundColor(this.colors().accent)
            .animation(Motion.ease(100, this.quiet || !this.showing))
        } else if (this.showing && !this.quiet) {
          MovingSegment({ dark: this.dark })
        }
      }.width('100%').height(4).borderRadius(2).clip(true).backgroundColor(this.colors().accentSoft)
      if (this.frame && this.frame.step === '正在下载') {
        Text(this.formatBytes(this.frame.bytes) + (this.known() ? ' / ' + this.formatBytes(this.frame.total) : ''))
          .fontSize(12).fontColor(this.colors().textSecondary).width('100%')
      }
    }.width('100%').padding({ top: 8, left: 16, right: 16, bottom: 14 })
      .transition(Motion.appear(this.quiet || !this.showing))
  }
}
