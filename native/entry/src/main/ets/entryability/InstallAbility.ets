import { UIAbility, Want, AbilityConstant, common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { InstallRequests, InstallRequest, InstallResponse } from '../installer/InstallRequests';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { InstallerSetup } from '../installer/InstallerSetup';
import { RenewalService } from '../installer/RenewalService';
import { BackgroundInstallTask } from '../jobs/BackgroundInstallTask';

export default class InstallAbility extends UIAbility {
  private completion: boolean = false;
  onCreate(want: Want, _param: AbilityConstant.LaunchParam): void {
    InstallerRuntime.configure(this.context);
    InstallRequests.configure((request: InstallRequest, response: InstallResponse) => this.complete(request, response));
    InstallRequests.receive(want);
  }
  onNewWant(want: Want, _param: AbilityConstant.LaunchParam): void { InstallRequests.receive(want); }
  onWindowStageCreate(stage: window.WindowStage): void {
    const main = stage.getMainWindowSync();
    main.setWindowSystemBarProperties({ statusBarColor: '#F1F3F5', statusBarContentColor: '#111111',
      navigationBarColor: '#F1F3F5', navigationBarContentColor: '#111111' }).catch(() => {});
    stage.loadContent('pages/Installer');
  }
  private async complete(request: InstallRequest, response: InstallResponse): Promise<void> {
    if (this.completion) return;
    this.completion = true;
    const result: common.AbilityResult = { resultCode: response.status === 'installed' ? 0 : response.status === 'cancelled' ? 1 : 2,
      want: { parameters: { requestId: request.requestId, status: response.status,
        bundleName: response.bundleName, retained: response.retained, message: response.message } } };
    // Acquire while the window is foreground, before returning to the caller.
    await BackgroundInstallTask.acquire('installer-return');
    try {
      if (request.callerCode) {
        await this.context.backToCallerAbilityWithResult(result, request.callerCode);
      } else if (!InstallRequests.pending()) {
        await this.context.moveAbilityToBackground();
      }
    } catch (error) {
      console.warn('Unable to return to caller: ' + String(error));
      if (!InstallRequests.pending()) await this.context.moveAbilityToBackground().catch(() => {});
    } finally { this.completion = false; }
    try { await InstallerSetup.resume(this.context); }
    finally {
      await BackgroundInstallTask.release('installer-return');
      if (!InstallRequests.pending()) await this.context.terminateSelf().catch(() => {});
    }
  }
  onForeground(): void { InstallerRuntime.foreground(this.context); }
  onBackground(): void { InstallerRuntime.background(this.context); }
  onDestroy(): void { InstallRequests.dispose().forEach((id: number) => RenewalService.release('interactive-' + id)); InstallerRuntime.dispose(this.context); }
}
