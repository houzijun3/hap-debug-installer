const test = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');
const { HomeModel: home } = loadEts('pages/HomeModel');
const record = (name, installedAt, extra = {}) => ({
  name, bundleName: 'org.' + name, installedAt, versionCode: 4, versionName: '4.0', ...extra
});

test('management combines search and retention without disturbing recent install order', () => {
  const rows = [record('New', 12), record('Demo', 8, { originalPath: 'a' }),
    record('历史', 1, { autoRenew: true, lastError: 'failed', originalPath: 'b' })];
  const names = (q, f) => Array.from(home.records(rows, q, f), r => r.name);
  assert.deepEqual(names('', 0), ['历史', 'New', 'Demo']);
  assert.deepEqual(names('', 1), ['历史', 'Demo']);
  assert.deepEqual(names(' ORG. ', 2), ['历史']);
  assert.deepEqual(names('demo', 1), ['Demo']);
  assert.deepEqual(names('demo', 2), []);
  assert.deepEqual(rows.map(r => r.name), ['New', 'Demo', '历史']);
});

test('details match exact bundles even with identical labels and one-sided data', () => {
  const r = record('Test', 8);
  const s = { bundle: 'org.Test2', title: 'Test', current: '2', installedCode: 2 };
  assert.equal(home.app(r.bundleName, [r], [s]).source, undefined);
  assert.equal(home.app(s.bundle, [r], [s]).record, undefined);
  assert.equal(home.app(s.bundle, [], [s]).version, '2');
  s.bundle = r.bundleName;
  assert.equal(home.app(s.bundle, [r], [s]).version, '4.0');
  s.installedCode = 5; s.current = '5.1';
  assert.equal(home.app(s.bundle, [r], [s]).version, '5.1');
});

test('temporary failure leaves permission review and voluntary pause intact', () => {
  const row = { paused: true, status: '等待权限确认', queryRetryAt: 123 };
  assert.equal(home.group(row), '需要处理');
  assert.equal(home.shortcut(row), '查看权限');
  assert.equal(home.status(row), '暂时无法获取应用信息');
  row.queryRetryAt = 0;
  assert.equal(home.status(row), '等待权限确认');
  row.status = '';
  assert.equal(home.group(row), '已暂停');
  assert.equal(home.shortcut(row), '恢复');
  row.paused = false;
  assert.equal(home.group(row), '需要处理');
  row.status = '有可用更新';
  assert.equal(home.group(row), '可用更新');
  row.status = '已是最新版本';
  assert.equal(home.group(row), '需要处理');
  row.checked = 321;
  assert.equal(home.group(row), '已是最新');
});

test('home only asks for the device after a confirmed failure or an authorization request', () => {
  const check = (phase, self = '自身续签已就绪', rows = []) =>
    home.issue(true, false, '证书有效至 2030', phase, self, rows);
  for (const phase of ['idle', 'waiting', 'restoring', 'connected']) {
    assert.equal(check(phase), '');
    assert.equal(check(phase, '正在恢复本机连接'), '');
    assert.equal(check(phase, '自动续签已关闭'), '');
    assert.equal(check(phase, '已移除，可在高级设置导入原包恢复'), '');
    assert.equal(check(phase, '续签失败'), '自身续签');
    assert.equal(check(phase, '等待本机连接', [record('A', 1, { pendingJobId: 'p' })]), '应用详情');
  }
  assert.equal(check('failed'), '无线调试');
  assert.equal(check('authorization', '等待本机连接'), '无线调试');
  assert.equal(home.issue(true, true, '正在核对签名身份', 'waiting', '', []), '账号');
  assert.equal(home.issue(true, false, '证书已过期', 'restoring', '', []), '签名身份');
});
