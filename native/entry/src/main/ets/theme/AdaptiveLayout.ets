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
    this.list = this.split ? Math.min(420, Math.max(320, Math.floor(room * 0.38))) : Math.min(room, 680);
    this.detail = Math.min(760, this.split ? room - this.list : room);
    this.inset = Math.max(16, Math.min(32, Math.floor(w / 60)));
    this.listX = this.rail + Math.floor((room - this.list - (this.split ? this.detail : 0)) / 2);
    this.detailX = this.split ? this.listX + this.list : this.rail + Math.floor((room - this.detail) / 2);
  }
}
