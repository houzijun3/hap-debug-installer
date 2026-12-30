import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { BackupObject, IdentityBackupProvider } from './IdentityEnvelope';

export class DavSettings {
  server: string = '';
  directory: string = '/HAPInstaller';
  username: string = '';
  enabled: boolean = false;
  automatic: boolean = true;
  writable: boolean = false;
}

export function bytesOf(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

export async function opaqueId(value: string): Promise<string> {
  const md = cryptoFramework.createMd('SHA256');
  await md.update({ data: bytesOf(value) });
  const digest = await md.digest();
  return Array.from(digest.data).map(n => n.toString(16).padStart(2, '0')).join('');
}

export async function randomId(): Promise<string> {
  const token = await cryptoFramework.createRandom().generateRandom(24);
  return Array.from(token.data).map(n => n.toString(16).padStart(2, '0')).join('');
}

class DavResponse extends BackupObject {
  status: number = 0;
}

export class WebDavIdentityBackup implements IdentityBackupProvider {
  private base: string;
  private auth: string;
  private name: string;
  private writable: boolean;

  constructor(settings: DavSettings, secret: string, name: string) {
    const server = settings.server.trim().replace(/\/+$/, '');
    if (!/^https:\/\/([a-zA-Z0-9.-]+|\[[\da-fA-F:]+\])(:\d{1,5})?(\/[^?#\\\s]*)?$/.test(server) ||
      !settings.username || /[:\r\n]/.test(settings.username) || !secret ||
      !/^[a-zA-Z0-9._-]+$/.test(name)) throw new Error('请检查 HTTPS 地址和登录信息');
    const parts = settings.directory.trim().split('/').filter(part => !!part);
    if (parts.some(part => part === '.' || part === '..' || part.includes('\\'))) throw new Error('请检查远程目录');
    this.base = server + '/' + parts.map(part => encodeURIComponent(part) + '/').join('');
    this.name = name;
    this.auth = 'Basic ' + new util.Base64Helper().encodeToStringSync(bytesOf(settings.username + ':' + secret));
    this.writable = settings.writable;
  }

  private async request(method: http.RequestMethod, file: string, body: string = '',
    revision: string = ''): Promise<DavResponse> {
    const headers: Record<string, string> = { 'Authorization': this.auth, 'Cache-Control': 'no-cache' };
    const opts: http.HttpRequestOptions = {
      method, header: headers, usingCache: false, maxRedirects: 0, connectTimeout: 8000,
      readTimeout: 15000, maxLimit: 131072, expectDataType: http.HttpDataType.STRING
    };
    if (method === http.RequestMethod.PUT) {
      headers['Content-Type'] = 'application/octet-stream';
      opts.extraData = body;
      if (!revision) headers['If-None-Match'] = '*';
    }
    if (revision) headers['If-Match'] = revision;
    const req = http.createHttp();
    try {
      const res = await req.request(this.base + file, opts);
      const reply = new DavResponse();
      reply.status = res.responseCode;
      reply.encrypted = String(res.result ?? '');
      const values = res.header as Record<string, string>;
      for (const key of Object.keys(values)) {
        if (key.toLowerCase() === 'etag') reply.revision = String(values[key]).trim();
      }
      return reply;
    } catch (_) { throw new Error('等待网络'); }
    finally { req.destroy(); }
  }

  private check(status: number): void {
    if (status === 401 || status === 403) throw new Error('请重新输入密码');
    if (status === 412 || status === 409) throw new Error('远程版本已变化，请重新同步');
    if (status < 200 || status >= 300) throw new Error('请检查 WebDAV 地址和目录');
  }

  private strong(rev: string): boolean { return /^"[^"\r\n]+"$/.test(rev); }

  async read(): Promise<BackupObject> {
    const result = await this.request(http.RequestMethod.GET, this.name);
    if (result.status === 404) return new BackupObject();
    this.check(result.status);
    if (!result.encrypted || result.encrypted.length > 65536) throw new Error('远程文件异常');
    if (this.writable && !this.strong(result.revision)) throw new Error('仅支持恢复');
    return result;
  }

  async write(encrypted: string, expectedRevision: string): Promise<string> {
    if (!this.writable || (expectedRevision && !this.strong(expectedRevision))) throw new Error('仅支持恢复');
    if (!encrypted.startsWith('HDI1.') || encrypted.length > 65536) throw new Error('备份格式异常');
    let response: DavResponse | undefined;
    try { response = await this.request(http.RequestMethod.PUT, this.name, encrypted, expectedRevision); }
    catch (_) { /* Only a byte-identical GET can resolve an ambiguous response. */ }
    const actual = await this.read();
    if (actual.encrypted === encrypted && this.strong(actual.revision)) return actual.revision;
    if (response) this.check(response.status);
    throw new Error('远程版本已变化，请重新同步');
  }

  async test(): Promise<boolean> {
    const path = 'hdi-test-' + await randomId() + '.tmp';
    const dir = await this.request(http.RequestMethod.HEAD, '');
    if (dir.status !== 405) this.check(dir.status);
    const initial = await randomId();
    const changed = await randomId();
    const first = await this.request(http.RequestMethod.PUT, path, initial);
    if ([403, 405, 501].includes(first.status)) return false;
    this.check(first.status);
    let cleaned = false;
    let passed = false;
    try {
      const snapshot = await this.request(http.RequestMethod.GET, path);
      this.check(snapshot.status);
      if (snapshot.encrypted !== initial || !this.strong(snapshot.revision)) return false;
      if ((await this.request(http.RequestMethod.PUT, path, changed)).status !== 412) return false;
      const updated = await this.request(http.RequestMethod.PUT, path, changed, snapshot.revision);
      if (updated.status < 200 || updated.status >= 300) return false;
      if ((await this.request(http.RequestMethod.PUT, path, initial, snapshot.revision)).status !== 412) return false;
      const final = await this.request(http.RequestMethod.GET, path);
      passed = final.status === 200 && final.encrypted === changed && this.strong(final.revision) &&
        final.revision !== snapshot.revision;
    } finally {
      const removed = await this.request(http.RequestMethod.DELETE, path);
      cleaned = removed.status >= 200 && removed.status < 300;
    }
    return passed && cleaned;
  }
}
