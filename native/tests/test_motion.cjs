const { test } = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');

const { Motion } = loadEts('theme/Motion', {}, {
  Curve: { EaseOut: 'ease-out' }, TransitionEffect: { IDENTITY: 'none' }
});

test('the final selection capsule remains inside the strip after resizing or changing filters', () => {
  for (const width of [0, 228, 307.5, 440, 712]) {
    for (const count of [2, 3]) {
      const size = Motion.indicatorWidth(width, count);
      assert.ok(size >= 0);
      if (!width) assert.equal(size, 0);
      else assert.ok(Math.abs((size + 4) * (count - 1) + size - width) < 0.001);
    }
  }
});

test('reduced motion skips presses, delayed entrances and both push and split transitions', () => {
  for (const effect of [Motion.spring(true, 100), Motion.ease(420, true, 150)]) {
    assert.equal(effect.duration, 0);
    assert.equal(effect.delay, 0);
  }
  assert.equal(Motion.press(true), null);
  for (const split of [true, false]) assert.equal(Motion.slide(split, true), 'none');
  assert.equal(Motion.row(3, true, true), 'none');
});

function fixture() {
  let now = 1000, next = 0, sync;
  const timers = new Map();
  class Canvas {
    width = 400;
    height = 800;
    arcs = [];
    createRadialGradient() { return { addColorStop() {} }; }
    clearRect() { this.arcs = []; this.fills = []; }
    fills = [];
    fillRect(x, y) { this.fills.push([x, y]); }
    beginPath() {}
    arc(x, y, radius) { this.arcs.push({ x, y, radius }); }
    fill() {}
    stroke() {}
  }
  const { GuideLights } = loadEts('theme/GuideLights', { './Motion': { Motion },
    '@kit.ArkUI': { display: { getDefaultDisplaySync: () =>
      ({ refreshRate: 60, supportedRefreshRates: [60, 90, 120] }) } },
    '@kit.ArkGraphics2D': { displaySync: { create() {
      const handlers = new Map();
      sync = { rate: undefined, running: false, setExpectedFrameRateRange(range) { this.rate = range.expected; },
        on(_event, callback) { handlers.set(callback, callback); },
        off(_event, callback) { if (callback) handlers.delete(callback); else handlers.clear(); },
        start() { this.running = true; }, stop() { this.running = false; },
        frame() { for (const callback of handlers.values()) callback({ timestamp: now * 1000000,
          targetTimestamp: (now + 8) * 1000000 }); } };
      return sync;
    } } } }, {
    Date: { now: () => now },
    RenderingContextSettings: class {}, CanvasRenderingContext2D: Canvas,
    setTimeout(callback) { timers.set(++next, callback); return next; },
    clearTimeout(id) { timers.delete(id); }
  });
  return { lights: new GuideLights(), timers, currentSync: () => sync, tick(ms) {
    now += ms;
    if (sync?.running) sync.frame();
    else for (const callback of [...timers.values()]) callback();
  } };
}

test('guide has one drawing loop while visible and none before canvas readiness, when reduced or after hide', () => {
  const { lights, timers, tick, currentSync } = fixture();
  lights.start();
  assert.equal(timers.size, 0);
  lights.ready = true;
  for (let i = 0; i < 10; i++) {
    lights.start();
    lights.start();
    assert.equal(timers.size, 0);
    assert.equal(currentSync().running, true);
    assert.equal(currentSync().rate, 120);
    const frame = lights.canvas.fills;
    assert.equal(frame.length, 4);
    tick(200);
    assert.notDeepEqual(lights.canvas.fills, frame);
    lights.reduced = true;
    lights.start();
    assert.equal(timers.size, 0);
    assert.equal(currentSync().running, false);
    assert.equal(lights.canvas.arcs.length, 0);
    lights.reduced = false;
    lights.start();
    lights.stop();
    assert.equal(timers.size, 0);
  }
});

test('the welcome ripple expands from the tap to the far corner and resets after a routing retry', () => {
  const { lights, tick } = fixture();
  lights.ready = true;
  lights.hero = false;
  lights.start();
  lights.reveal(50, 120);
  tick(100);
  const first = lights.canvas.arcs[0];
  assert.equal(first.x, 50);
  assert.equal(first.y, 120);
  tick(Motion.burst - 100);
  const last = lights.canvas.arcs[0];
  assert.ok(last.radius > first.radius);
  assert.equal(last.radius, Math.hypot(350, 680));
  lights.resetBurst();
  tick(33);
  assert.equal(lights.canvas.arcs.length, 0);
  lights.stop();
});

const { DetailsTransition } = loadEts('installer/DetailsTransition', { '../theme/Motion': { Motion } });

function detailsFixture() {
  const panel = new DetailsTransition();
  const animations = [];
  const ui = { animateTo(options, change) {
    assert.ok(panel.mounted && panel.moving, 'review must be locked before either animation');
    animations.push(options);
    change();
  }};
  return { panel, animations, ui };
}

test('package details keep review locked until the return finishes and ignore repeated taps', () => {
  const { panel, animations, ui } = detailsFixture();
  for (let i = 0; i < 3; ++i) {
    panel.move(ui, true, false);
    panel.move(ui, true, false);
    assert.equal(animations.length, 1);
    const enter = animations.shift();
    assert.equal(enter.duration, 320);
    assert.equal(panel.progress, 1);
    enter.onFinish();
    assert.ok(panel.mounted && !panel.moving);
    panel.move(ui, false, false);
    panel.move(ui, false, false);
    panel.move(ui, true, false);
    assert.equal(animations.length, 1);
    const leave = animations.shift();
    assert.equal(leave.duration, 280);
    assert.ok(panel.mounted && panel.moving);
    leave.onFinish();
    assert.ok(!panel.mounted && !panel.moving);
    assert.equal(panel.progress, 0);
  }
});

test('back during entry reverses the animation and stale callbacks cannot reopen a dismissed package', () => {
  const { panel, animations, ui } = detailsFixture();
  panel.move(ui, true, false);
  panel.move(ui, false, false);
  animations[0].onFinish();
  assert.ok(panel.moving && panel.mounted);
  assert.equal(panel.progress, 0);
  animations[1].onFinish();
  assert.equal(panel.mounted, false);
  panel.move(ui, true, false);
  panel.settle(false);
  animations[2].onFinish();
  assert.equal(panel.mounted, false);
  assert.equal(panel.progress, 0);
});

test('a previous package returning late cannot unlock a new package review', () => {
  const { panel, animations, ui } = detailsFixture();
  panel.move(ui, true, true);
  panel.move(ui, false, false);
  panel.settle(false);
  panel.move(ui, true, false);
  animations[0].onFinish();
  assert.ok(panel.moving && panel.mounted);
  animations[1].onFinish();
  assert.ok(!panel.moving && panel.mounted);
});

test('reduced motion, instant completion and animation failure always leave a usable page', () => {
  const { panel, animations, ui } = detailsFixture();
  for (const open of [true, false]) {
    panel.move(ui, open, true);
    assert.equal(panel.mounted, open);
    assert.equal(panel.moving, false);
  }
  assert.equal(animations.length, 0);
  panel.move({ animateTo(options, change) { change(); options.onFinish(); } }, true, false);
  assert.ok(panel.mounted && !panel.moving);
  panel.move({ animateTo() { throw Error('no animation'); } }, false, false);
  assert.ok(!panel.mounted && !panel.moving);
});
