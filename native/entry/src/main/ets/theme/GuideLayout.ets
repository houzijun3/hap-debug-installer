// Dimensions are in vp, based on the current window rather than the physical device.
export class GuideLayout {
  width: number;
  top: number;
  bottom: number;
  gap: number;
  button: number;
  panel: number;
  heading: number;
  inset: number;
  horizontal: boolean;
  compact: boolean;

  constructor(width: number, height: number, safeTop: number, safeBottom: number) {
    this.compact = height < 650 || width < 330;
    this.width = Math.min(560, width * 0.914);
    this.horizontal = this.width >= 490 && height < 560;
    this.top = Math.max(safeTop + (height < 520 ? 4 : 8), height * 0.069);
    this.bottom = Math.max(safeBottom + 44, height * 0.083);
    this.button = Math.max(44, Math.min(52, height * 0.0485));
    this.gap = Math.max(8, Math.min(32, height * 0.03));
    this.panel = Math.max(1, height - this.top - this.bottom - this.button - this.gap);
    this.heading = Math.min(this.panel * 0.27, this.compact ? 84 : 182);
    this.inset = Math.min(24, Math.max(12, width * 0.0425));
  }

  illustration(reserved: number): number {
    const space = this.panel - this.heading - this.inset * 2;
    return Math.max(104, Math.min(320, this.horizontal ? space : space - reserved));
  }
}
