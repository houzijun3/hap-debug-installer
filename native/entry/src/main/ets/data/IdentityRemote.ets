import { preferences } from '@kit.ArkData';
import { IdentityEnvelope, IdentityPayload } from './IdentityEnvelope';
import { IdentityVault } from './IdentityVault';
import { DavSettings, opaqueId, WebDavIdentityBackup } from './WebDavIdentityBackup';

export class IdentityRemote {
  private scope: string;
  private prefix: string;
  private settings: DavSettings;
  private login: string;
  password: string;

  private constructor(scope: string, prefix: string, config: DavSettings, login: string, password: string) {
    this.scope = scope;
    this.prefix = prefix;
    this.settings = config;
    this.login = login;
    this.password = password;
  }

  static async settings(store: preferences.Preferences, scope: string): Promise<DavSettings> {
    const raw = await store.get('dav:' + scope, '') as string;
    if (!raw) return new DavSettings();
    const config = JSON.parse(raw) as DavSettings;
    const alias = 'dav-' + await opaqueId(scope);
    config.username = await IdentityVault.get(alias + '-user').catch(() => '');
    return config;
  }

  static async configure(store: preferences.Preferences, scope: string, config: DavSettings,
    login: string, password: string): Promise<boolean> {
    const old = await IdentityRemote.settings(store, scope);
    const alias = 'dav-' + await opaqueId(scope);
    const protectedOwner = !!await store.get('coord:' + scope, '') ||
      !!await store.get('remote-pending:' + scope, '') || !!await store.get('remote-bound:' + scope, '');
    const changed = old.server !== config.server || old.directory !== config.directory || (!!old.username && old.username !== config.username);
    if (protectedOwner && (changed || !config.enabled)) throw new Error('请先在主设备管理中关闭协调');
    if (!config.enabled) {
      await store.delete('dav:' + scope);
      await store.flush();
      await IdentityRemote.forget(scope);
      return false;
    }
    if (changed && (!login || !password)) throw new Error('请重新输入密码');
    const secret = login || await IdentityVault.get(alias + '-login');
    const pass = password || await IdentityVault.get(alias + '-backup');
    if (pass === secret) throw new Error('请单独设置备份密码');
    if (pass.length < 12 || pass.length > 128 || !pass.trim()) throw new Error('请设置 12 至 128 位备份密码');
    const writable = await new WebDavIdentityBackup(config, secret, 'probe').test();
    if (!writable && old.writable && !changed) {
      old.writable = false;
      old.username = '';
      await store.put('dav:' + scope, JSON.stringify(old));
      await store.flush();
    }
    const prefix = await opaqueId(scope);
    config.writable = writable;
    const locator = await new WebDavIdentityBackup(config, secret, prefix + '.index').read();
    if (locator.encrypted) await IdentityRemote.decodeIndex(locator.encrypted, pass, prefix);
    // Invalidate the old endpoint before replacing its credentials.
    if (changed) {
      await store.delete('dav:' + scope);
      await store.delete('coord-disabled:' + scope);
      await store.flush();
    }
    await IdentityVault.put(alias + '-user', config.username);
    await IdentityVault.put(alias + '-login', secret);
    await IdentityVault.put(alias + '-backup', pass);
    const saved = new DavSettings();
    saved.server = config.server;
    saved.directory = config.directory;
    saved.automatic = config.automatic;
    saved.writable = writable;
    saved.enabled = true;
    await store.put('dav:' + scope, JSON.stringify(saved));
    if (writable && await store.get('identity', '') && !await store.get('coord-disabled:' + scope, false)) {
      await store.put('remote-pending:' + scope, 'binding');
    }
    await store.flush();
    return writable;
  }

  static async forget(scope: string): Promise<void> {
    const alias = 'dav-' + await opaqueId(scope);
    for (const part of ['-login', '-backup', '-user']) await IdentityVault.clear(alias + part);
  }

  static async open(store: preferences.Preferences, scope: string): Promise<IdentityRemote> {
    const config = await IdentityRemote.settings(store, scope);
    if (!config.enabled) throw new Error('请先配置 WebDAV');
    const prefix = await opaqueId(scope);
    const alias = 'dav-' + prefix;
    return new IdentityRemote(scope, prefix, config, await IdentityVault.get(alias + '-login'),
      await IdentityVault.get(alias + '-backup'));
  }

  file(id: string, kind: string): WebDavIdentityBackup {
    return new WebDavIdentityBackup(this.settings, this.login, this.prefix + (id ? '-' + id : '') + '.' + kind);
  }

  private static async decodeIndex(text: string, password: string, prefix: string): Promise<string> {
    const payload = await IdentityEnvelope.decrypt(text, password);
    const id = payload.slice(-64);
    if (payload !== 'index:' + prefix + ':' + id || !/^[A-F0-9]{64}$/.test(id)) throw new Error('请核对远程身份');
    return id;
  }

  async locate(): Promise<string> {
    const locator = await this.file('', 'index').read();
    if (!locator.encrypted) return '';
    return IdentityRemote.decodeIndex(locator.encrypted, this.password, this.prefix);
  }

  async claim(id: string): Promise<void> {
    const target = await this.locate();
    if (target && target !== id) throw new Error('远程身份不同，请手动恢复');
    if (target) return;
    const location = await IdentityEnvelope.encrypt('index:' + this.prefix + ':' + id, this.password);
    try { await this.file('', 'index').write(location, ''); }
    catch (error) {
      if (await this.locate() !== id) throw error as Error;
    }
    if (await this.locate() !== id) throw new Error('远程身份不同，请手动恢复');
  }

  async restore(): Promise<string> {
    const id = await this.locate();
    if (!id) throw new Error('未找到当前账号的备份');
    const object = await this.file(id, 'hdiidentity').read();
    if (!object.encrypted) throw new Error('未找到签名身份备份');
    return object.encrypted;
  }

  async sync(id: string, local: IdentityPayload, primary: boolean): Promise<number> {
    const target = await this.locate();
    if (target && target !== id) throw new Error('远程身份不同，请手动恢复');
    const backup = this.file(id, 'hdiidentity');
    const saved = await backup.read();
    let generation = local.generation;
    let upload = true;
    if (saved.encrypted) {
      const other = await IdentityEnvelope.open(saved.encrypted, this.password, this.scope);
      if (other.key !== local.key) throw new Error('远程身份不同，请手动恢复');
      if (other.generation >= local.generation) {
        // Caller has already verified this exact leaf against Huawei. Never
        // import an unverified remote leaf, even when its counter is higher.
        if (other.certId !== local.certId || other.fingerprint !== local.fingerprint ||
          other.certificate !== local.certificate) throw new Error('需要核对签名身份');
        generation = other.generation;
        upload = false;
      }
    }
    if (!primary || (!upload && target)) return generation;
    if (!this.settings.writable) throw new Error('仅支持恢复');
    await this.claim(id);
    if (upload) {
      await backup.write(await IdentityEnvelope.seal(local, this.password), saved.revision);
    }
    return generation;
  }
}
