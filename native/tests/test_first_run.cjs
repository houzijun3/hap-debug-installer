const { test } = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');

function fixture() {
  const storage = new Map();
  const globals = { AppStorage: { get: k => storage.get(k), setOrCreate: (k, v) => storage.set(k, v) } };
  const prefs = {
    getSync(k, fallback) { return this[k] ?? fallback; },
    putSync(k, v) { this[k] = v; },
    flushSync() { if (this.full) throw Error('disk full'); }
  };
  const platform = { preferences: { getPreferencesSync: () => prefs } };
  const reload = () => loadEts('installer/FirstRun', { '@kit.ArkData': platform,
    '../jobs/WirelessDebugLifecycle': { WirelessDebugLifecycle: { guideFocus() {}, guideBlur() {} } }
  }, globals);
  const guide = reload();
  const requests = loadEts('installer/InstallRequests', {}, globals);
  const calls = [];
  const runtime = {
    touch() {},
    visible: () => false,
    configure: () => calls.push('configure'),
    foreground: () => calls.push('foreground')
  };
  const kit = { UIAbility: class {}, ConfigurationConstant: { ColorMode: { COLOR_MODE_DARK: 1 } } };
  const window = loadEts('theme/InstallerWindow', {
    '@kit.AbilityKit': kit, '@kit.ArkData': platform, '../installer/FirstRun': guide,
    './Palette': { Palette: { forMode: () => ({ bg: '#fff' }) } }
  }, globals);
  const ability = name => {
    const { default: Ability } = loadEts('entryability/' + name, {
      '@kit.AbilityKit': kit, '../installer/FirstRun': guide, '../theme/InstallerWindow': window,
      '../installer/InstallRequests': requests, '../installer/InstallerRuntime': { InstallerRuntime: runtime },
      '../installer/InstallerSetup': { InstallerSetup: { resume: () => calls.push('resume') } }
    }, globals);
    const instance = new Ability();
    instance.context = { abilityInfo: { name }, config: { colorMode: 0 } };
    return instance;
  };
  const page = async app => {
    let result;
    const stage = {
      getMainWindowSync: () => ({ setWindowLayoutFullScreen: async () => {}, setWindowBackgroundColor() {}, setWindowSystemBarProperties: async () => {} }),
      loadContent: async url => { result = url; }
    };
    await window.InstallerWindow.load(stage, app.context, app.context.abilityInfo.name === 'InstallAbility');
    return result;
  };
  return { ...guide, reload, prefs, calls, storage, ability, page, ...requests };
}

test('interrupted setup resumes at its last durable step and a failed write cannot finish it', () => {
  const { FirstRun: f, GuideStep: s, prefs, reload } = fixture();
  for (const invalid of [-1, 3.5, '9', 999]) {
    prefs.step = invalid;
    assert.equal(f.read({}), s.Welcome);
  }
  assert.throws(() => f.save({}, s.Login));
  for (const step of [s.Privacy, s.Login, s.Prepare, s.Retain, s.Tutorial]) {
    f.save({}, step);
    assert.equal(reload().FirstRun.read({}), step);
  }
  assert.throws(() => f.save({}, s.Complete));
  f.save({}, s.Ready);
  prefs.full = true;
  assert.throws(() => f.save({}, s.Complete));
  assert.equal(f.read({}), s.Ready);
  prefs.full = false;
  f.save({}, s.Complete);
  f.save({}, s.Privacy);
  assert.equal(reload().FirstRun.complete({}), true);
});

test('legacy progress preserves consent, interrupted login and completed guides', () => {
  const { FirstRun: f, GuideStep: s, prefs, reload } = fixture();
  const checkpoints = [s.Welcome, s.Privacy, s.Login, s.Login, s.Verify, s.Prepare,
    s.Retain, s.Tutorial, s.Ready, s.Complete];
  for (const [value, step] of checkpoints.entries()) {
    prefs.step = value;
    assert.equal(reload().FirstRun.read({}), step);
    assert.equal(f.complete({}), value === 9);
  }
  prefs.step = 1;
  assert.throws(() => f.save({}, s.Prepare));
  prefs.full = true;
  assert.throws(() => f.save({}, s.Login));
  assert.equal(f.read({}), s.Privacy);
  prefs.full = false;
  prefs.step = 2;
  f.save({}, s.Prepare);
  assert.equal(f.read({}), s.Prepare);
});

test('only a negative verification result presents the optional certification step', () => {
  const { FirstRun: f, GuideStep: s } = fixture();
  assert.equal(f.afterLogin(false), s.Verify);
  assert.equal(f.afterLogin(true), s.Prepare);
  assert.equal(f.afterLogin(undefined), s.Prepare);
});

test('both entry points defer runtime, retain the HAP request and ignore a late background event', async () => {
  const { ability, calls, storage, prefs, GuideStep: s, page, InstallRequests } = fixture();
  const home = ability('EntryAbility'), open = ability('InstallAbility');
  home.onCreate({}); home.onForeground();
  open.onCreate({ uri: 'file://probe.hap' }); open.onForeground();
  home.onBackground();
  assert.equal(storage.get('guideOwner'), 'InstallAbility');
  assert.equal(await page(home), 'pages/Welcome');
  assert.equal(await page(open), 'pages/Welcome');
  assert.deepEqual(calls, []);
  prefs.step = s.Complete;
  open.onForeground();
  assert.equal(await page(open), 'pages/Installer');
  assert.equal(InstallRequests.current().uri, 'file://probe.hap');
  assert.deepEqual(calls, ['foreground']);
  home.onForeground();
  assert.equal(await page(home), 'pages/Index');
  assert.deepEqual(calls, ['foreground', 'foreground', 'resume']);
});

test('guide reserves safe space for both footer actions while resizing', () => {
  const { GuideLayout } = loadEts('theme/GuideLayout');
  for (const [width, height, top, bottom] of [[320,568,36,22],[360,780,38,26],[414,896,42,34],
    [768,380,20,12],[540,720,0,0],[1024,768,24,24],[1280,800,0,0]]) {
    const layout = new GuideLayout(width, height, top, bottom);
    const action = layout.top + layout.panel + layout.gap;
    assert.ok(action + layout.button + 44 <= height - bottom + 0.01);
    assert.ok(layout.top >= top && layout.width <= Math.min(width, 560));
    assert.ok(layout.illustration(202) + layout.heading < layout.panel);
    assert.equal(layout.horizontal, height === 380);
  }
});
