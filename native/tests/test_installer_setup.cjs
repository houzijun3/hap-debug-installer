const { test } = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');
const tick = () => new Promise(resolve => setImmediate(resolve));

test('installer geometry matches the reference and respects navigation insets in landscape', () => {
  const { InstallerLayout } = loadEts('installer/InstallerLayout');
  const view = new InstallerLayout(443.5, 960, 32, 20);
  assert.deepEqual([view.iconTop, view.icon, view.nameY, view.loadingY, view.statusY, view.width,
    view.button, view.gap, view.bottom].map(v => Math.round(2 * v)), [239, 170, 473, 677, 720, 775, 94, 38, 94]);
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
  class Bridge {
    async connected() { return !f.offline; }
    async udid() { return 'test'; }
    connectionFailureMessage() { return '离线'; }
  }
  const { InstallerSetup } = loadEts('installer/InstallerSetup', {
    '../data/DeveloperAccount': { AccountSession: { clear: async () => { f.account = undefined; } } },
    '../data/AccountService': { AccountService: { current: async () => f.account } },
    '../data/DevEcoLogin': { DevEcoLogin: { login: async () => { f.logins++; return f.account; } } },
    '../jobs/InstallAccountRecovery': { InstallAccountRecovery: { resolved() {} } },
    '../jobs/JobScheduler': { JobScheduler: { runningJobIds: () => [] } },
    '../jobs/HdcDeviceBridge': { HdcDeviceBridge: Bridge },
    '../data/SigningIdentity': { SigningIdentityRecovery: { ensureForInstall: async () => {
      if (f.signingError) throw new Error('证书不可用'); return {};
    } } },
    './SelfRenewal': { SelfRenewal: { BUNDLE: 'self', prepare: async () => { f.own++; return {}; } } },
    './InstallationHistory': { InstallationHistory: { list: async () => f.rows } },
    './RenewalService': { RenewalService: { paused: () => holds.size > 0, busy: () => false,
      run: async () => { f.checks++; }, waitForCurrent: async () => {}, hold: key => holds.add(key), release: key => holds.delete(key) } }
  }, { AppStorage: { get: k => state.get(k), setOrCreate: (k, v) => state.set(k, v) } });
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
