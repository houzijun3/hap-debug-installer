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
import { InstallRequests } from './InstallRequests';

export class InstallerRuntime {
  private static network: number = 0;
  private static owners: Map<string, common.UIAbilityContext> = new Map();
  private static foregroundOwners: Set<string> = new Set();
  private static interaction: number = 0;
  private static completedSession: number = -1;
  static touch(): void { InstallerRuntime.interaction++; InstallerRuntime.completedSession = -1; }
  static session(): number { return InstallerRuntime.interaction; }
  static rememberCompletion(session: number, revision: number): void {
    if (session === InstallerRuntime.interaction && revision === InstallRequests.revision()) {
      InstallerRuntime.completedSession = session;
    }
  }
  static completionPending(): boolean { return InstallerRuntime.completedSession === InstallerRuntime.interaction; }
  static unchanged(session: number, revision: number): boolean {
    return InstallerRuntime.interaction === session && InstallRequests.revision() === revision &&
      !InstallRequests.pending() && !InstallRequests.localPending();
  }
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
    if (context.abilityInfo.name === 'EntryAbility' && !InstallerRuntime.visible(context)) InstallerRuntime.touch();
    InstallerRuntime.configure(context);
    InstallerRuntime.foregroundOwners.add(context.abilityInfo.name);
    ForegroundIdle.onForeground(); BackgroundInstallTask.onForeground(); WirelessDebugLifecycle.onForeground();
  }
  static async complete(context: common.UIAbilityContext, session: number, revision: number,
    result?: common.AbilityResult): Promise<boolean> {
    InstallerRuntime.rememberCompletion(session, revision);
    if (!InstallerRuntime.unchanged(session, revision)) return false;
    const entry = InstallerRuntime.owners.get('EntryAbility');
    if (entry && entry !== context) {
      await entry.terminateSelf();
      if (!InstallerRuntime.unchanged(session, revision)) return false;
    }
    if (result) await context.terminateSelfWithResult(result);
    else await context.terminateSelf();
    InstallerRuntime.completedSession = -1;
    return true;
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
      InstallerRuntime.completedSession = -1;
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
