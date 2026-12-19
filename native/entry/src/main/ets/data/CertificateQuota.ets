import { FailureKind } from '../jobs/InstallJob';
import { ServiceFailure } from './ServiceFailure';

export const CERTIFICATE_FULL = '调试证书数量已达上限';

export function cleanFailure(message: string = ''): string {
  return message.trim().replace(/^(?:Error:\s*)+/i, '');
}

/** Only use for cert/add responses and the corresponding legacy job messages. */
export function isCertificateLimit(message: string): boolean {
  const text = cleanFailure(message).replace(/\[AppGalleryConnectProvisionService\]/ig, '');
  if (/provision|profile|授权|HTTP|登录|权限|permission|network|timeout/i.test(text)) return false;
  return /\bcert(?:ificate)?s?\s+(?:number|count|quantity|quota|limit)\b.*(?:exceed|reached|limit|maximum|full)|(?:number|count|quantity)\s+of\s+certificates?.*(?:exceed|reached|limit)|证书.*(?:上限|已满)/i.test(text);
}

export function certificateQuotaFailure(error: Error): Error {
  if (!(error instanceof ServiceFailure) || error.failureKind !== FailureKind.INTERNAL ||
    !isCertificateLimit(error.message)) return error;
  return new ServiceFailure(FailureKind.CERTIFICATE_LIMIT, CERTIFICATE_FULL, error.status);
}

export function debugInventory(rows: Array<Record<string, Object>>): string {
  return JSON.stringify(rows.filter((r: Record<string, Object>) => Number(r['certType']) === 1)
    .map((r: Record<string, Object>) => String(r['id']) + ':' + String(r['expireTime'] ?? 0)).sort());
}
