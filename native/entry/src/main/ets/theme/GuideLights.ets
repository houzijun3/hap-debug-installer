import { Motion } from './Motion';

// A single canvas keeps the drifting background continuous between steps.
export class GuideLights {
  readonly canvas: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private born: number = Date.now();
  private burst: number = 0;
  private touchX: number = 0;
  private touchY: number = 0;
  private timer: number = -1;
  dark: boolean = false;
  hero: boolean = true;
  reduced: boolean = false;
  lite: boolean = false;
  ready: boolean = false;
  start(): void {
    this.stop();
    if (!this.ready) return;
    this.draw();
    if (!this.reduced) this.timer = setInterval(() => this.draw(), this.lite ? 125 : 80);
  }
  stop(): void {
    if (this.timer >= 0) clearInterval(this.timer);
    this.timer = -1;
  }
  resetBurst(): void { this.burst = 0; }
  reveal(x: number, y: number): void {
    this.stop();
    this.timer = setInterval(() => this.draw(), 33);
    this.touchX = x; this.touchY = y; this.burst = Date.now();
  }
  private glow(x: number, y: number, r: number, hue: string, opacity: number): void {
    const c = this.canvas;
    const gradient = c.createRadialGradient(x, y, 0, x, y, r);
    gradient.addColorStop(0, hue); gradient.addColorStop(1, '#00' + hue.substring(1));
    c.globalAlpha = opacity; c.fillStyle = gradient; c.fillRect(x - r, y - r, r * 2, r * 2);
  }
  private orb(x: number, y: number, radius: number, color: string, alpha: number): void {
    const c = this.canvas;
    const gradient = c.createRadialGradient(x, y, 0, x, y, radius);
    gradient.addColorStop(0, color);
    gradient.addColorStop(this.hero ? 0.87 : 0.56, color);
    gradient.addColorStop(1, '#00' + color.substring(1));
    c.fillStyle = gradient;
    c.globalAlpha = alpha;
    c.fillRect(x - radius, y - radius, radius * 2, radius * 2);
  }
  draw(): void {
    if (!this.ready) return;
    const c = this.canvas;
    const w = c.width, h = c.height, size = Math.min(w, h);
    if (size < 1) return;
    const now = Date.now();
    const t = this.reduced ? 3 : (now - this.born) / 1000;
    const p = !this.reduced && this.burst ? Math.min(1, (now - this.burst) / Motion.burst) : 0;
    c.clearRect(0, 0, w, h);
    const dx = Math.sin(t * 0.22) * size * 0.04;
    const dy = Math.cos(t * 0.18) * size * 0.03;
    this.orb(w * 0.85 + dx, h * 0.11, size * 0.39, this.dark ? '#477EC8' : '#74ABFA', 0.76);
    this.orb(dx, h * 0.395 + dy, size * 0.20, this.dark ? '#386899' : '#89B8FF', 0.53);
    this.orb(w * 0.98, h * 0.76 - dy, size * 0.26, this.dark ? '#3B5D91' : '#B0C9ED', 0.54);
    if (p > 0) {
      c.strokeStyle = '#FFFFFF'; c.globalAlpha = 1 - p; c.lineWidth = 2;
      c.beginPath(); c.arc(this.touchX, this.touchY, Math.sqrt(p) * Math.hypot(Math.max(this.touchX, w - this.touchX), Math.max(this.touchY, h - this.touchY)), 0, 2 * Math.PI); c.stroke();
      this.glow(this.touchX, this.touchY, size * (0.12 + p), this.dark ? '#649AFF' : '#FFFFFF', 0.7 * (1 - p));
      this.glow(w / 2, h / 2, size * (0.2 + p * 2), this.dark ? '#253560' : '#FFFFFF', p);
    }
    c.globalAlpha = 1;
  }
}
