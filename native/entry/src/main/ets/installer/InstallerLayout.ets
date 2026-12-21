/** Geometry in vp. Reference capture includes both system bars (887 x 1920). */
export class InstallerLayout {
  icon: number;
  iconTop: number;
  nameY: number;
  statusY: number;
  bottom: number;
  width: number;
  button: number;
  gap: number;
  topInset: number;
  bottomInset: number;
  left: number;
  right: number;
  contentWidth: number;
  constructor(w: number, h: number, top: number = 0, bottom: number = 0, left: number = 0, right: number = 0) {
    this.topInset = top;
    this.bottomInset = bottom;
    this.left = left;
    this.right = right;
    w = Math.max(1, w - left - right);
    this.contentWidth = Math.min(620, w);
    // Keep the reference proportions on phones. Limit empty space on very tall split windows.
    h = Math.min(h, 1200, Math.max(540, w * 2.6));
    this.width = Math.min(488, w * 775 / 887);
    this.button = Math.min(54, Math.max(42, h * 94 / 1920));
    this.gap = Math.min(20, Math.max(10, h * 38 / 1920));
    this.bottom = Math.max(bottom + 8, Math.min(60, h * 94 / 1920));
    this.icon = Math.min(w, Math.max(42, Math.min(w * 170 / 887, h * 0.115, 104)));
    this.iconTop = Math.max(top + 6, h * (h < 560 ? 0.065 : 239 / 1920));
    this.nameY = Math.max(this.iconTop + this.icon + 18, h * 473 / 1920);
    this.statusY = Math.max(this.nameY + 42, h * 720 / 1920);
  }
}

/** Measured child heights in vp, independent of the adjustable gaps and body cap. */
export class InstallerMeasurements {
  available: number = 0;
  title: number = 44;
  status: number = 26;
  permission: number = 0;
  heading: number = 20;
  notes: number = 0;
}

export class InstallerFit {
  icon: number;
  top: number;
  nameGap: number;
  statusGap: number;
  cardGap: number = 18;
  bottom: number = 20;
  notesMax: number = 1;

  constructor(layout: InstallerLayout, sizes: InstallerMeasurements, version: boolean,
    permissions: boolean, notes: boolean) {
    this.icon = layout.icon;
    this.top = layout.iconTop;
    this.nameGap = Math.max(0, layout.nameY - layout.iconTop - layout.icon - 22);
    this.statusGap = Math.max(8, layout.statusY - layout.nameY - (version ? 55 : 35));
    if (sizes.available <= 0) return;
    const cards = Number(permissions) + Number(notes);
    // Use the space above the buttons, already excluding the navigation inset.
    // Allow for pixel rounding when the individual rows are laid out.
    const fixed = sizes.title + sizes.status + (permissions ? sizes.permission : 0) +
      (notes ? 32 + 8 + sizes.heading : 0) + 2;
    const room = (): number => sizes.available - fixed - this.top - this.icon - this.nameGap -
      this.statusGap - cards * this.cardGap - this.bottom;
    const minimum = notes ? Math.min(sizes.notes || 63, Math.max(63, sizes.heading * 3)) : 0;
    let lack = Math.max(0, minimum - room());
    const save = (value: number, limit: number, count: number = 1): number => {
      const delta = Math.min(Math.max(0, value - limit), Math.ceil(lack / count));
      lack = Math.max(0, lack - delta * count);
      return value - delta;
    };
    if (cards) this.cardGap = save(this.cardGap, 8, cards);
    this.bottom = save(this.bottom, 8);
    this.statusGap = save(this.statusGap, 8);
    this.nameGap = save(this.nameGap, 4);
    this.top = save(this.top, layout.topInset + 6);
    this.icon = save(this.icon, 42);
    // Let the outer scroll view handle the remaining deficit on very short windows.
    this.notesMax = Math.max(1, Math.ceil(minimum), Math.floor(room()));
  }
}
