import { preferences } from '@kit.ArkData';

export class RotationAuthorization {
  certificate: string = '';
  fingerprint: string = '';
  source: string = '';
}

// Creation evidence and permission to manage a selected certificate are separate.
export class IdentityRole {
  static async needsRegistration(store: preferences.Preferences, scope: string): Promise<boolean> {
    if (await store.get('coord:' + scope, '') || await store.get('coord-disabled:' + scope, false)) return false;
    const raw = await store.get('dav:' + scope, '') as string;
    if (!raw) return false;
    const config = JSON.parse(raw) as Record<string, Object>;
    return config['enabled'] === true && config['writable'] === true;
  }
  static async shared(store: preferences.Preferences, scope: string): Promise<boolean> {
    if (await store.get('shared:' + scope, false) !== true) return false;
    return !!await store.get('shared-source:' + scope, '') || await store.get('import-scope', '') === scope ||
      !!await store.get('grant:' + scope, '') || Number(await store.get('epoch:' + scope, 0)) > 0;
  }

  static async claims(store: preferences.Preferences, scope: string): Promise<Record<string, string>> {
    const claims = JSON.parse(await store.get('created:' + scope, '{}') as string) as Record<string, string>;
    const raw = await store.get('management:' + scope, '') as string;
    if (raw) {
      const grant = JSON.parse(raw) as RotationAuthorization;
      if (/^\d{1,64}$/.test(grant.certificate) && /^[A-F0-9]{64}$/.test(grant.fingerprint) &&
        ['selection', 'transfer', 'remote'].includes(grant.source)) claims[grant.certificate] = grant.fingerprint;
    }
    return claims;
  }

  static async grant(store: preferences.Preferences, scope: string, certificate: string,
    fingerprint: string, source: string): Promise<void> {
    const grant = new RotationAuthorization();
    grant.certificate = certificate;
    grant.fingerprint = fingerprint;
    grant.source = source;
    await store.put('management:' + scope, JSON.stringify(grant));
    await store.put('shared:' + scope, false);
    await store.flush();
  }

  static async describe(store: preferences.Preferences, scope: string, certificate: string,
    fingerprint: string): Promise<string> {
    if (await store.get('rotation:' + scope, '') || await store.get('issuing:' + scope, '')) return '换证待核对';
    if (await store.get('remote-pending:' + scope, '')) return '管理权待核对';
    if (await IdentityRole.shared(store, scope)) return '共享设备';
    if (!certificate) return '尚未绑定';
    if (await IdentityRole.needsRegistration(store, scope)) return '管理权待核对';
    if (await store.get('shared:' + scope, false)) return '身份待核对';
    return (await IdentityRole.claims(store, scope))[certificate] === fingerprint ? '主设备' : '身份待核对';
  }
}
