import { InstallerWindow } from '../theme/InstallerWindow';
import { UIAbility, Want, AbilityConstant, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { InstallRequests } from '../installer/InstallRequests';
import { LocalImport } from '../jobs/LocalImport';
import { InstallerSetup } from '../installer/InstallerSetup';

export default class EntryAbility extends UIAbility {
  onCreate(_want: Want, _param: AbilityConstant.LaunchParam): void { InstallerRuntime.configure(this.context); }
  onWindowStageCreate(stage: window.WindowStage): void {
    InstallerWindow.load(stage, this.context, false).catch(() => console.error('Window load failed'));
  }
  onConfigurationUpdate(config: Configuration): void {
    AppStorage.setOrCreate<boolean>('installerSystemDark', config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  }
  onForeground(): void {
    InstallerRuntime.foreground(this.context);
    InstallerSetup.resume(this.context);
  }
  onBackground(): void { InstallerRuntime.background(this.context); }
  onDestroy(): void {
    const unused = InstallRequests.takeLocal();
    InstallRequests.takeLocalFailure();
    try { if (unused) LocalImport.discardPreview(this.context, unused); }
    finally { InstallerRuntime.dispose(this.context); }
  }
}
