const { test } = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');
const tick = () => new Promise(resolve => setImmediate(resolve));

test('installer geometry matches the reference and respects navigation insets in landscape', () => {
  const { InstallerLayout } = loadEts('installer/InstallerLayout');
  const view = new InstallerLayout(443.5, 960, 32, 20);
  assert.deepEqual([view.iconTop, view.icon, view.nameY, view.statusY, view.width,
    view.button, view.gap, view.bottom].map(v => Math.round(2 * v)), [239, 170, 473, 720, 775, 94, 38, 94]);
  const landscape = new InstallerLayout(844, 390, 35, 26);
  assert.ok(landscape.iconTop > 35 && landscape.bottom > 26);
  assert.ok(landscape.statusY + 16 < 390 - landscape.bottom - landscape.button * 2 - landscape.gap);
});

async function loginFixture() {
  const f = { saves: 0, replies: [], account: { userId: 'test', teamId: 'team', jwtToken: 'fixture' } };
  const server = { listen: async () => {}, close: async () => {}, on: (_, fn) => { f.connect = fn; } };
  const session = {
    async save(_, account) { f.saves++; if (f.saving) await f.saving; f.saved = account; },
    async load() { return f.readError ? undefined : f.saved; }
  };
  const { DevEcoLogin } = loadEts('data/DevEcoLogin', {
    '@kit.NetworkKit': { socket: { constructTCPSocketServerInstance: () => server } },
    '@kit.ArkTS': { util: { TextEncoder: class { encodeInto(s) { return Buffer.from(s); } }, TextDecoder: class { decodeToString(v) { return Buffer.from(v).toString(); } } } }, './DeveloperAccount': { AccountSession: session }
  }, { setTimeout(fn) { f.timeout = fn; return 1; }, clearTimeout() {} });
  DevEcoLogin.authorizeCallback = async () => { if (f.exchange) await f.exchange; return f.account; };
  f.result = DevEcoLogin.login({ startAbility: async () => {} }, 'CN');
  await tick();
  f.callback = (query = 'tempToken=fixture') => {
    let handler;
    f.connect({ on: (_, fn) => { handler = fn; }, send: async ({ data }) => f.replies.push(data), close: async () => {} });
    return handler({ message: Buffer.from(`GET /?${query} HTTP/1.1\r\n\r\n`) });
  };
  return f;
}
for (const event of ['quit', 'timeout']) test('late browser response after ' + event + ' does not write an account', async () => {
  const f = await loginFixture();
  let finish;
  f.exchange = new Promise(resolve => { finish = resolve; });
  const pending = f.callback();
  const rejected = assert.rejects(f.result, /取消|超时/);
  if (event === 'quit') await f.callback('quit=1'); else f.timeout();
  await rejected;
  finish(); await pending;
  assert.equal(f.saves, 0);
});
test('browser success waits for durable session and duplicate replies do not save twice', async () => {
  const f = await loginFixture();
  let finish;
  f.saving = new Promise(resolve => { finish = resolve; });
  const pending = f.callback();
  await tick(); await f.callback(); f.timeout();
  assert.ok(!f.replies.some(reply => reply.includes('登录成功')));
  finish(); await pending;
  assert.equal(await f.result, f.saved);
  assert.equal(f.saves, 1);
  assert.match(f.replies.at(-1), /登录成功/);
});
test('failed session readback cannot report success to browser', async () => {
  const f = await loginFixture();
  f.readError = true;
  const rejected = assert.rejects(f.result, /未能保存/);
  await f.callback(); await rejected;
  assert.ok(!f.replies.some(reply => reply.includes('登录成功')));
});

function setupFixture() {
  const state = new Map();
  const holds = new Set();
  const f = { state, account: { userId: 'user', teamId: 'team' }, rows: [], own: 0, checks: 0, logins: 0 };
  const AppStorage = { get: k => state.get(k), setOrCreate: (k, v) => state.set(k, v) };
  const feedback = loadEts('jobs/LinkFeedback', {}, { AppStorage });
  feedback.LinkFeedback.foreground(() => !!f.linked);
  f.link = feedback.LinkFeedback.current;
  f.phase = () => state.get('wirelessDebugPhase');
  class Bridge {
    failurePhase() { return f.failure || 'failed'; }
    static async withHostWork(work) { return work(); }
    async connected() {
      if (f.probe) return f.probe;
      f.linked = !f.offline;
      return f.linked;
    }
    async udid() { return 'test'; }
    connectionFailureMessage() { return '离线'; }
  }
  const { InstallerSetup } = loadEts('installer/InstallerSetup', {
    '../data/DeveloperAccount': { AccountSession: { clear: async () => { f.account = undefined; } } },
    '../data/AccountService': { AccountService: { current: async () => f.account } },
    '../data/DevEcoLogin': { DevEcoLogin: { login: async () => { f.logins++; return f.account; } } },
    '../jobs/InstallAccountRecovery': { InstallAccountRecovery: { resolved() {} } },
    '../jobs/JobScheduler': { JobScheduler: { runningJobIds: () => [] } },
    '../jobs/LinkFeedback': feedback,
    '../jobs/HdcDeviceBridge': { HdcDeviceBridge: Bridge },
    '../data/SigningIdentity': { SigningIdentityRecovery: { ensureForInstall: async () => {
      if (f.signingError) throw new Error('证书不可用'); return {};
    } } },
    './SelfRenewal': { SelfRenewal: { BUNDLE: 'self', prepare: async () => { f.own++; return {}; } } },
    './InstallationHistory': { InstallationHistory: { list: async () => f.rows, selfRemoved: async () => false } },
    './RenewalService': { RenewalService: { paused: () => holds.size > 0, busy: () => false,
      recoverFailures: async () => {}, run: async () => { f.checks++; }, waitForCurrent: async () => {}, hold: key => holds.add(key), release: key => holds.delete(key) } }
  }, { AppStorage });
  f.setup = InstallerSetup;
  return f;
}
test('shared login survives certificate failure and logout clears UI status', async () => {
  const f = setupFixture();
  const login = f.setup.login({});
  assert.equal(f.setup.login({}), login);
  await login; f.signingError = true; await f.setup.resume({});
  assert.equal(f.logins, 1); assert.equal(f.account.userId, 'user');
  assert.equal(f.state.get('identityStatus'), '证书不可用');
  await f.setup.logout({});
  assert.equal(f.account, undefined); assert.equal(f.state.get('selfStatus'), '等待登录');
});
test('reconnect retries preparation while later foreground visits still check expiry', async () => {
  const f = setupFixture(); f.offline = true;
  await f.setup.resume({}); assert.equal(f.own, 0);
  f.offline = false; await f.setup.resume({}); await f.setup.resume({});
  assert.equal(f.own, 1); assert.equal(f.checks, 3);
});
test('self preparation respects opt-out, pending receipt and account changes', async () => {
  for (const row of [{autoRenew: false}, {pendingJobId: 'pending'}, {account: 'other'}]) {
    const f = setupFixture();
    f.rows = [{bundleName: 'self', autoRenew: true, account: JSON.stringify(['user', 'team']), ...row}];
    await f.setup.resume({}); assert.equal(f.own, 0);
  }
});

test('installer fits phone, foldable, tablet, short split window and asymmetric cutouts', () => {
  const { InstallerLayout } = loadEts('installer/InstallerLayout');
  for (const width of [200, 240, 320, 390, 443.5, 600, 840, 1024, 1440]) {
    for (const height of [160, 280, 390, 560, 844, 960, 1280, 1920]) {
      for (const [top, bottom, left, right] of [[0, 0, 0, 0], [32, 20, 0, 0], [12, 24, 48, 0], [40, 54, 4, 40]]) {
        const v = new InstallerLayout(width, height, top, bottom, left, right);
        assert.ok(v.width > 0 && v.width <= v.contentWidth && v.contentWidth + left + right <= width);
        assert.ok(v.iconTop > top && v.icon <= v.contentWidth && v.bottom > bottom);
        assert.ok(v.nameY > v.iconTop + v.icon && v.statusY >= v.nameY + 42);
        assert.ok(v.button >= 42 && v.gap >= 10);
      }
    }
  }
});
test('approval only works for the verified job and current account and connection, once', () => {
  const jobs = loadEts('jobs/InstallJob');
  const state = new Map([['accountRevision', 4]]);
  const { InstallApproval } = loadEts('jobs/InstallCoordinator', { './InstallJob': jobs }, { AppStorage: state });
  const job = Object.assign(new jobs.InstallJob(), { id: 'local', stage: jobs.InstallStage.SIGNATURE_VERIFIED });
  const make = () => new InstallApproval(job, 4);
  const approval = make();
  assert.equal(approval.matches({ ...job, signedProfileSha256: 'other' }), false);
  assert.ok(approval.consume()); assert.ok(!approval.consume());
  const cancelled = make(); cancelled.cancel(); assert.ok(!cancelled.consume());
  const disconnected = make(); state.set('wirelessLinkRevision', 2); assert.ok(!disconnected.consume());
  const changed = make(); state.set('accountRevision', 5); assert.ok(!changed.consume());
  job.renewalRequestedAt = 1;
  assert.throws(make, /签名/);
});

test('unsigned installer updates are inspected before signing and only the signed output is verified', async () => {
  const calls = [];
  const jobs = loadEts('jobs/InstallJob');
  const { NativeJobRuntime } = loadEts('jobs/NativeJobRuntime', {
    './InstallJob': jobs, './JobRunner': loadEts('jobs/JobRunner', { './InstallJob': jobs }),
    './LocalBundles': { LocalBundles: { isSelfBundle: () => true } },
    './PackageArchive': { PackageArchive: { release() {} } },
    'libhap_core.so': { hasSigningBlock: () => false, verifyHap: async path => calls.push(path) }
  });
  const runtime = new NativeJobRuntime({}, {}, {}, {});
  const job = Object.assign(new jobs.InstallJob(), { bundleName: 'installer', versionCode: 10002,
    cachePath: 'unsigned.hap', signedPath: 'signed.hap', profileSha256: 'hash', signedProfileSha256: 'hash' });
  runtime.cacheVerifiedInThisRun = () => true;
  runtime.packagePath = async () => job.cachePath;
  runtime.packageIdentity = async () => ({ bundleName: job.bundleName, versionCode: job.versionCode });
  await runtime.verifyOriginalInstaller(job);
  assert.deepEqual(calls, []);
  await runtime.verifySignature(job);
  assert.deepEqual(calls, ['signed.hap']);
});

function fitReview(w, h, scale = 1, notes = 900, insets = [32,20,0,0]) {
  const { InstallerLayout, InstallerMeasurements, InstallerFit } = loadEts('installer/InstallerLayout');
  const layout = new InstallerLayout(w, h, ...insets);
  const sizes = Object.assign(new InstallerMeasurements(), {
    available: h - layout.bottom - layout.button * 2 - layout.gap,
    title: 62 * scale, status: Math.max(26,22 * scale), permission: 40 + 38 * scale,
    heading: 20 * scale, notes
  });
  const fit = new InstallerFit(layout, sizes, true, true, true);
  const total = fit.top + fit.icon + fit.nameGap + sizes.title + fit.statusGap + sizes.status +
    2 * fit.cardGap + sizes.permission + 40 + sizes.heading + Math.min(notes,fit.notesMax) + fit.bottom;
  return { layout, sizes, fit, total };
}

test('long notes stay inside the card on phones and tablets, including asymmetric safe areas', () => {
  for (const [w,h] of [[320,568],[320,600],[360,720],[375,812],[390,844],[443.5,960],[820,1180],[1280,800]]) {
    for (const inset of [[32,20,0,0],[40,34,12,0]]) {
      const { layout,sizes,fit,total } = fitReview(w,h,1,900,inset);
      assert.ok(total <= sizes.available, w+'x'+h+' overflowed by '+(total-sizes.available));
      assert.ok(fit.top >= inset[0]+6 && fit.icon >= 42 && fit.notesMax >= 63);
      assert.ok(layout.bottom >= inset[1]+8);
    }
  }
});

test('short notes shrink naturally; a large screen preserves the reference header', () => {
  const {fit,layout,total,sizes}=fitReview(443.5,960,1,21);
  assert.equal(fit.top,layout.iconTop);
  assert.equal(fit.icon,layout.icon);
  assert.equal(fit.cardGap,18);
  assert.ok(total < sizes.available-100);
  const big=fitReview(390,844,1.5);
  assert.ok(big.total <= big.sizes.available);
  assert.ok(big.fit.notesMax < fitReview(390,844).fit.notesMax);
});

test('short landscape and huge type keep a readable body and allow overflow above the actions', () => {
  for(const [w,h,scale] of [[844,390,1],[640,320,1.5],[320,480,2]]) {
    const {fit,total,sizes}=fitReview(w,h,scale);
    assert.ok(total>sizes.available);
    assert.equal(fit.icon,42);
    assert.equal(fit.top,38);
    assert.equal(fit.cardGap,8);
    assert.ok(fit.notesMax>=63);
  }
});

test('setup failures wait for the automatic probe and stay separate from renewal errors', async () => {
  const f = setupFixture(); f.offline = true; f.failure = 'authorization';
  await f.setup.resume({});
  assert.equal(f.state.get('selfStatus'), '等待本机连接');
  assert.equal(f.phase(), 'waiting');
  f.link.restore('restoring');
  assert.equal(f.phase(), 'restoring');
  f.link.restore('idle');
  assert.equal(f.phase(), 'authorization');
  f.offline = false;
  await f.setup.connect({});
  assert.equal(f.phase(), 'connected');
});

test('overlapping preparation hides transient failures until both paths settle', async () => {
  const f = setupFixture(); f.link.restore('restoring');
  const connect = f.setup.connect({});
  f.link.restore('failed');
  assert.equal(f.phase(), 'restoring');
  await connect;
  assert.equal(f.phase(), 'connected');
});

test('a late setup failure cannot replace a newer manual connection or its release', async () => {
  const f = setupFixture();
  f.link.restore('idle');
  let finish;
  f.probe = new Promise(resolve => { finish = resolve; });
  const old = assert.rejects(f.setup.connect({}), /离线/);
  f.probe = undefined;
  await f.setup.connect({});
  assert.equal(f.phase(), 'connected');
  f.linked = false;
  f.link.linkChanged();
  finish(false);
  await old;
  assert.equal(f.phase(), 'idle');
});
