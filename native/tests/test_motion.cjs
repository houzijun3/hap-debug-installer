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
  let now = 1000, next = 0;
  const timers = new Map();
  class Canvas {
    width = 400;
    height = 800;
    arcs = [];
    createRadialGradient() { return { addColorStop() {} }; }
    clearRect() { this.arcs = []; }
    fillRect() {}
    beginPath() {}
    arc(x, y, radius) { this.arcs.push({ x, y, radius }); }
    fill() {}
    stroke() {}
  }
  const { GuideLights } = loadEts('theme/GuideLights', { './Motion': { Motion } }, {
    Date: { now: () => now },
    RenderingContextSettings: class {}, CanvasRenderingContext2D: Canvas,
    setInterval(callback) { timers.set(++next, callback); return next; },
    clearInterval(id) { timers.delete(id); }
  });
  return { lights: new GuideLights(), timers, tick(ms) {
    now += ms;
    for (const callback of timers.values()) callback();
  } };
}

test('guide has one drawing loop while visible and none before canvas readiness, when reduced or after hide', () => {
  const { lights, timers } = fixture();
  lights.start();
  assert.equal(timers.size, 0);
  lights.ready = true;
  for (let i = 0; i < 10; i++) {
    lights.start();
    lights.start();
    assert.equal(timers.size, 1);
    assert.ok(lights.canvas.arcs.length > 0);
    lights.reduced = true;
    lights.start();
    assert.equal(timers.size, 0);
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
