import { Motion } from './Motion';

// A single canvas keeps drifting light and the particle field continuous between steps.
export class GuideLights {
  readonly canvas: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private born: number = Date.now();
  private burst: number = 0;
  private touchX: number = 0;
  private touchY: number = 0;
  private timer: number = -1;
  private hues: string[] = ['#469AFF', '#48D8EF', '#A085FF', '#726BFF'];
  dark: boolean = false;
  hero: boolean = true;
  reduced: boolean = false;
  lite: boolean = false;
  center: number = 0;
  ready: boolean = false;
  start(): void {
    this.stop();
    if (!this.ready) return;
    this.draw();
    if (!this.reduced) this.timer = setInterval(() => this.draw(), this.lite ? 66 : 33);
  }
  stop(): void {
    if (this.timer >= 0) clearInterval(this.timer);
    this.timer = -1;
  }
  resetBurst(): void { this.burst = 0; }
  reveal(x: number, y: number): void {
    this.touchX = x; this.touchY = y; this.burst = Date.now();
  }
  private glow(x: number, y: number, r: number, hue: string, opacity: number): void {
    const c = this.canvas;
    const gradient = c.createRadialGradient(x, y, 0, x, y, r);
    gradient.addColorStop(0, hue); gradient.addColorStop(1, '#00' + hue.substring(1));
    c.globalAlpha = opacity; c.fillStyle = gradient; c.fillRect(x - r, y - r, r * 2, r * 2);
  }
  draw(): void {
    if (!this.ready) return;
    const c = this.canvas;
    const w = c.width, h = c.height, size = Math.min(w, h);
    if (size < 1) return;
    const now = Date.now();
    const t = this.reduced ? 3 : (now - this.born) / 1000;
    const p = !this.reduced && this.burst ? Math.min(1, (now - this.burst) / Motion.burst) : 0;
    const x = w / 2, y = this.center || h * 0.34;
    c.clearRect(0, 0, w, h);
    const strength = this.hero ? 0.46 : 0.27;
    this.glow(w * (0.22 + 0.12 * Math.sin(t * 0.51)), h * 0.17, size * 0.86, '#6EDCFF', strength);
    this.glow(w * 0.89, h * (0.28 + 0.11 * Math.cos(t * 0.47)), size * 0.84, '#9370FF', strength);
    this.glow(w * (0.35 + 0.24 * Math.sin(t * 0.35)), h * 1.05, size * 0.81, '#518EFF', 0.26);
    if (this.hero && !this.reduced) {
      const radius = Math.min(126, size * 0.32);
      this.glow(x, y, radius * 1.55, this.dark ? '#2067FE' : '#FFFFFF', 0.62);
      const amount = this.lite ? 48 : 112;
      for (let i = 0; i < amount; i++) {
        const a = i * 2.39996 + t * (0.17 + i % 7 * 0.028) + p * 0.8;
        const layer = i % 3;
        const distance = (0.76 + layer * 0.22 + 0.09 * Math.sin(a * 3 + t) + 2 * Math.pow(Math.max(0, 1 - t), 3)) *
          Math.max(0.1, 1 - p * 2.1) + 6 * Math.pow(Math.max(0, p - 0.35), 2);
        const px = x + radius * distance * Math.cos(a);
        const py = y + radius * distance * (0.67 * Math.sin(a) + 0.22 * Math.cos(a + layer * 2));
        c.fillStyle = this.hues[i % 4]; c.globalAlpha = 0.53 + 0.32 * Math.sin(i * 3.2 + t * 1.7);
        c.beginPath(); c.arc(px, py, i % 11 === 0 ? 2.3 : 0.7 + (i % 5) * 0.22, 0, Math.PI * 2); c.fill();
      }
    }
    if (p > 0) {
      c.strokeStyle = '#FFFFFF'; c.globalAlpha = 1 - p; c.lineWidth = 2;
      c.beginPath(); c.arc(this.touchX, this.touchY, Math.sqrt(p) * Math.hypot(Math.max(this.touchX, w - this.touchX), Math.max(this.touchY, h - this.touchY)), 0, 2 * Math.PI); c.stroke();
      this.glow(this.touchX, this.touchY, size * (0.12 + p), this.dark ? '#649AFF' : '#FFFFFF', 0.7 * (1 - p));
      this.glow(x, y, size * (0.2 + p * 2), this.dark ? '#253560' : '#FFFFFF', p);
    }
    c.globalAlpha = 1;
  }
}
