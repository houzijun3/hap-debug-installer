import { displaySync } from '@kit.ArkGraphics2D';
import { display } from '@kit.ArkUI';
import { Motion } from './Motion';

// A single canvas keeps the drifting background continuous between steps.
export class GuideLights {
  readonly canvas: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private born: number = Date.now();
  private burst: number = 0;
  private touchX: number = 0;
  private touchY: number = 0;
  private timer: number = -1;
  private running: boolean = false;
  private sync?: displaySync.DisplaySync;
  private rates: number[] = [60, 30];
  private rateIndex: number = 0;
  private slowFrames: number = 0;
  private fastFrames: number = 0;
  dark: boolean = false;
  hero: boolean = true;
  reduced: boolean = false;
  ready: boolean = false;

  private onFrame = (info: displaySync.IntervalInfo): void => {
    if (!this.running || this.reduced) return;
    const started = Date.now();
    this.draw();
    const elapsed = Date.now() - started;
    const frameBudget = Math.max(1, (info.targetTimestamp - info.timestamp) / 1000000);
    if (elapsed >= frameBudget * 0.8) {
      this.slowFrames++;
      this.fastFrames = 0;
    } else if (elapsed < frameBudget * 0.4) {
      this.slowFrames = Math.max(0, this.slowFrames - 1);
      this.fastFrames++;
    } else {
      this.slowFrames = 0;
      this.fastFrames = 0;
    }
    if (this.slowFrames >= 5 && this.rateIndex > 0) {
      this.rateIndex--;
      this.slowFrames = 0;
      this.fastFrames = 0;
      this.configureRate();
    } else if (this.fastFrames >= 120 && this.rateIndex < this.rates.length - 1) {
      this.rateIndex++;
      this.fastFrames = 0;
      this.slowFrames = 0;
      this.configureRate();
    }
  };

  private configureRate(): void {
    if (!this.sync) return;
    const rate = this.rates[this.rateIndex];
    try { this.sync.setExpectedFrameRateRange({ min: rate, max: rate, expected: rate }); } catch (_) {}
  }

  private supportedRates(): number[] {
    try {
      const info = display.getDefaultDisplaySync();
      const source = info.supportedRefreshRates?.length ? info.supportedRefreshRates : [info.refreshRate];
      const unique = source.filter((rate: number, index: number) => Number.isFinite(rate) && rate >= 30 &&
        source.indexOf(rate) === index).sort((a: number, b: number) => a - b);
      if (unique.length > 0) return unique;
    } catch (_) {}
    return [60, 30];
  }

  start(): void {
    this.stop();
    if (!this.ready) return;
    this.running = true;
    this.draw();
    if (this.reduced) return;
    this.rates = this.supportedRates();
    this.rateIndex = this.rates.length - 1;
    this.slowFrames = 0;
    this.fastFrames = 0;
    try {
      this.sync = displaySync.create();
      this.configureRate();
      this.sync.on('frame', this.onFrame);
      this.sync.start();
    } catch (_) {
      try { this.sync?.off('frame', this.onFrame); } catch (_) {}
      try { this.sync?.stop(); } catch (_) {}
      this.sync = undefined;
      this.scheduleFallback();
    }
  }

  stop(): void {
    if (this.timer >= 0) clearTimeout(this.timer);
    this.timer = -1;
    this.running = false;
    if (this.sync) {
      try { this.sync.off('frame', this.onFrame); } catch (_) {}
      try { this.sync.stop(); } catch (_) {}
      this.sync = undefined;
    }
  }

  resetBurst(): void { this.burst = 0; }

  reveal(x: number, y: number): void {
    this.stop();
    if (!this.ready || this.reduced) return;
    this.touchX = x;
    this.touchY = y;
    this.burst = Date.now();
    this.start();
  }

  private scheduleFallback(delay: number = 16): void {
    if (!this.running || this.reduced || this.sync) return;
    this.timer = setTimeout(() => {
      this.timer = -1;
      if (!this.running || this.reduced || this.sync) return;
      this.draw();
      this.scheduleFallback();
    }, delay);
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
    const drift = Math.sin(t * 0.13 + 1.4) * size * 0.025;
    this.orb(w * 0.85 + dx, h * 0.11, size * 0.39, this.dark ? '#477EC8' : '#74ABFA', 0.76);
    this.orb(dx + drift, h * 0.395 + dy, size * 0.20, this.dark ? '#386899' : '#89B8FF', 0.53);
    this.orb(w * 0.98 - drift, h * 0.76 - dy, size * 0.26, this.dark ? '#3B5D91' : '#B0C9ED', 0.54);
    this.orb(w * 0.18 - drift, h * 0.88 + dx * 0.45, size * 0.16,
      this.dark ? '#294B7A' : '#C4D9FF', this.hero ? 0.24 : 0.16);
    if (p > 0) {
      c.strokeStyle = '#FFFFFF'; c.globalAlpha = 1 - p; c.lineWidth = 2;
      c.beginPath(); c.arc(this.touchX, this.touchY, Math.sqrt(p) *
        Math.hypot(Math.max(this.touchX, w - this.touchX), Math.max(this.touchY, h - this.touchY)),
        0, 2 * Math.PI); c.stroke();
      this.glow(this.touchX, this.touchY, size * (0.12 + p), this.dark ? '#649AFF' : '#FFFFFF', 0.7 * (1 - p));
      this.glow(w / 2, h / 2, size * (0.2 + p * 2), this.dark ? '#253560' : '#FFFFFF', p);
    }
    c.globalAlpha = 1;
  }
}
