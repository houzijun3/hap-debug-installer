import { InstallJob } from './InstallJob';
import { DeviceInstallTarget } from './DeviceInstallTarget';
import { InstalledSigningIdentity } from './InstalledAppRegistry';
import { I18n } from '../data/I18n';

/** Pure per-device decisions. A release label alone is never proof of identical bytes. */
export class InstallPreflight {
  static device(job:InstallJob):string{return job.installTarget?DeviceInstallTarget.parse(job.installTarget).key:'local';}
  static packageProof(job:InstallJob):string{
    return JSON.stringify([InstallPreflight.device(job),job.bundleName,job.versionCode,
      job.catalogSourceUrl||job.sourceUrl,job.expectedSha256,job.packageSourceSha256||
        ((job.catalogSourceUrl||job.sourceUrl).includes('#qingqi-package=')?'':job.expectedSha256)]);
  }
  static stateProof(state:InstalledSigningIdentity):string{
    return JSON.stringify([state.versionCode,state.updateTime||0,state.fingerprint||'',state.appIdentifier||'']);
  }
  static approved(job:InstallJob,state:InstalledSigningIdentity):boolean{
    return job.approvedInstallProof===InstallPreflight.packageProof(job)&&
      job.approvedInstalledVersion===state.versionCode&&(job.approvedInstalledUpdateTime||0)===(state.updateTime||0)&&
      job.approvedInstalledFingerprint===state.fingerprint&&job.approvedInstalledAppIdentifier===state.appIdentifier;
  }
  /** Zero is reserved for a confirmed absence. Unknown device state must never permit an install. */
  static knownVersion(code: number): boolean {
    return Number.isSafeInteger(code) && code >= 0;
  }
  static versionError(installed: number, incoming: number): string {
    if (!InstallPreflight.knownVersion(installed)) return '无法核对本机已安装版本，请重新检查。';
    if (!Number.isSafeInteger(incoming) || incoming <= 0) return '安装包缺少有效的内部版本编号。';
    if (installed < incoming) return '';
    const reason = installed === incoming ? '已安装相同版本的应用，请选择更高版本的安装包。' :
      '已安装更高版本的应用，不支持降级安装。';
    return reason + '\n已安装 ' + installed + '，待安装 ' + incoming;
  }
  static wait(job:InstallJob,kind:string,state:InstalledSigningIdentity):void{
    job.conflictKind=kind;
    job.conflictState=JSON.stringify(state);
  }
  static skipMessage(reason:string):string{
    if(reason==='skip-paused')return I18n.t('此设备已停更，已跳过');
    return reason==='skip-current'?I18n.t('已是此版本，已跳过'):reason==='skip-newer'?I18n.t('已装更高版本，已跳过'):I18n.t('已保留原应用，跳过此设备');
  }
}
