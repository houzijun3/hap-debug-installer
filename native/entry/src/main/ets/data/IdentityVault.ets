import { BusinessError } from '@kit.BasicServicesKit';
import { asset } from '@kit.AssetStoreKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { bytesOf, opaqueId } from './WebDavIdentityBackup';

const codec = new util.Base64Helper();

export class IdentityVault {
  static async unlocked(): Promise<void> {
    // The public screenLock query is deprecated. Ask the asset service for
    // an unlock-only local marker instead, under the same policy as secrets.
    const alias = 'hdi-unlocked-v1';
    try {
      try { await IdentityVault.read(alias); }
      catch (error) {
        if ((error as BusinessError).code !== 24000002) throw error as Error;
        await IdentityVault.put(alias, 'unlocked');
        await IdentityVault.read(alias);
      }
    } catch (error) {
      if ((error as BusinessError).code === 24000005) throw new Error('解锁后同步');
      throw new Error('暂时无法访问安全资产');
    }
  }

  static async put(alias: string, value: string): Promise<void> {
    const fields: asset.AssetMap = new Map();
    const bytes = bytesOf(value);
    fields.set(asset.Tag.ALIAS, bytesOf(alias));
    fields.set(asset.Tag.SECRET, bytes);
    fields.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    fields.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED);
    fields.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    try { await asset.add(fields); } finally { bytes.fill(0); }
  }

  static async get(alias: string): Promise<string> {
    try { return await IdentityVault.read(alias); }
    catch (error) {
      if ((error as BusinessError).code === 24000005) throw new Error('解锁后同步');
      throw new Error('请重新输入密码');
    }
  }

  private static async read(alias: string): Promise<string> {
    const fields: asset.AssetMap = new Map();
    fields.set(asset.Tag.ALIAS, bytesOf(alias));
    fields.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const result = await asset.query(fields);
    const bytes = result[0].get(asset.Tag.SECRET) as Uint8Array;
    try { return new util.TextDecoder().decodeToString(bytes); } finally { bytes.fill(0); }
  }

  static async clear(alias: string): Promise<void> {
    const fields: asset.AssetMap = new Map();
    fields.set(asset.Tag.ALIAS, bytesOf(alias));
    try { await asset.remove(fields); }
    catch (e) { if ((e as BusinessError).code !== 24000002) throw new Error('请解锁后再试'); }
  }

  private static params(): huks.HuksParam[] {
    return [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN },
      { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 }
    ];
  }

  static async device(id: string): Promise<string> {
    await IdentityVault.unlocked();
    const alias = 'hdi.owner.' + id;
    if (!await huks.isKeyItemExist(alias, {})) {
      await huks.generateKeyItem(alias, { properties: IdentityVault.params() });
    }
    const data = (await huks.exportKeyItem(alias, {})).outData;
    if (!data?.length) throw new Error('请核对本机管理密钥');
    return codec.encodeToStringSync(data);
  }

  static async sign(id: string, text: string): Promise<string> {
    await IdentityVault.unlocked();
    const options: huks.HuksOptions = { properties: IdentityVault.params() };
    const session = await huks.initSession('hdi.owner.' + id, options);
    try {
      options.inData = bytesOf(await opaqueId(text));
      const result = await huks.finishSession(session.handle, options);
      if (!result.outData?.length) throw new Error('设备签名失败');
      return codec.encodeToStringSync(result.outData);
    } catch (_) {
      await huks.abortSession(session.handle, options).catch(() => {});
      throw new Error('设备签名失败');
    }
  }

  static async verify(publicKey: string, text: string, signature: string): Promise<void> {
    const pair = await cryptoFramework.createAsyKeyGenerator('ECC256').convertKey(
      { data: codec.decodeSync(publicKey) }, null);
    const verify = cryptoFramework.createVerify('ECC256|SHA256');
    await verify.init(pair.pubKey);
    if (!await verify.verify({ data: bytesOf(await opaqueId(text)) }, { data: codec.decodeSync(signature) })) {
      throw new Error('设备身份核对失败');
    }
  }
}
