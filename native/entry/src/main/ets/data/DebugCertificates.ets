import { common } from '@kit.AbilityKit';
import { AgcClient } from './AgcClient';
import { AccountService } from './AccountService';
import { SigningIdentityRecovery } from './SigningIdentity';
import { localDate } from './LocalDate';

export class DebugCertificate {
  id: string = '';
  name: string = '';
  used: boolean = false;
  status: string = '';
  deadline: string = '';
  canDelete: boolean = true;
  deleteReason: string = '';
}

export async function debugCertificates(context: common.UIAbilityContext): Promise<DebugCertificate[]> {
  const account = await AccountService.current(context);
  if (!account) throw new Error('请先登录华为开发者账号');
  const rows = await new AgcClient(account).certificates();
  const identity = await SigningIdentityRecovery.load(context, account);
  const shared = await SigningIdentityRecovery.shared(context, account);
  const retired = await SigningIdentityRecovery.retired(context, account);
  const current = await AccountService.current(context);
  if (!current || current.userId !== account.userId || current.teamId !== account.teamId) {
    throw new Error('账号已变化，请刷新');
  }
  const items: DebugCertificate[] = [];
  const debugRows = rows.filter((row: Record<string, Object>) => Number(row['certType']) === 1);
  const validDebugCount = debugRows.filter((row: Record<string, Object>) => {
    const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
    return expiry <= 0 || expiry > Date.now() / 1000;
  }).length;
  for (const row of debugRows) {
    const item = new DebugCertificate();
    item.id = String(row['id']);
    item.name = String(row['certName'] ?? '').trim() || '调试证书 ' + item.id.slice(-6);
    const expiry = SigningIdentityRecovery.expirySeconds(row['expireTime']);
    const expired = expiry > 0 && expiry <= Date.now() / 1000;
    item.used = !expired && identity?.certId === item.id;
    item.status = item.used ? '本机使用中' : expired ? '已过期' : retired.includes(item.id) ? '已停用' : expiry ? '有效' : '待核对';
    item.deadline = expiry ? '有效期至 ' + localDate(expiry * 1000) : '有效期待核对';
    item.canDelete = !(item.used && validDebugCount <= 1);
    item.deleteReason = item.canDelete ? '' : '当前证书正在使用，且没有可切换的替代证书';
    if (shared && (identity?.certId === item.id || item.name.startsWith('hdi-main-'))) {
      item.canDelete = false;
      item.deleteReason = '共享证书由主设备管理';
    }
    items.push(item);
  }
  return items.sort((a: DebugCertificate, b: DebugCertificate) => Number(b.used) - Number(a.used));
}
