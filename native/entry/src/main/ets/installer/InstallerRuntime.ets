import { IdentitySyncService } from '../data/IdentitySyncService';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { AccountService } from '../data/AccountService';
import { BackgroundInstallTask } from '../jobs/BackgroundInstallTask';
import { InstallCoordinator } from '../jobs/InstallCoordinator';
import { WirelessDebugLifecycle } from '../jobs/WirelessDebugLifecycle';
import { ForegroundIdle } from '../jobs/ForegroundIdle';
import { DeviceInstallTarget } from '../jobs/DeviceInstallTarget';
import { DeviceNetwork } from '../jobs/DeviceNetwork';
import { PrivacyConsent } from '../data/PrivacyConsent';

export class InstallerRuntime {
  private static network: number = 0;
  private static owners: Map<string, common.UIAbilityContext> = new Map();
  private static foregroundOwners: Set<string> = new Set();
  static owner(): common.UIAbilityContext | undefined {
    return InstallerRuntime.owners.get('EntryAbility') ?? InstallerRuntime.owners.get('InstallAbility');
  }
  static configure(context: common.UIAbilityContext): void {
    InstallerRuntime.owners.set(context.abilityInfo.name, context);
    DeviceEnvironment.initialize();
    DeviceInstallTarget.localModel = DeviceInstallTarget.displayFact(deviceInfo.productModel);
    DeviceInstallTarget.localMarketName = DeviceInstallTarget.displayFact(deviceInfo.marketName);
    PrivacyConsent.configure(context); AccountService.configure(context);
    BackgroundInstallTask.configure(context); InstallCoordinator.configure(context);
    WirelessDebugLifecycle.configure(context);
    if (!InstallerRuntime.network) {
      InstallerRuntime.network = DeviceNetwork.subscribe(() => {
        const owner = InstallerRuntime.owner();
        if (owner && DeviceNetwork.available) IdentitySyncService.run(owner).catch(() => {});
      });
    }
    DeviceNetwork.start().catch(() => {});
  }
  static foreground(context: common.UIAbilityContext): void {
    InstallerRuntime.configure(context);
    InstallerRuntime.foregroundOwners.add(context.abilityInfo.name);
    ForegroundIdle.onForeground(); BackgroundInstallTask.onForeground(); WirelessDebugLifecycle.onForeground();
  }
  static async closeIdleEntry(): Promise<void> {
    if (DeviceEnvironment.desktop()) return;
    const entry = InstallerRuntime.owners.get('EntryAbility');
    if (entry && !InstallerRuntime.visible(entry)) await entry.terminateSelf().catch(() => {});
  }
  static visible(context: common.UIAbilityContext): boolean {
    return InstallerRuntime.foregroundOwners.has(context.abilityInfo.name);
  }
  static background(context: common.UIAbilityContext): void {
    InstallerRuntime.foregroundOwners.delete(context.abilityInfo.name);
    if (InstallerRuntime.foregroundOwners.size) return;
    ForegroundIdle.onBackground(); WirelessDebugLifecycle.onBackground();
  }
  static dispose(context: common.UIAbilityContext): void {
    InstallerRuntime.background(context); InstallerRuntime.owners.delete(context.abilityInfo.name);
    if (!InstallerRuntime.owners.size) {
      IdentitySyncService.dispose();
      DeviceNetwork.unsubscribe(InstallerRuntime.network);
      InstallerRuntime.network = 0;
      WirelessDebugLifecycle.dispose(); DeviceNetwork.dispose();
      BackgroundInstallTask.dispose(); InstallCoordinator.dispose();
    } else {
      const remaining = InstallerRuntime.owners.get('EntryAbility') ?? InstallerRuntime.owners.get('InstallAbility');
      if (remaining) InstallerRuntime.configure(remaining);
    }
  }
}
