import { InstallerWindow } from '../theme/InstallerWindow';
import { UIAbility, Want, AbilityConstant, Configuration, ConfigurationConstant, common } from '@kit.AbilityKit';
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
  onConfigurationUpdate(config: Configuration): void {
    AppStorage.setOrCreate<boolean>('installerSystemDark', config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  }
  onNewWant(want: Want, _param: AbilityConstant.LaunchParam): void { InstallRequests.receive(want); }
  onWindowStageCreate(stage: window.WindowStage): void {
    InstallerWindow.load(stage, this.context, true).catch(() => console.error('Window load failed'));
  }
  private async complete(request: InstallRequest, response: InstallResponse): Promise<void> {
    if (this.completion) return;
    this.completion = true;
    const result: common.AbilityResult = { resultCode: response.status === 'installed' ? 0 : response.status === 'cancelled' ? 1 : 2,
      want: { parameters: { requestId: request.requestId, status: response.status,
        bundleName: response.bundleName, retained: response.retained, message: response.message } } };
    // FileOpen can deliver another Want while the previous failure is still visible.
    // Leave this window in front for the queued request and skip the background round trip.
    if (InstallRequests.pending() && !request.callerCode) { this.completion = false; return; }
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
      if (response.status === 'installed' && !InstallRequests.pending() && !RenewalService.paused() && !RenewalService.busy()) {
        await InstallerRuntime.closeIdleEntry();
      }
      if (!InstallRequests.pending()) await this.context.terminateSelf().catch(() => {});
    }
  }
  onForeground(): void { InstallerRuntime.foreground(this.context); }
  onBackground(): void { InstallerRuntime.background(this.context); }
  onDestroy(): void { InstallRequests.dispose().forEach((id: number) => RenewalService.release('interactive-' + id)); InstallerRuntime.dispose(this.context); }
}
