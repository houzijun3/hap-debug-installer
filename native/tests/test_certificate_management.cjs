const { test } = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');

function fixture(options = {}) {
  const state = {
    account: { userId: 'user', teamId: 'team', site: 'CN', jwtToken: 'jwt' },
    rows: [{ id: '1', certType: 1, expireTime: 4102444800 }, { id: '2', certType: 1, expireTime: 4102444800 }],
    deletes: [], prefs: new Map(), current: { certId: options.current || '' },
    prepare: options.prepare || 'same'
  };
  const store = {
    get: async (key, fallback) => state.prefs.has(key) ? state.prefs.get(key) : fallback,
    getAll: async () => Object.fromEntries(state.prefs),
    put: async (key, value) => state.prefs.set(key, value),
    delete: async key => state.prefs.delete(key),
    flush: async () => {}
  };
  class AgcClient {
    constructor() {}
    async certificates() { return state.rows.map(row => ({ ...row })); }
    async deleteCertificates(ids) {
      state.deletes.push(...ids);
      if (options.network) throw new Error('network down');
      if (options.reject) { const error = new Error('refused'); error.failureKind = 'internal'; throw error; }
      state.rows = state.rows.filter(row => !ids.includes(row.id));
    }
  }
  const accountService = {
    current: async () => ({ ...state.account }),
    refresh: async account => account
  };
  const recovery = {
    exclusive:async (context,account,work)=>work(),
    shared: async () => !!options.shared,
    load: async () => state.current.certId ? { certId: state.current.certId } : undefined,
    expirySeconds: value => Number(value || 0),
    prepareCertificateDeletion: async () => state.prepare === 'same' ? { certId: state.current.certId } : undefined,
    beginCertificateDeletion: async () => { state.begin = true; },
    cancelCertificateDeletion: async () => { state.cancel = true; },
    finishCertificateDeletion: async () => { state.finish = true; }
  };
  const failures = { FailureKind: { ACCOUNT: 'account', INTERNAL: 'internal' } };
  const manager = loadEts('data/CertificateManager', {
    './AccountService': { AccountService: accountService },
    './AgcClient': { AgcClient },
    './DeveloperAccount': {},
    './SigningIdentity': { SigningIdentityRecovery: recovery },
    './ServiceFailure': {},
    '../jobs/InstallJob': failures,
    '@kit.ArkData': { preferences: { getPreferences: async () => store } }
  }).CertificateManager;
  return { manager, state };
}

test('deletes an unused debug certificate after an authoritative recheck', async () => {
  const f = fixture();
  await f.manager.remove({}, '1');
  assert.deepEqual(f.state.deletes, ['1']);
  assert.equal(f.state.rows.some(row => row.id === '1'), false);
  assert.equal(f.state.finish, true);
});

test('blocks deletion of the active certificate when no replacement is prepared', async () => {
  const f = fixture({ current: '1', prepare: 'same' });
  await assert.rejects(f.manager.remove({}, '1'), /请先准备新的签名身份/);
  assert.deepEqual(f.state.deletes, []);
});

test('allows deletion after the active identity has switched', async () => {
  const f = fixture({ current: '1', prepare: 'switched' });
  await f.manager.remove({}, '1');
  assert.deepEqual(f.state.deletes, ['1']);
});

test('keeps a pending tombstone after an uncertain network response', async () => {
  const f = fixture({ network: true });
  await assert.rejects(f.manager.remove({}, '1'), /network down/);
  await assert.rejects(f.manager.remove({}, '1'), /删除结果暂时无法确认/);
  assert.deepEqual(f.state.deletes, ['1']);
});

test('clears the tombstone after an explicit AGC rejection', async () => {
  const f = fixture({ reject: true });
  await assert.rejects(f.manager.remove({}, '1'), /refused/);
  assert.equal(f.state.cancel, true);
  assert.equal([...f.state.prefs.keys()].length, 0);
});

test('a shared device cannot revoke the shared certificate',async()=>{
  const f=fixture({current:'1',shared:true,prepare:'other'});
  await assert.rejects(f.manager.remove({},'1'),/主设备/);
  assert.deepEqual(f.state.deletes,[]);
});
