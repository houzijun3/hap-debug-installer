import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { FirstRun } from '../installer/FirstRun';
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
    DeviceEnvironment.initialize();
    if (FirstRun.complete(this.context)) InstallerRuntime.configure(this.context);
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
        bundleName: response.bundleName, retained: response.retained, subscribed: response.subscribed, version: response.version, message: response.message } } };
    if ((response.status === 'installed' && request.operation !== 'subscribe' && !request.query) ||
      InstallerRuntime.completionPending()) {
      const session = request.finishSession >= 0 ? request.finishSession : InstallerRuntime.session();
      const revision = request.finishRevision >= 0 ? request.finishRevision : InstallRequests.revision();
      try {
        if (InstallRequests.pending()) {
          InstallerRuntime.rememberCompletion(session, revision);
          if (request.callerCode) await this.context.backToCallerAbilityWithResult(result, request.callerCode);
        } else {
          await InstallerRuntime.complete(this.context, session, revision, request.callerCode ? result : undefined);
        }
      } finally { this.completion = false; }
      return;
    }
    // FileOpen can deliver another Want while the previous failure is still visible.
    // Leave this window in front for the queued request and skip the background round trip.
    if (InstallRequests.pending() && !request.callerCode) { this.completion = false; return; }
    if (DeviceEnvironment.desktop() && !InstallRequests.pending()) {
      // A file window can terminate independently. Do not background the workspace.
      try {
        if (request.callerCode) await this.context.terminateSelfWithResult(result);
        else await this.context.terminateSelf();
      } catch (_) {
        if (!InstallRequests.pending()) await this.context.terminateSelf().catch(() => {});
      } finally { this.completion = false; }
      return;
    }
    // Acquire while the window is foreground, before returning to the caller.
    await BackgroundInstallTask.acquire('installer-return');
    // A successful desktop launch owns the foreground. Deliver any result on termination.
    const finishWithResult = response.opened && !!request.callerCode && !InstallRequests.pending();
    try {
      if (request.callerCode && !finishWithResult) {
        await this.context.backToCallerAbilityWithResult(result, request.callerCode);
      } else if (!DeviceEnvironment.desktop() && !response.opened && !InstallRequests.pending()) {
        await this.context.moveAbilityToBackground();
      }
    } catch (error) {
      console.warn('Unable to return to caller: ' + String(error));
      if (!DeviceEnvironment.desktop() && !response.opened && !InstallRequests.pending()) await this.context.moveAbilityToBackground().catch(() => {});
    } finally { this.completion = false; }
    try { await InstallerSetup.resume(this.context); }
    finally {
      await BackgroundInstallTask.release('installer-return');
      if (!InstallRequests.pending()) {
        if (finishWithResult) {
          await this.context.terminateSelfWithResult(result).catch(() => this.context.terminateSelf().catch(() => {}));
        } else await this.context.terminateSelf().catch(() => {});
      }
    }
  }
  onForeground(): void {
    FirstRun.focus(this.context);
    if (!FirstRun.complete(this.context) || InstallerRuntime.visible(this.context)) return;
    InstallerRuntime.foreground(this.context);
  }
  onBackground(): void {
    FirstRun.blur(this.context);
    if (InstallerRuntime.visible(this.context)) InstallerRuntime.background(this.context);
  }
  onDestroy(): void {
    FirstRun.blur(this.context);
    InstallRequests.dispose().forEach((id: number) => RenewalService.release('interactive-' + id));
    if (!FirstRun.complete(this.context)) return;
    InstallerRuntime.dispose(this.context);
    const remaining = InstallerRuntime.owner();
    if (DeviceEnvironment.desktop() && remaining && InstallerRuntime.visible(remaining)) {
      InstallerSetup.resume(remaining).catch(() => {});
    }
  }
}
