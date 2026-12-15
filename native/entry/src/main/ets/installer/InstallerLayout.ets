/** Geometry in vp. Reference capture includes both system bars (887 x 1920). */
export class InstallerLayout {
  icon: number;
  iconTop: number;
  nameY: number;
  statusY: number;
  loadingY: number;
  bottom: number;
  width: number;
  button: number;
  gap: number;
  constructor(w: number, h: number, top: number = 0, bottom: number = 0) {
    this.width = Math.min(488, w * 775 / 887);
    this.button = Math.min(54, Math.max(42, h * 94 / 1920));
    this.gap = Math.min(20, Math.max(10, h * 38 / 1920));
    this.bottom = Math.max(bottom + 8, Math.min(60, h * 94 / 1920));
    this.icon = Math.max(42, Math.min(w * 170 / 887, h * 0.115, 104));
    this.iconTop = Math.max(top + 6, h * (h < 560 ? 0.065 : 239 / 1920));
    this.nameY = Math.max(this.iconTop + this.icon + 18, h * 473 / 1920);
    this.statusY = Math.max(this.nameY + 42, h * 720 / 1920);
    this.loadingY = Math.max(this.nameY + 40, h * 677 / 1920);
  }
}
