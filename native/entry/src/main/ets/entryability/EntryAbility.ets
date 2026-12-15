import { UIAbility, Want, AbilityConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { RenewalService } from '../installer/RenewalService';

export default class EntryAbility extends UIAbility {
  onCreate(_want: Want, _param: AbilityConstant.LaunchParam): void { InstallerRuntime.configure(this.context); }
  onWindowStageCreate(stage: window.WindowStage): void {
    const main = stage.getMainWindowSync();
    main.setWindowSystemBarProperties({ statusBarColor: '#F4F5F7', statusBarContentColor: '#18212F',
      navigationBarColor: '#F4F5F7', navigationBarContentColor: '#18212F' }).catch(() => {});
    stage.loadContent('pages/Index');
  }
  onForeground(): void {
    InstallerRuntime.foreground(this.context);
    RenewalService.run(this.context).catch((error: Error) => console.warn('Renewal: ' + String(error)));
  }
  onBackground(): void { InstallerRuntime.background(this.context); }
  onDestroy(): void { InstallerRuntime.dispose(this.context); }
}
