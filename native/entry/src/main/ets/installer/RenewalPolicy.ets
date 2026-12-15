export class RenewalProof {
  enabled: boolean = false;
  account: string = '';
  currentAccount: string = '';
  version: number = 0;
  installedVersion: number = 0;
  installedAt: number = 0;
  currentInstalledAt: number = 0;
  fingerprint: string = '';
  currentFingerprint: string = '';
  expiresAt: number = 0;
  retryAfter: number = 0;
}

/** Only exact installed receipts authorize automatic renewal. */
export class RenewalPolicy {
  static reason(proof: RenewalProof, now: number): string {
    if (!proof.enabled) return '未启用自动续签';
    if (!proof.account || proof.account !== proof.currentAccount) return '签名账号已变化';
    if (proof.version <= 0 || proof.installedVersion !== proof.version) return '已安装版本与原包不一致';
    if (proof.installedAt <= 0 || proof.installedAt !== proof.currentInstalledAt ||
      !proof.fingerprint || proof.fingerprint !== proof.currentFingerprint) return '安装身份或安装时间已变化';
    if (!Number.isFinite(proof.expiresAt) || proof.expiresAt <= 0) return '尚未核实有效期';
    if (proof.expiresAt > now + 7 * 86400) return '尚未进入续签时间';
    if (proof.retryAfter > now) return '等待下次重试';
    return '';
  }
}
