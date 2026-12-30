const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(process.env.QINGQI_TYPESCRIPT ||
  '/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript/lib/typescript.js');
const tick = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve; const promise = new Promise(yes => { resolve = yes; }); return { promise, resolve };
}
function fixture(configure = true) {
  const f = { jobs: [], rows: [], running: [], linked: true, busy: false, releases: 0, stops: 0, host: true,
    remote:false,nativeBusy:false,timers:new Map(), restores: [], resumed: [], storage: new Map(), reads: () => Promise.resolve(f.jobs) };
  const AppStorage = { get: key => f.storage.get(key), setOrCreate: (key, value) => f.storage.set(key, value) };
  f.feedback = require('./load_ets.cjs').loadEts('jobs/LinkFeedback', {}, { AppStorage });
  f.phase = () => f.storage.get('wirelessDebugPhase');
  f.network = { signature: 'wifi-1', subscribe: () => 1, unsubscribe() {} };
  const Bridge = class {
    static busy() { return f.busy; }
    static deviceLinked() { return f.linked; }
    static cancelDiscovery(){}
    static hasSessions(){return f.linked||f.remote;}
    static releasePending=false;
    static setLinkHandler(callback) { f.linkChanged = callback; }
    static setIdleHandler(callback) { f.idle = callback; }
    static hasHostWork() { return !!f.work; }
    static needsShutdown() { return f.host || f.linked || f.remote || Bridge.releasePending; }
    static async shutdownHost(path, allowed) {
      await Promise.resolve();
      if (f.busy || !allowed()) return false;
      assert.equal(path, '/files');
      if (f.stopGate) await f.stopGate.promise;
      if (f.nativeBusy) { Bridge.releasePending = true; return false; }
      Bridge.releasePending = false;
      if (f.linked || f.remote) f.releases++;
      f.host = f.linked = f.remote = false;
      f.stops++;
      return true;
    }
    async savedPort(){return 54321;}
    restoreSavedLink(allowed) {
      const work = deferred(); f.restores.push({ allowed, ...work });
      return work.promise.then(result => {
        if (result === true) f.linked = true;
        return typeof result === 'string' ? result : result ? 'connected' : 'failed';
      });
    }
  };
  const exports = {};
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(path.join(__dirname,
    '../entry/src/main/ets/jobs/WirelessDebugLifecycle.ets'), 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText, { exports, setTimeout:fn=>{const id=f.timers.size+1;f.timers.set(id,fn);return id;},clearTimeout:id=>f.timers.delete(id),AppStorage,
    require: name => ({
      './LinkFeedback': f.feedback,
      './DeviceNetwork': { DeviceNetwork: f.network },
      './FixedDebugPort': { FixedDebugPort: { configure() {}, dispose() {}, idle() {}, onForeground() {}, onBackground() {} } },
      './ForegroundIdle': { ForegroundIdle: { defer: (_key, fn) => f.defer ? f.deferred = fn : fn(), cancel() {} } },
      './HdcDeviceBridge': { HdcDeviceBridge: Bridge },
      './JobStore': { JobStore: { open: async () => ({ listAll: () => f.reads() }) } },
      './JobScheduler': { JobScheduler: { runningJobIds: () => f.running } },
      './InstallTaskState': { InstallTaskState: {
        snapshot: () => f.rows, unsubscribe: () => { f.changed = undefined; }, subscribe: callback => { f.changed = callback; return 1; } } },
      './InstallJob': { InstallStage: { WAITING_DEVICE: 'waiting_device' } },
      './RecoveryPlanner': { isPending: stage => stage !== 'installed' && stage !== 'terminal_error' },
      './InstallCoordinator': { InstallCoordinator: {
        conditionReady: async (_, stage) => { f.resumed.push(stage); } } }
    })[name] || {} });
  f.lifecycle = exports.WirelessDebugLifecycle; if (configure) f.lifecycle.configure({filesDir:'/files'}); return f;
}
test('background with no tasks releases the idle device link', async () => {
  const f = fixture(); f.lifecycle.onBackground(); await tick();
  assert.equal(f.releases, 1); assert.equal(f.linked, false);
});
test('foreground return prevents background release and cancels a queued busy-release retry',async()=>{
 const f=fixture();f.nativeBusy=true;f.lifecycle.onBackground();await tick();assert.equal(f.timers.size,1);
 f.lifecycle.onForeground();assert.equal(f.timers.size,0);await tick();f.nativeBusy=false;f.restores[0].resolve(true);await tick();assert.equal(f.releases,0);
});
test('running work protects the link; paused jobs alone do not keep it forever',async()=>{
 const f=fixture();f.running=['task'];f.lifecycle.onBackground();await tick();assert.equal(f.releases,0);
 f.running=[];f.jobs=[{stage:'waiting_account'}];f.changed();await tick();assert.equal(f.releases,1);
});
test('a scan/native operation keeps the link until its idle signal', async () => {
  const f = fixture(); f.busy = true; f.lifecycle.onBackground(); await tick();
  assert.equal(f.releases, 0);
  f.busy = false; f.idle(); await tick(); assert.equal(f.releases, 1);
});
test('foreground reconnect coalesces events and wakes device-paused tasks only on success', async () => {
  const f = fixture(); f.linked = false; f.lifecycle.onForeground(); f.lifecycle.onForeground();await tick();
  assert.equal(f.restores.length, 1); assert.equal(f.phase(), 'restoring');
  assert.equal(f.restores[0].allowed(), true);
  f.restores[0].resolve(true); await tick();
  assert.equal(f.phase(), 'connected');
  assert.deepEqual(f.resumed, ['waiting_device']); assert.equal(f.storage.get('wirelessLinkRevision'), 1);
  f.lifecycle.onForeground();await tick(); f.restores[1].resolve(false); await tick();
  assert.equal(f.resumed.length, 1); assert.equal(f.storage.get('wirelessLinkRevision'), 1);
});
test('a connection completing after background does not publish a stale foreground success', async () => {
  const f = fixture(); f.linked = false; f.lifecycle.onForeground();await tick(); f.lifecycle.onBackground();
  assert.equal(f.restores[0].allowed(), false);
  f.restores[0].resolve(true); await tick(); await tick();
  assert.equal(f.storage.get('wirelessLinkRevision'), undefined);
  assert.equal(f.resumed.length, 0); assert.equal(f.releases, 1);
});
test('rapid background and foreground transitions schedule one fresh restore after the stale one', async () => {
  const f = fixture(); f.linked = false; f.lifecycle.onForeground();await tick(); f.lifecycle.onBackground();
  f.lifecycle.onForeground(); f.restores[0].resolve(false); await tick();
  assert.equal(f.restores.length, 2); assert.equal(f.restores[1].allowed(), true);
  f.restores[1].resolve(true); await tick();
  assert.equal(f.storage.get('wirelessLinkRevision'), 1); assert.equal(f.resumed.length, 1);
});

test('remote-only idle sessions are also released after background',async()=>{
 const f=fixture();f.linked=false;f.remote=true;f.lifecycle.onBackground();await tick();assert.equal(f.releases,1);assert.equal(f.remote,false);
});
test('native lock contention retains connection state and schedules bounded release retries',async()=>{
 const f=fixture();f.nativeBusy=true;f.lifecycle.onBackground();await tick();assert.equal(f.linked,true);assert.equal(f.timers.size,1);
 f.nativeBusy=false;const fn=[...f.timers.values()][0];f.timers.clear();fn();await tick();assert.equal(f.releases,1);assert.equal(f.timers.size,0);
});

test('permanent native contention stops after the bounded retry sequence and a later idle event can finish release',async()=>{
 const f=fixture();f.nativeBusy=true;f.lifecycle.onBackground();await tick();
 for(let i=0;i<8;i++){const callbacks=[...f.timers.values()];f.timers.clear();callbacks.forEach(fn=>fn());await tick();}
 assert.equal(f.timers.size,0);assert.equal(f.releases,0);assert.equal(f.linked,true);
 f.nativeBusy=false;f.idle();await tick();assert.equal(f.releases,1);
});

test('failed saved-port restoration has one physical-network budget across repeated foreground events',async()=>{
 const f=fixture();f.linked=false;
 for(let i=0;i<3;i++){f.lifecycle.onForeground();await tick();f.restores[i].resolve(false);await tick();}
 for(let i=0;i<10;i++){f.lifecycle.onForeground();await tick();}
 assert.equal(f.restores.length,3);
 f.linked=true;f.lifecycle.onForeground();await tick();assert.equal(f.restores.length,4);f.restores[3].resolve(true);await tick();
});

test('background releases a host even after failed connections in the same background period', async () => {
  const f = fixture();
  f.linked = false;
  f.lifecycle.onBackground(); await tick();
  assert.equal(f.stops, 1);
  f.idle(); await tick();
  assert.equal(f.stops, 1);
  f.host = true; f.idle(); await tick();
  assert.equal(f.stops, 2);
});

test('last window disposal waits for background work and releases its observers', async () => {
  const f = fixture();
  f.work = true; f.lifecycle.onBackground(); f.lifecycle.dispose(); await tick();
  assert.equal(f.stops, 0);
  f.work = false; f.busy = true; f.idle(); await tick();
  assert.equal(f.stops, 0);
  f.busy = false; f.idle(); await tick();
  assert.equal(f.stops, 1);
  assert.equal(f.idle, undefined);
  assert.equal(f.changed, undefined);
});

test('a new foreground owner waits for in-flight shutdown before restoring its link', async () => {
  const f = fixture(); f.stopGate = deferred();
  f.lifecycle.onBackground(); await tick(); f.lifecycle.dispose();
  f.lifecycle.configure({filesDir:'/files'}); f.lifecycle.onForeground(); await tick();
  assert.equal(f.restores.length, 0);
  f.stopGate.resolve(); await tick();
  assert.equal(f.stops, 1);
  assert.equal(f.restores.length, 1);
  f.restores[0].resolve(true); await tick();
  assert.equal(f.linked, true);
  assert.equal(typeof f.idle, 'function');
});

test('return before native shutdown cancels the stale request', async () => {
  const f = fixture(); f.lifecycle.onBackground(); f.lifecycle.onForeground(); await tick();
  assert.equal(f.stops, 0);
  assert.equal(f.restores.length, 1);
  f.restores[0].resolve(true); await tick();
  assert.equal(f.linked, true);
});

test('setup does not start a restore and only the last guide window releases HDC', async () => {
  const f = fixture(false);
  const main = { filesDir: '/files', abilityInfo: { name: 'EntryAbility' } };
  const file = { filesDir: '/files', abilityInfo: { name: 'InstallAbility' } };
  f.lifecycle.guideFocus(main); f.lifecycle.guideFocus(file);
  f.lifecycle.guideBlur(main); f.lifecycle.guideBlur(main); await tick();
  assert.equal(f.stops, 0);
  f.lifecycle.guideBlur(file); await tick();
  assert.equal(f.stops, 1);
  assert.equal(f.restores.length, 0);
  assert.equal(f.idle, undefined);
});

test('main and installation windows share one host, including a background update after shutdown', async () => {
  const { loadEts } = require('./load_ets.cjs');
  const ops = [];
  const ack = deferred();
  const { HdcDeviceBridge: Bridge } = loadEts('jobs/HdcDeviceBridge', {
    'libhap_core.so': { hdcCommand: async (_, op) => {
      ops.push(op);
      if (op === 4) await ack.promise;
      return '';
    } }
  });
  const idle = { onForeground() {}, onBackground() {}, defer() {}, cancel() {} };
  const module = loadEts('jobs/WirelessDebugLifecycle', {
    './LinkFeedback': loadEts('jobs/LinkFeedback', {}, { AppStorage: { setOrCreate() {} } }),
    './HdcDeviceBridge': { HdcDeviceBridge: Bridge },
    './ForegroundIdle': { ForegroundIdle: idle },
    './InstallTaskState': { InstallTaskState: { subscribe: () => 1, unsubscribe() {}, snapshot: () => [] } },
    './FixedDebugPort': { FixedDebugPort: { configure() {}, onForeground() {}, onBackground() {}, idle() {}, dispose() {} } },
    './JobScheduler': { JobScheduler: { runningJobIds: () => [] } }
  });
  const service = { configure() {}, dispose() {}, onForeground() {} };
  const { InstallerRuntime: runtime } = loadEts('installer/InstallerRuntime', {
    '@kit.BasicServicesKit': { deviceInfo: { productModel: 'test', marketName: 'test' } },
    '../jobs/DeviceInstallTarget': { DeviceInstallTarget: { displayFact: value => value } },
    '../jobs/WirelessDebugLifecycle': module,
    '../jobs/DeviceNetwork': { DeviceNetwork: { start: async () => {}, subscribe: () => 1, unsubscribe() {}, dispose() {} } },
    '../jobs/ForegroundIdle': { ForegroundIdle: idle },
    '../jobs/InstallCoordinator': { InstallCoordinator: service },
    '../jobs/BackgroundInstallTask': { BackgroundInstallTask: service },
    '../data/AccountService': { AccountService: service }
  });
  const main = { filesDir: '/files', abilityInfo: { name: 'EntryAbility' } };
  const file = { filesDir: '/files', abilityInfo: { name: 'InstallAbility' } };
  runtime.foreground(main); runtime.foreground(file);
  const bridge = new Bridge(main);
  await bridge.command(2);
  runtime.dispose(file); await tick();
  assert.deepEqual(ops, [2]);
  runtime.background(main); await tick();
  assert.deepEqual(ops, [2, 25, 29]);
  const job = Bridge.withHostWork(async () => {
    await bridge.command(2); await tick();
    await bridge.command(4);
  });
  await tick(); await tick();
  runtime.dispose(main); await tick();
  assert.deepEqual(ops, [2, 25, 29, 2, 4]);
  ack.resolve(); await job; await tick();
  assert.deepEqual(ops, [2, 25, 29, 2, 4, 29]);
  assert.equal(Bridge.needsShutdown(), false);
});

test('home stays quiet before the deferred probe and discards errors from an older foreground', async () => {
  const f = fixture(); f.defer = true; f.linked = false;
  f.lifecycle.onForeground();
  assert.equal(f.phase(), 'waiting');
  assert.equal(f.restores.length, 0);
  f.deferred(); await tick();
  assert.equal(f.phase(), 'restoring');
  const stale = f.feedback.LinkFeedback.current;
  const attempt = stale.startSetup();
  f.lifecycle.onBackground(); f.lifecycle.onForeground();
  f.restores[0].resolve('failed'); stale.finishSetup(attempt, 'authorization'); await tick();
  assert.equal(f.phase(), 'waiting');
  f.deferred(); await tick(); f.restores[1].resolve('authorization'); await tick();
  assert.equal(f.phase(), 'authorization');
  f.lifecycle.onBackground(); await tick();
  assert.equal(f.phase(), 'idle');
  f.lifecycle.onForeground(); f.deferred(); await tick(); f.restores[2].resolve(true); await tick();
  assert.equal(f.phase(), 'connected');
  assert.deepEqual(f.resumed, ['waiting_device']);
});

test('editing, busy work and obsolete network probes cannot exhaust the failure budget', async () => {
  const f = fixture(); f.linked = false;
  f.storage.set('deviceAddressEditing', true); f.lifecycle.onForeground(); await tick();
  f.storage.clear(); f.running = ['install']; f.lifecycle.onForeground(); await tick();
  assert.equal(f.phase(), 'idle');
  assert.equal(f.restores.length, 0);
  f.running = [];
  for (let i = 0; i < 4; i++) {
    f.lifecycle.onForeground(); await tick(); f.restores[i].resolve('idle'); await tick();
    assert.equal(f.phase(), 'idle');
  }
  f.lifecycle.onForeground(); await tick(); f.network.signature = 'wifi-2';
  f.restores[4].resolve('failed'); await tick();
  assert.equal(f.phase(), 'idle');
  f.lifecycle.onForeground(); await tick(); f.restores[5].resolve(false); await tick();
  assert.equal(f.phase(), 'failed');
});

test('a busy restore still shows the live connection and old foreground observers detach', async () => {
  const f = fixture(); f.running = ['install']; f.lifecycle.onForeground(); await tick();
  assert.equal(f.phase(), 'connected');
  const stale = f.linkChanged;
  f.linked = false; f.linkChanged();
  assert.equal(f.phase(), 'idle');
  f.lifecycle.onBackground(); await tick();
  assert.equal(f.linkChanged, undefined);
  f.lifecycle.onForeground(); await tick();
  f.linked = true; stale();
  assert.equal(f.phase(), 'idle');
  f.linkChanged(); assert.equal(f.phase(), 'connected');
  assert.equal(f.restores.length, 0);
  assert.equal(f.resumed.length, 0);
  assert.equal(f.storage.get('wirelessLinkRevision'), undefined);
});
