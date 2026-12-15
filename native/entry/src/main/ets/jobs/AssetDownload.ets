import { common } from '@kit.AbilityKit';
import { fileIo, hash } from '@kit.CoreFileKit';
import { InstallJob } from './InstallJob';

export interface DownloadJournal { save(job: InstallJob): Promise<void>; }
/** The installer accepts sandboxed local packages. There is no catalog download path. */
export class AssetDownload {
  constructor(_context: common.UIAbilityContext, _store: DownloadJournal) {}
  async planPaths(job: InstallJob): Promise<void> {
    if (!job.cachePath || !job.signedPath) throw new Error('请选择本地安装包');
  }
  async verifiedFileExists(job: InstallJob): Promise<boolean> {
    return /^[a-f0-9]{64}$/.test(job.expectedSha256) && !!job.cachePath && fileIo.accessSync(job.cachePath) &&
      (await hash.hash(job.cachePath, 'sha256')).toLowerCase() === job.expectedSha256;
  }
  async downloadAndVerify(job: InstallJob, _progress?: (received: number, total: number) => void,
    inspect?: () => Promise<void>): Promise<void> {
    if (!await this.verifiedFileExists(job)) throw new Error('原始安装包缺失或 SHA-256 已改变，请重新选择');
    if (inspect) await inspect();
  }
}
