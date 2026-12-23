const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { loadEts } = require('./load_ets.cjs');
const tick = () => new Promise(resolve => setImmediate(resolve));

test('worker stop cancels queued tasks only for that worker; stale completion cannot release its successor', async () => {
  const { TaskRegistry: tasks, TaskOwner } = loadEts('jobs/TaskRegistry');
  const worker = new TaskOwner();
  const a = tasks.begin('app:a'), b = tasks.begin('app:b', worker);
  assert.equal(tasks.begin('app:a', worker), undefined);
  let resolve, entered = false;
  const active = tasks.phase('signing', 1, a, () => new Promise(done => { resolve = done; }));
  const waiting = tasks.phase('signing', 1, b, async () => { entered = true; });
  await tick();
  worker.stop();
  await assert.rejects(waiting, /取消/);
  assert.equal(tasks.begin('app:c', worker), undefined);
  b.finish();
  const retry = tasks.begin('app:b');
  b.finish();
  assert.ok(retry.active() && a.active());
  resolve();
  await active;
  assert.equal(entered, false);
  assert.equal(tasks.resources.lanes.size, 0);
});

for (const [name, cap] of [['check', 3], ['download', 2], ['inspect', 2]]) {
  test(name + ' limits parallel work and releases permits on failure', async () => {
    const { TaskRegistry: tasks } = loadEts('jobs/TaskRegistry');
    let active = 0, peak = 0;
    const result = await Promise.allSettled(Array.from({length:9}, (_, i) =>
      tasks.phase(name, cap, undefined, async () => {
        peak = Math.max(peak, ++active);
        await tick();
        active--;
        if (!i) throw Error('read failed');
      })));
    assert.equal(peak, cap);
    assert.equal(result.filter(r => r.status === 'rejected').length, 1);
    assert.equal(tasks.resources.lanes.size, 0);
  });
}

test('progress restarts only the idle clock; both stream deadlines dispose timers', async () => {
  for (const duration of [30000, 720000]) {
    const timers = new Map();
    let id = 0;
    const { Deadline } = loadEts('jobs/Deadline', {}, {
      setTimeout: (fn, ms) => { timers.set(++id, {fn, ms}); return id; },
      clearTimeout: key => timers.delete(key)
    });
    const d = new Deadline();
    const result = d.stream(() => new Promise(() => {}));
    d.touch();
    assert.ok(!timers.has(1) && timers.has(2));
    assert.equal(timers.size, 2);
    [...timers.values()].find(x => x.ms === duration).fn();
    await assert.rejects(result, e => e.code === 2300028);
    assert.equal(timers.size, 0);
  }
});

test('queue timeout cannot execute later or bypass a live install', async () => {
  let unblock;
  const calls = [];
  const { HdcDeviceBridge: Bridge } = loadEts('jobs/HdcDeviceBridge', {
    'libhap_core.so': { hdcCommand: async (_, op) => {
      calls.push(op);
      if (op === 4) await new Promise(resolve => { unblock = resolve; });
      return 'ok';
    }}
  });
  const bridge = new Bridge({});
  const install = bridge.command(4);
  await tick();
  await assert.rejects(bridge.command(3, 'x', undefined, Date.now() + 10), /超时/);
  const after = bridge.command(6);
  await tick();
  assert.deepEqual(calls, [4]);
  unblock();
  await Promise.all([install, after]);
  assert.deepEqual(calls, [4, 6]);
  assert.equal(Bridge.commands, 0);
});

test('scheduler cleanup survives observer, persistence and background release faults', async () => {
  const { JobScheduler: scheduler } = loadEts('jobs/JobScheduler', {
    './InstallTaskState': { InstallTaskState: {
      setWaiting(){ throw Error('observer'); },
      setRunning(_, running){ if (!running) throw Error('observer'); }
    }},
    './InstallReconnect': { InstallReconnect: {clear(){}} },
    './InstallConfirmation': { InstallConfirmation: {clear(){}} },
    './JobStore': { JobStore: {} },
    './JobCancellation': loadEts('jobs/JobCancellation'),
    './BackgroundInstallTask': { BackgroundInstallTask: {
      acquire: async () => {}, release: async () => { throw Error('release'); }
    }}
  });
  let unblock;
  const first = scheduler.runExclusive('first', () => new Promise(resolve => { unblock = resolve; }));
  await tick();
  let started = false;
  const second = scheduler.runExclusive('next', async () => { started = true; });
  const cancelled = assert.rejects(second, /取消/);
  await tick();
  await assert.rejects(scheduler.cancel({}, {cancel: async () => {throw Error('disk');}}, {id:'next'}), /disk/);
  await cancelled;
  unblock();
  await first;
  await tick();
  assert.equal(started, false);
  assert.equal(scheduler.isRunning('next'), false);
  assert.equal(await scheduler.runExclusive('next', async () => 42), 42);
});

test('standard AGPL and interface permission are separate in the packaged notices', () => {
  const read = path => readFileSync(join(__dirname, '../..', path), 'utf8').replaceAll('\r\n','\n').trim();
  const base = read('LICENSE'), extra = read('ADDITIONAL-PERMISSIONS.md');
  assert.match(base, /^GNU AFFERO GENERAL PUBLIC LICENSE/);
  assert.ok(!base.includes('HAP Debug Installer'));
  assert.ok(extra.includes('AGPL-3.0-only WITH AdditionRef-HAP-Debug-Installer-Interface'));
  const catalog = JSON.parse(read('native/entry/src/main/resources/rawfile/licenses/catalog.json'));
  for (const doc of [base, extra, read('LICENSE.QSStore'), read('sdk/LICENSE')]) {
    assert.ok(catalog.texts.some(text => text.trim() === doc));
  }
});

test('closing a page while a job drains keeps only that app reserved', async () => {
  const registry = loadEts('jobs/TaskRegistry');
  const tasks = registry.TaskRegistry;
  const handle = tasks.begin('app:a');
  handle.bind('job-a');
  const {JobScheduler} = loadEts('jobs/JobScheduler', {
    './TaskRegistry': registry, './JobStore': { JobStore: {} },
    './JobCancellation': loadEts('jobs/JobCancellation'),
    './InstallTaskState': { InstallTaskState: { setRunning(){} } },
    './BackgroundInstallTask': { BackgroundInstallTask: { acquire:async()=>{}, release:async()=>{} } }
  });
  let drain;
  const running = JobScheduler.runExclusive('job-a', () => new Promise(resolve => { drain = resolve; }));
  await tick();
  handle.cancel();
  handle.finish();
  assert.equal(tasks.begin('app:a'), undefined);
  assert.ok(tasks.begin('app:b'));
  drain();
  await running;
  assert.ok(tasks.begin('app:a'));
  assert.equal(tasks.job('job-a'), undefined);
});
