import { preferences } from '@kit.ArkData';
import { IdentityRemote } from './IdentityRemote';
import { IdentityEnvelope, IdentityPayload } from './IdentityEnvelope';
import { IdentityVault } from './IdentityVault';
import { IdentityRole } from './IdentityRole';
import { opaqueId, randomId } from './WebDavIdentityBackup';

class Control {
  domain: string = 'hdi-control-v1';
  binding: string = '';
  epoch: number = 0;
  owner: string = '';
  receipt: string = '';
  certificate: string = '';
  recovery: string = '';
  transaction: string = '';
  step: string = '';
  recipient: string = '';
  enabled: boolean = true;
}

class Exchange {
  domain: string = 'hdi-request-v1';
  binding: string = '';
  nonce: string = '';
  target: string = '';
  epoch: number = 0;
  receipt: string = '';
  certificate: string = '';
}

class Proof {
  body: string = '';
  signer: string = '';
  signature: string = '';
}

export class IdentityAuthority {
  private store: preferences.Preferences;
  private scope: string;
  private id: string;
  private revision: string = '';
  private remote?: IdentityRemote;

  constructor(store: preferences.Preferences, scope: string, id: string) {
    this.store = store;
    this.scope = scope;
    this.id = id;
  }

  private async remember(key: string, value: string): Promise<void> {
    if (value) await this.store.put(key + this.scope, value);
    else await this.store.delete(key + this.scope);
    await this.store.flush();
  }

  private async binding(): Promise<string> {
    return opaqueId(this.scope + ':' + this.id);
  }

  private async seal(body: string, password: string): Promise<string> {
    const proof = new Proof();
    proof.body = body;
    proof.signer = await IdentityVault.device(this.id);
    proof.signature = await IdentityVault.sign(this.id, body);
    await IdentityVault.verify(proof.signer, body, proof.signature);
    return IdentityEnvelope.encrypt(JSON.stringify(proof), password);
  }

  private async inspect(encrypted: string, password: string): Promise<Proof> {
    const proof = JSON.parse(await IdentityEnvelope.decrypt(encrypted, password)) as Proof;
    await IdentityVault.verify(proof.signer, proof.body, proof.signature);
    return proof;
  }

  private async read(): Promise<Control> {
    const remote = await IdentityRemote.open(this.store, this.scope);
    this.remote = remote;
    const target = await remote.locate();
    if ((target && target !== this.id) || (!target && (await this.store.get('coord:' + this.scope, '') ||
      await this.store.get('remote-bound:' + this.scope, '')))) throw new Error('远程管理记录已变化，请核对原服务器');
    const file = remote.file(this.id, 'authority');
    let object = await file.read();
    const enrollment = await this.store.get('coord-init:' + this.scope, '') as string;
    if (enrollment && !object.encrypted) {
      // Interrupted first registration. Finish exactly the recorded create,
      // and only if the server still has no control record.
      const proof = await this.inspect(enrollment, remote.password);
      if (proof.signer !== await IdentityVault.device(this.id)) throw new Error('请核对管理设备');
      await file.write(enrollment, '');
      object = await file.read();
    }
    if (enrollment && object.encrypted) await this.remember('coord-init:', '');
    this.revision = object.revision;
    const state = new Control();
    state.binding = await this.binding();
    const floor = Number(await this.store.get('epoch:' + this.scope, 0));
    if (!object.encrypted) {
      if (await this.store.get('coord:' + this.scope, '') || await this.store.get('remote-bound:' + this.scope, '')) {
        throw new Error('管理记录缺失，请核对原服务器');
      }
      state.epoch = floor;
      state.enabled = false;
      return state;
    }
    const proof = await this.inspect(object.encrypted, remote.password);
    const value = JSON.parse(proof.body) as Control;
    if (value.binding !== state.binding || value.domain !== state.domain || !Number.isSafeInteger(value.epoch) ||
      value.epoch < floor || !value.owner || (!value.step.startsWith('transfer:') && value.owner !== proof.signer) ||
      (value.step.startsWith('transfer:') && value.step !== 'transfer:' + await opaqueId(proof.signer))) {
      throw new Error('需要核对管理权');
    }
    return value;
  }

  private async write(value: Control): Promise<void> {
    const remote = this.remote;
    if (!remote) throw new Error('请重新同步');
    value.epoch++;
    const encrypted = await this.seal(JSON.stringify(value), remote.password);
    const registering = value.step === 'enable' && !this.revision;
    if (registering) {
      await this.store.put('coord-init:' + this.scope, encrypted);
      await this.store.put('coord:' + this.scope, this.id);
      await this.store.flush();
    }
    this.revision = await remote.file(this.id, 'authority').write(encrypted, this.revision);
    if (registering) await this.remember('coord-init:', '');
    await this.remember('epoch:', String(value.epoch));
  }

  private async mine(value: Control): Promise<void> {
    if (!value.enabled || value.owner !== await IdentityVault.device(this.id)) {
      await this.demote();
      throw new Error('共享证书由主设备管理');
    }
  }

  private async demote(): Promise<void> {
    await this.store.put('shared:' + this.scope, true);
    await this.store.put('shared-source:' + this.scope, 'transfer');
    await this.store.delete('coord:' + this.scope);
    await this.store.flush();
  }

  private async accept(certId: string, receipt: string, local: IdentityPayload, epoch: number,
    coordinated: boolean): Promise<void> {
    if (certId !== local.certId || receipt !== local.fingerprint || !receipt) throw new Error('请先同步最新证书');
    await IdentityRole.grant(this.store, this.scope, certId, receipt, coordinated ? 'remote' : 'transfer');
    await this.store.put('epoch:' + this.scope, String(epoch));
    if (coordinated) await this.store.put('coord:' + this.scope, this.id);
    await this.store.put('shared:' + this.scope, false);
    await this.store.delete('request:' + this.scope);
    await this.store.delete('grant:' + this.scope);
    await this.store.delete('remote-pending:' + this.scope);
    await this.store.flush();
  }

  private async assertPrimary(local: IdentityPayload): Promise<void> {
    const claims = await IdentityRole.claims(this.store, this.scope);
    if (await this.store.get('shared:' + this.scope, false) || claims[local.certId] !== local.fingerprint) {
      throw new Error('共享证书由主设备管理');
    }
  }

  private async idle(value: Control): Promise<void> {
    if (value.transaction || await this.store.get('txn:' + this.scope, '') ||
      await this.store.get('rotation:' + this.scope, '') || await this.store.get('issuing:' + this.scope, '') ||
      String(await this.store.get('deleting-cert', '')).startsWith('pending:')) throw new Error('等待主设备换证');
  }

  // Each irreversible call gets a fresh CAS; an interrupted call keeps the
  // same transaction until Huawei has positively resolved the local journal.
  private static reserving: Set<string> = new Set();

  static async reserve(store: preferences.Preferences, scope: string, step: string): Promise<void> {
    if (IdentityAuthority.reserving.has(scope)) throw new Error('等待主设备换证');
    IdentityAuthority.reserving.add(scope);
    try { await IdentityAuthority.reserveOnce(store, scope, step); }
    finally { IdentityAuthority.reserving.delete(scope); }
  }

  private static async reserveOnce(store: preferences.Preferences, scope: string, step: string): Promise<void> {
    if (await IdentityRole.shared(store, scope)) throw new Error('共享证书由主设备管理');
    if (await store.get('shared:' + scope, false)) throw new Error('请先选择自动轮换证书');
    const id = await store.get('coord:' + scope, '') as string;
    if (await store.get('remote-pending:' + scope, '')) throw new Error('请先核对主设备管理权');
    if (!id && await store.get('remote-bound:' + scope, '')) throw new Error('请先同步核对管理权');
    if (await IdentityRole.needsRegistration(store, scope)) {
      if (await store.get('identity', '') || !step.startsWith('create:')) {
        await store.put('remote-pending:' + scope, 'binding');
        await store.flush();
        throw new Error('请先同步核对管理权');
      }
      if (await (await IdentityRemote.open(store, scope)).locate()) throw new Error('请先恢复 WebDAV 签名身份');
    }
    if (!id) return;
    const control = new IdentityAuthority(store, scope, id);
    const value = await control.read();
    await control.mine(value);
    const txn = await store.get('txn:' + scope, '') as string || await randomId();
    if (value.transaction && step.startsWith('delete:')) throw new Error('请先核对上次换证');
    if (value.transaction && (value.step.startsWith('manual:') || step.startsWith('manual:'))) {
      throw new Error('请先同步核对上次证书变更');
    }
    if (value.transaction && value.transaction !== txn) throw new Error('等待主设备换证');
    await control.remember('txn:', txn);
    value.transaction = txn;
    value.step = step;
    await control.write(value);
  }

  async reconcile(local: IdentityPayload): Promise<void> {
    let coordinated = await this.store.get('coord:' + this.scope, '') as string;
    const settings = await IdentityRemote.settings(this.store, this.scope);
    if (!coordinated && settings.enabled && settings.writable &&
      !await this.store.get('coord-disabled:' + this.scope, false)) {
      await this.bootstrap(local);
      coordinated = await this.store.get('coord:' + this.scope, '') as string;
    }
    const requesting = await this.store.get('request:' + this.scope, '') as string;
    if (!coordinated && (!requesting || await this.store.get('request-kind:' + this.scope, '') !== 'online')) return;
    if (coordinated && coordinated !== this.id) throw new Error('需要核对签名身份');
    const value = await this.read();
    if (!value.enabled && value.step === 'disable' && value.owner === await IdentityVault.device(this.id)) {
      await this.remember('coord:', '');
      return;
    }
    if (!value.enabled || value.owner !== await IdentityVault.device(this.id)) {
      if (coordinated) await this.demote();
      if (value.transaction) throw new Error('等待主设备换证');
      return;
    }
    if (!coordinated && value.step.startsWith('transfer:') && value.recipient !== requesting) {
      throw new Error('请核对接管请求');
    }
    const txn = await this.store.get('txn:' + this.scope, '') as string;
    if (value.transaction && value.transaction !== txn) throw new Error('等待主设备换证');
    if (txn) {
      if (await this.store.get('rotation:' + this.scope, '') || await this.store.get('issuing:' + this.scope, '') ||
        String(await this.store.get('deleting-cert', '')).startsWith('pending:')) throw new Error('等待主设备换证');
      await this.assertPrimary(local);
      value.transaction = '';
      value.step = 'settled';
      value.certificate = local.certId;
      value.receipt = local.fingerprint;
      await this.write(value);
      await this.remember('txn:', '');
    }
    await this.accept(value.certificate, value.receipt, local, value.epoch, true);
  }

  async bootstrap(local: IdentityPayload): Promise<void> {
    await this.remember('remote-pending:', this.id);
    const remote = await IdentityRemote.open(this.store, this.scope);
    if ((await this.store.get('remote-bound:' + this.scope, '') || await this.store.get('coord:' + this.scope, '')) &&
      await remote.locate() !== this.id) throw new Error('远程管理记录已变化，请核对原服务器');
    await remote.claim(this.id);
    let value = await this.read();
    if (!value.enabled) {
      // An explicit transfer/import can never acquire ownership by selecting a local leaf.
      if (value.owner || await IdentityRole.shared(this.store, this.scope)) throw new Error('请通过主设备转移管理权');
      await this.idle(value);
      value.enabled = true;
      value.owner = await IdentityVault.device(this.id);
      value.step = 'enable';
      value.certificate = local.certId;
      value.receipt = local.fingerprint;
      try { await this.write(value); }
      catch (error) {
        // Another device may have won the conditional create. Always read the winner.
        value = await this.read();
        if (!value.enabled) throw error as Error;
      }
      value = await this.read();
    }
    await this.remember('remote-bound:', this.id);
    if (value.owner === await IdentityVault.device(this.id)) {
      if (value.step.startsWith('transfer:') && value.recipient !== await this.store.get('request:' + this.scope, '') &&
        !await this.store.get('coord:' + this.scope, '')) throw new Error('请核对接管请求');
      if (value.transaction) throw new Error('等待主设备换证');
      await this.accept(value.certificate, value.receipt, local, value.epoch, true);
    } else {
      await this.demote();
      await this.remember('epoch:', String(value.epoch));
      await this.remember('remote-pending:', '');
      if (value.transaction) throw new Error('等待主设备换证');
    }
  }

  async manage(action: string, local: IdentityPayload, code: string, nextCode: string): Promise<void> {
    const value = await this.read();
    await this.idle(value);
    const device = await IdentityVault.device(this.id);
    if (action === 'recover') {
      if (!value.enabled || !value.recovery || value.recovery !== await opaqueId(value.binding + ':' + code)) {
        throw new Error('请核对恢复码或协调设置');
      }
      if (value.certificate !== local.certId || value.receipt !== local.fingerprint) throw new Error('请先同步最新证书');
      await this.remember('request:', await randomId());
      await this.remember('request-kind:', 'online');
    } else {
      await this.assertPrimary(local);
      if (value.enabled) await this.mine(value);
      else if (action !== 'enable') throw new Error('请先启用管理权协调');
    }
    if (action !== 'disable' && !/^[a-f0-9]{48}$/.test(nextCode)) throw new Error('请先保存恢复码');
    value.enabled = action !== 'disable';
    value.owner = device;
    value.step = action;
    value.certificate = local.certId;
    value.receipt = local.fingerprint;
    value.recovery = value.enabled ? await opaqueId(value.binding + ':' + nextCode) : '';
    // Pin the endpoint before enabling. An ambiguous PUT must never silently
    // allow a return to uncoordinated certificate mutations.
    if (action === 'enable' && await this.remote?.locate() !== this.id) throw new Error('请先完成 WebDAV 备份');
    if (action === 'enable' && this.revision) {
      if (!this.remote) throw new Error('请先配置 WebDAV');
      await this.remember('coord:', this.id);
    }
    await this.write(value);
    if (value.enabled) {
      await this.remember('remote-bound:', this.id);
      await this.store.delete('coord-disabled:' + this.scope);
      await this.accept(value.certificate, value.receipt, local, value.epoch, true);
    } else {
      await this.store.put('coord-disabled:' + this.scope, true);
      await this.store.delete('remote-bound:' + this.scope);
      await this.store.delete('remote-pending:' + this.scope);
      await this.remember('coord:', '');
    }
  }

  async request(password: string, online: boolean): Promise<string> {
    if (!await this.store.get('shared:' + this.scope, false)) throw new Error('请在共享设备申请接管');
    const req = new Exchange();
    req.binding = await this.binding();
    req.target = await IdentityVault.device(this.id);
    req.nonce = await randomId();
    req.epoch = Number(await this.store.get('epoch:' + this.scope, 0));
    const remote = online ? await IdentityRemote.open(this.store, this.scope) : undefined;
    const text = await this.seal(JSON.stringify(req), remote?.password ?? password);
    await this.remember('request:', req.nonce);
    await this.remember('request-kind:', online ? 'online' : 'offline');
    if (remote) {
      const value = await this.read();
      if (!value.enabled || value.transaction) throw new Error('请先核对主设备协调状态');
      const file = remote.file(this.id, 'request');
      const old = await file.read();
      await file.write(text, old.revision);
    }
    return text;
  }

  async transfer(local: IdentityPayload, password: string, fileText: string,
    confirm: (token: string) => Promise<boolean>): Promise<string> {
    await this.assertPrimary(local);
    const coordinated = await this.store.get('coord:' + this.scope, '') as string;
    const value = coordinated ? await this.read() : new Control();
    await this.idle(value);
    if (coordinated) await this.mine(value);
    const remote = this.remote;
    const input = remote ? (await remote.file(this.id, 'request').read()).encrypted : fileText;
    if (!input) throw new Error('请先在共享设备申请接管');
    const proof = await this.inspect(input, remote?.password ?? password);
    const req = JSON.parse(proof.body) as Exchange;
    if (req.domain !== 'hdi-request-v1' || req.binding !== await this.binding() || req.target !== proof.signer ||
      !req.nonce || req.target === await IdentityVault.device(this.id)) throw new Error('请核对接管请求');
    if (!await confirm(req.nonce.slice(0, 8))) throw new Error('已取消');
    if (remote) {
      value.owner = req.target;
      value.recipient = req.nonce;
      value.step = 'transfer:' + await opaqueId(await IdentityVault.device(this.id));
      value.certificate = local.certId;
      value.receipt = local.fingerprint;
      await this.write(value);
      await this.demote();
      return '';
    }
    req.domain = 'hdi-grant-v1';
    req.epoch = Math.max(req.epoch, Number(await this.store.get('epoch:' + this.scope, 0))) + 1;
    req.receipt = local.fingerprint;
    req.certificate = local.certId;
    // Store an unsigned intent and demote before producing any usable grant.
    await this.store.put('shared:' + this.scope, true);
    await this.store.put('shared-source:' + this.scope, 'transfer');
    await this.store.put('epoch:' + this.scope, String(req.epoch));
    await this.store.put('grant:' + this.scope, JSON.stringify(req));
    await this.store.flush();
    return this.resume(password);
  }

  async resume(password: string): Promise<string> {
    const raw = await this.store.get('grant:' + this.scope, '') as string;
    if (!raw || !await this.store.get('shared:' + this.scope, false)) throw new Error('没有待完成的交接');
    return this.seal(raw, password);
  }

  async receive(local: IdentityPayload, password: string, fileText: string): Promise<void> {
    const proof = await this.inspect(fileText, password);
    const grant = JSON.parse(proof.body) as Exchange;
    const nonce = await this.store.get('request:' + this.scope, '') as string;
    if (await this.store.get('request-kind:' + this.scope, '') !== 'offline' ||
      !nonce || grant.nonce !== nonce || grant.domain !== 'hdi-grant-v1' || grant.binding !== await this.binding() ||
      grant.target !== await IdentityVault.device(this.id) || grant.target === proof.signer ||
      !Number.isSafeInteger(grant.epoch) || grant.epoch <= Number(await this.store.get('epoch:' + this.scope, 0)) ||
      await this.store.get('coord:' + this.scope, '')) throw new Error('交接文件与本机请求不匹配');
    await this.accept(grant.certificate, grant.receipt, local, grant.epoch, false);
  }
}
