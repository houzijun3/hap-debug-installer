export class RenewalProof {
  certificateReplaced: boolean = false;
  developer: boolean = false;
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
  static days(developer: boolean | undefined): number { return developer === true ? 30 : 7; }

  // Receipts store install times in milliseconds, authorization deadlines in seconds.
  static start(expiry: number, installedAt: number, days: number): number {
    const installed = installedAt / 1000;
    const window = days * 86400;
    const lifetime = expiry - installed;
    return installed > 0 && lifetime > 0 && lifetime <= window ? installed + lifetime / 2 : expiry - window;
  }

  static dueSoon(expiry: number, installedAt: number, days: number, now: number = Date.now() / 1000): boolean {
    return Number.isFinite(expiry) && expiry > 0 && now >= RenewalPolicy.start(expiry, installedAt, days);
  }

  static label(expiry: number, installedAt: number, days: number): string {
    return expiry > installedAt / 1000 && expiry - installedAt / 1000 <= days * 86400 ?
      '有效期过半后自动续签' : '到期前 ' + days + ' 天自动续签';
  }

  static reason(proof: RenewalProof, now: number): string {
    if (!proof.enabled) return '未启用自动续签';
    if (!proof.account || proof.account !== proof.currentAccount) return '签名账号已变化';
    if (proof.version <= 0 || proof.installedVersion !== proof.version) return '已安装版本与原包不一致';
    if (proof.installedAt <= 0 || proof.installedAt !== proof.currentInstalledAt ||
      !proof.fingerprint || proof.fingerprint !== proof.currentFingerprint) return '安装身份或安装时间已变化';
    if (!Number.isFinite(proof.expiresAt) || proof.expiresAt <= 0) return '尚未核实有效期';
    if (!proof.certificateReplaced && !RenewalPolicy.dueSoon(proof.expiresAt, proof.installedAt, RenewalPolicy.days(proof.developer), now)) return '尚未进入续签时间';
    if (proof.retryAfter > now) return '等待下次重试';
    return '';
  }
}
