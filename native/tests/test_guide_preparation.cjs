const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(process.env.QINGQI_TYPESCRIPT || 'typescript');

const file = path.join(__dirname, '../entry/src/main/ets/pages/Welcome.ets');
const source = fs.readFileSync(file, 'utf8');
// Execute the page's actual lifecycle and async methods without compiling ArkUI builders.
const imports = source.match(/^import .*;$/gm).join('\n');
const body = source.split('struct Welcome {')[1].split('  @Builder')[0];
const code = ts.transpileModule(imports + '\nexport class Welcome {' +
  body.replace(/@\w+(?:\([^\n)]*\))?\s*/g, '') + '\n}', {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
}).outputText;
const step = { Welcome: 0, Privacy: 1, Login: 3, Verify: 4, Prepare: 5,
  Retain: 6, Tutorial: 7, Ready: 8, Complete: 9 };
const settle = async () => { await new Promise(resolve => setImmediate(resolve)); };
function deferred() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
function fixture() {
  const calls = { identity: 0, connect: 0 };
  const options = { checkpoint: step.Login, identity: async () => ({ certExpiry: 0 }),
    connect: async () => {}, account: { label: 'account', realNameVerified: true } };
  class Frame { watch() {} stop() {} }
  class Lights { draw() {} start() {} stop() {} }
  const modules = {
    '../installer/FirstRun': { GuideStep: step, FirstRun: {
      read: () => options.checkpoint, save: (_, value) => { options.checkpoint = value; },
      complete: () => options.checkpoint === step.Complete
    } },
    '../theme/InstallerWindow': { WindowInsets: class {}, InstallerWindow: Frame },
    '../theme/GuideLights': { GuideLights: Lights },
    '../data/SigningIdentity': { SigningIdentityRecovery: { ensureForInstall: async () => {
      calls.identity++; return options.identity();
    } } },
    '../installer/InstallerSetup': { InstallerSetup: { connect: async (_, port) => {
      calls.connect++; calls.port = port; await options.connect();
    } } },
    '../data/AccountService': { AccountService: {
      current: async () => options.account, refresh: async account => account
    } },
    '../data/PrivacyConsent': { PrivacyConsent: { configure() {} } },
    '../installer/InstallationHistory': { InstallationHistory: { defaultRetention: () => false } }
  };
  const exports = {};
  vm.runInNewContext(code, { exports, require: name => modules[name] || {},
    Scroller: class { scrollEdge() {} }, $r: value => value, Edge: { Top: 0 },
    AppStorage: { get: () => false }, setTimeout, clearTimeout, setInterval, clearInterval });
  const page = new exports.Welcome();
  page.ctx = () => ({});
  page.getUIContext = () => ({});
  page.introduce = () => {};
  page.tutorial = () => {};
  page.paint = () => {};
  page.active = true;
  page.shown = true;
  page.own = page.owner = 'EntryAbility';
  page.account = options.account;
  page.step = step.Login;
  return { page, calls, options };
}

test('entering preparation from login or optional certification starts once and waits for Next', async () => {
  for (const previous of [step.Login, step.Verify]) {
    const { page, calls } = fixture();
    page.step = previous;
    page.go(step.Prepare);
    assert.equal(calls.identity, 1);
    assert.ok(page.work);
    await settle();
    assert.equal(calls.connect, 1);
    assert.ok(page.certificate && page.linked);
    assert.equal(page.work, '');
    assert.equal(page.step, step.Prepare);
    page.show(step.Prepare);
    page.ownerChanged();
    page.onPageHide();
    page.onPageShow();
    assert.equal(calls.identity, 1);
    assert.equal(calls.connect, 1);
    page.go(step.Retain);
    assert.equal(page.step, step.Retain);
  }
});

test('entering while account verification holds the operation lock defers preparation', async () => {
  const { page, calls } = fixture();
  const accountCheck = deferred();
  const running = page.run('核对账号', async () => {
    page.go(step.Prepare);
    await accountCheck.promise;
  });
  assert.equal(calls.identity, 0);
  accountCheck.resolve();
  await running;
  await settle();
  assert.equal(calls.identity, 1);
  assert.equal(calls.connect, 1);
  assert.equal(page.work, '');
});

test('returning from developer certification starts preparation after account verification', async () => {
  const { page, options, calls } = fixture();
  options.checkpoint = step.Verify;
  page.step = step.Verify;
  page.returning = true;
  page.ownerChanged();
  await settle();
  assert.equal(page.step, step.Prepare);
  assert.equal(calls.identity, 1);
  assert.ok(page.linked);
});

test('expired login returns to login without attempting signing preparation', async () => {
  const { page, options, calls } = fixture();
  options.checkpoint = step.Prepare;
  options.account = undefined;
  page.account = undefined;
  page.ownerChanged();
  await settle();
  assert.equal(page.step, step.Login);
  assert.equal(calls.identity, 0);
  assert.equal(page.work, '');
});

test('cold checkpoint restoration validates the account then prepares once', async () => {
  for (const checkpoint of [step.Prepare, step.Retain, step.Ready]) {
    const { page, options, calls } = fixture();
    options.checkpoint = checkpoint;
    page.account = undefined;
    page.step = step.Welcome;
    page.ownerChanged();
    await settle();
    assert.equal(calls.identity, 1);
    assert.equal(calls.connect, 1);
    assert.equal(page.step, checkpoint);
    assert.equal(page.work, '');
  }
});

test('signing failure stays idle until explicit retry and duplicate retries are ignored', async () => {
  const { page, options, calls } = fixture();
  options.identity = async () => { throw Error('签名准备失败'); };
  page.go(step.Prepare);
  await settle();
  page.ownerChanged();
  page.show(step.Prepare);
  assert.equal(calls.identity, 1);
  const retry = deferred();
  options.identity = () => retry.promise;
  const attempt = page.run('正在准备', token => page.prepare(token));
  await page.run('正在准备', token => page.prepare(token));
  assert.equal(calls.identity, 2);
  retry.resolve({ certExpiry: 0 });
  await attempt;
  assert.equal(page.message, '');
  assert.ok(page.linked);
});

test('connection failure retries only the connection using the entered port', async () => {
  const { page, options, calls } = fixture();
  options.connect = async () => { throw Error('连接失败'); };
  page.go(step.Prepare);
  await settle();
  assert.ok(page.certificate);
  assert.equal(page.linked, false);
  page.ownerChanged();
  assert.equal(calls.connect, 1);
  options.connect = async () => {};
  page.port = ' 12345 ';
  await page.run('正在准备', token => page.prepare(token));
  assert.equal(calls.identity, 1);
  assert.equal(calls.connect, 2);
  assert.equal(calls.port, '12345');
  assert.ok(page.linked);
});

test('identity import pauses pending preparation and continues with the imported identity', async () => {
  const { page, calls } = fixture();
  page.importingIdentity = true;
  page.go(step.Prepare);
  assert.equal(calls.identity, 0);
  assert.equal(page.preparationPending, true);
  page.identityImported();
  await settle();
  assert.equal(calls.identity, 1);
  assert.ok(page.linked);
  page.identityImported();
  assert.equal(calls.identity, 1);
});

test('leaving the step discards late signing and connection results', async () => {
  for (const stage of ['identity', 'connect']) {
    const { page, options, calls } = fixture();
    const waiting = deferred();
    options[stage] = () => waiting.promise;
    page.go(step.Prepare);
    await settle();
    page.go(step.Login);
    waiting.resolve({ certExpiry: 0 });
    await settle();
    assert.equal(page.step, step.Login);
    assert.equal(page.work, '');
    assert.equal(page.linked, false);
    if (stage === 'identity') {
      assert.equal(page.certificate, '');
      assert.equal(calls.connect, 0);
    }
  }
});

test('destroyed pages and inactive guide owners discard late results', async () => {
  for (const destroy of [false, true]) {
    const { page, options } = fixture();
    const waiting = deferred();
    options.identity = () => waiting.promise;
    page.go(step.Prepare);
    if (destroy) page.aboutToDisappear();
    else { page.owner = 'InstallAbility'; page.ownerChanged(); }
    waiting.resolve({ certExpiry: 0 });
    await settle();
    assert.equal(page.certificate, '');
    assert.equal(page.linked, false);
  }
});

test('replaying the guide prepares once without overwriting first-run progress', async () => {
  const { page, options, calls } = fixture();
  options.checkpoint = step.Complete;
  page.replay = true;
  page.go(step.Prepare);
  await settle();
  page.ownerChanged();
  assert.equal(calls.identity, 1);
  assert.equal(options.checkpoint, step.Complete);
});
