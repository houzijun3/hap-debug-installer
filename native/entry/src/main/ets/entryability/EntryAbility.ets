import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { FirstRun } from '../installer/FirstRun';
import { InstallerWindow } from '../theme/InstallerWindow';
import { UIAbility, Want, AbilityConstant, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { InstallRequests } from '../installer/InstallRequests';
import { LocalImport } from '../jobs/LocalImport';
import { InstallerSetup } from '../installer/InstallerSetup';

export default class EntryAbility extends UIAbility {
  onCreate(_want: Want, _param: AbilityConstant.LaunchParam): void {
    InstallerRuntime.touch();
    DeviceEnvironment.initialize();
    if (FirstRun.complete(this.context)) InstallerRuntime.configure(this.context);
  }
  onNewWant(_want: Want, _param: AbilityConstant.LaunchParam): void { InstallerRuntime.touch(); }
  onWindowStageCreate(stage: window.WindowStage): void {
    InstallerWindow.load(stage, this.context, false).catch(() => console.error('Window load failed'));
  }
  onConfigurationUpdate(config: Configuration): void {
    if (config.fontSizeScale) AppStorage.setOrCreate<number>('installerFontScale', config.fontSizeScale);
    AppStorage.setOrCreate<boolean>('installerSystemDark', config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  }
  onForeground(): void {
    FirstRun.focus(this.context);
    if (!FirstRun.complete(this.context) || InstallerRuntime.visible(this.context)) return;
    InstallerRuntime.foreground(this.context);
    AppStorage.setOrCreate<number>('entryForeground', Date.now());
    InstallerSetup.resume(this.context);
  }
  onBackground(): void {
    FirstRun.blur(this.context);
    if (InstallerRuntime.visible(this.context)) InstallerRuntime.background(this.context);
  }
  onDestroy(): void {
    FirstRun.blur(this.context);
    InstallRequests.update = undefined;
    const unused = InstallRequests.takeLocal();
    InstallRequests.takeLocalFailure();
    try { if (unused) LocalImport.discardPreview(this.context, unused); }
    finally { if (FirstRun.complete(this.context)) InstallerRuntime.dispose(this.context); }
  }
}
