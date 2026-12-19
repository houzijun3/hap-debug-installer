// All sizes are in vp inside the system window decoration.
export class AdaptiveLayout {
  rail: number = 0;
  list: number;
  detail: number;
  inset: number = 16;
  split: boolean = false;
  listX: number;
  detailX: number;

  constructor(width: number, scale: number) {
    const w = Math.max(1, width);
    const effective = w / Math.max(1, scale);
    if (effective >= 1200) this.rail = Math.min(232, Math.floor(w / 6));
    else if (effective >= 960) this.rail = Math.min(176, Math.floor(w * 0.15));
    else if (effective >= 600) this.rail = 72;
    this.split = this.rail > 72;
    const room = w - this.rail;
    // Pin the list to the rail. Only the reading column is centred in the remaining space.
    this.list = this.split ? Math.min(effective >= 1600 ? 480 : 420,
      Math.max(320, Math.floor(room * 0.38))) : Math.min(room, 680);
    this.inset = Math.max(20, Math.min(32, Math.floor(w / 60)));
    const remaining = room - (this.split ? this.list : 0);
    this.detail = Math.min(840 + 2 * this.inset, remaining);
    this.listX = this.rail + (this.split ? 0 : Math.floor((room - this.list) / 2));
    this.detailX = w - remaining + Math.floor((remaining - this.detail) / 2);
  }
}
