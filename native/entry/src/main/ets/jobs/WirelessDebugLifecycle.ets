import { common } from '@kit.AbilityKit';
import { HdcDeviceBridge } from './HdcDeviceBridge';
import { JobScheduler } from './JobScheduler';
import { InstallTaskState, InstallTaskSnapshot } from './InstallTaskState';
import { InstallStage } from './InstallJob';
import { InstallCoordinator } from './InstallCoordinator';
import { LinkFeedback, LinkPhase } from './LinkFeedback';
import { ForegroundIdle } from './ForegroundIdle';
import { FixedDebugPort } from './FixedDebugPort';
import { DeviceNetwork } from './DeviceNetwork';

/** Release an idle host in background; reuse its paired, saved port on return. */
export class WirelessDebugLifecycle {
  private static context: common.UIAbilityContext | undefined;
  private static foreground: boolean = true;
  private static epoch: number = 0;
  private static checking: Promise<void> | undefined;
  private static restoring: Promise<void> | undefined;
  private static subscription: number = -1;
  private static recheck: boolean = false;
  private static releaseTimer:number=-1;
  private static releaseAttempts:number=0;
  private static filesDir: string = '';
  private static automaticKey:string='';
  private static automaticAttempts:number=0;
  private static lastFailure: LinkPhase = 'idle';
  private static networkSubscription:number=-1;
  /** Long-lived foreground workflows (e.g. AppGallery extraction) that must keep HDC alive. */
  private static grabOwners:Set<string>=new Set();

  // The guide can use HDC before full runtime setup. Do not initiate discovery or restore here.
  private static guideWindows: Set<string> = new Set();
  static guideFocus(context: common.UIAbilityContext): void {
    if (WirelessDebugLifecycle.context) return;
    WirelessDebugLifecycle.guideWindows.add(context.abilityInfo.name);
    WirelessDebugLifecycle.filesDir = context.filesDir;
    WirelessDebugLifecycle.foreground = true;
    WirelessDebugLifecycle.epoch++;
    if (WirelessDebugLifecycle.releaseTimer !== -1) clearTimeout(WirelessDebugLifecycle.releaseTimer);
    WirelessDebugLifecycle.releaseTimer = -1;
    HdcDeviceBridge.setIdleHandler(() => WirelessDebugLifecycle.checkIdle());
  }

  static guideBlur(context: common.UIAbilityContext): void {
    if (WirelessDebugLifecycle.guideWindows.delete(context.abilityInfo.name) &&
      !WirelessDebugLifecycle.guideWindows.size) WirelessDebugLifecycle.onBackground();
  }

  static configure(context: common.UIAbilityContext): void {
    WirelessDebugLifecycle.guideWindows.clear();
    WirelessDebugLifecycle.context = context;
    WirelessDebugLifecycle.filesDir = context.filesDir;
    FixedDebugPort.configure(context);
    if(WirelessDebugLifecycle.networkSubscription<0)WirelessDebugLifecycle.networkSubscription=DeviceNetwork.subscribe(()=>{
      if(WirelessDebugLifecycle.foreground)ForegroundIdle.defer('wireless-restore',()=>{if(WirelessDebugLifecycle.foreground)WirelessDebugLifecycle.startRestore();});
    });
    HdcDeviceBridge.setIdleHandler(() => { WirelessDebugLifecycle.checkIdle(); FixedDebugPort.idle(); });
    if (WirelessDebugLifecycle.subscription < 0) {
      WirelessDebugLifecycle.subscription = InstallTaskState.subscribe(() => {
        WirelessDebugLifecycle.checkIdle();
        FixedDebugPort.idle();
      });
    }
  }

  private static hasWork(): boolean {
    return HdcDeviceBridge.hasHostWork() || WirelessDebugLifecycle.grabOwners.size > 0 ||
      JobScheduler.runningJobIds().length > 0 || InstallTaskState.snapshot().some(
      (row: InstallTaskSnapshot) => row.running);
  }

  /** Mark a continuous workflow as active so backgrounding does not drop the HDC link. */
  static beginGrab(owner:string):void{
    WirelessDebugLifecycle.grabOwners.add(owner);
  }

  static endGrab(owner:string):void{
    if(!WirelessDebugLifecycle.grabOwners.delete(owner))return;
    WirelessDebugLifecycle.checkIdle();
  }

  static onBackground(): void {
    HdcDeviceBridge.setLinkHandler(undefined);
    LinkFeedback.background();
    FixedDebugPort.onBackground();
    if(WirelessDebugLifecycle.context&&!WirelessDebugLifecycle.hasWork())HdcDeviceBridge.cancelDiscovery(WirelessDebugLifecycle.context);
    ForegroundIdle.cancel('wireless-restore');
    WirelessDebugLifecycle.foreground = false;
    WirelessDebugLifecycle.epoch++;
    WirelessDebugLifecycle.releaseAttempts=0;
    WirelessDebugLifecycle.checkIdle();
  }

  static onForeground(): void {
    if (!WirelessDebugLifecycle.foreground || !WirelessDebugLifecycle.restoring) {
      const feedback = LinkFeedback.foreground(() => HdcDeviceBridge.deviceLinked());
      HdcDeviceBridge.setLinkHandler(() => feedback.linkChanged());
    }
    if (WirelessDebugLifecycle.checking) {
      WirelessDebugLifecycle.foreground = true;
      const epoch = ++WirelessDebugLifecycle.epoch;
      WirelessDebugLifecycle.checking.then(() => {
        if (WirelessDebugLifecycle.foreground && epoch === WirelessDebugLifecycle.epoch) WirelessDebugLifecycle.onForeground();
      });
      return;
    }
    FixedDebugPort.onForeground();
    if(WirelessDebugLifecycle.releaseTimer!==-1)clearTimeout(WirelessDebugLifecycle.releaseTimer);
    WirelessDebugLifecycle.releaseTimer=-1;
    if (WirelessDebugLifecycle.foreground && WirelessDebugLifecycle.restoring) return;
    WirelessDebugLifecycle.foreground = true;
    WirelessDebugLifecycle.epoch++;
    // Active work remains urgent; idle browsing waits for the opening/scroll animation.
    if (WirelessDebugLifecycle.hasWork()) WirelessDebugLifecycle.startRestore();
    else ForegroundIdle.defer('wireless-restore', () => {
      if (WirelessDebugLifecycle.foreground) WirelessDebugLifecycle.startRestore();
    });
  }

  private static startRestore(): void {
    const epoch = WirelessDebugLifecycle.epoch;
    if (!WirelessDebugLifecycle.restoring) {
      WirelessDebugLifecycle.restoring = WirelessDebugLifecycle.restore().catch(() => {})
        .finally(() => {
          WirelessDebugLifecycle.restoring = undefined;
          if (WirelessDebugLifecycle.foreground && epoch !== WirelessDebugLifecycle.epoch) {
            WirelessDebugLifecycle.onForeground();
          } else WirelessDebugLifecycle.checkIdle();
        });
    }
  }

  private static checkIdle(): void {
    const filesDir = WirelessDebugLifecycle.filesDir;
    if (!filesDir || WirelessDebugLifecycle.foreground || WirelessDebugLifecycle.hasWork() ||
      HdcDeviceBridge.busy() || WirelessDebugLifecycle.releaseTimer !== -1) return;
    if (WirelessDebugLifecycle.checking) { WirelessDebugLifecycle.recheck = true; return; }
    if (!HdcDeviceBridge.needsShutdown()) {
      WirelessDebugLifecycle.finishDisposal();
      return;
    }
    const epoch = WirelessDebugLifecycle.epoch;
    WirelessDebugLifecycle.checking = (async (): Promise<void> => {
      const allowed = (): boolean => !WirelessDebugLifecycle.foreground &&
        epoch === WirelessDebugLifecycle.epoch && !WirelessDebugLifecycle.hasWork();
      const stopped = await HdcDeviceBridge.shutdownHost(filesDir, allowed);
      if (!allowed() || HdcDeviceBridge.busy()) return;
      if (stopped) {
        WirelessDebugLifecycle.releaseAttempts = 0;
        WirelessDebugLifecycle.finishDisposal();
      } else if (HdcDeviceBridge.releasePending && WirelessDebugLifecycle.releaseAttempts < 5) {
        const delay = Math.min(4000, 250 * Math.pow(2, WirelessDebugLifecycle.releaseAttempts++));
        WirelessDebugLifecycle.releaseTimer = setTimeout(() => {
          WirelessDebugLifecycle.releaseTimer = -1;
          WirelessDebugLifecycle.checkIdle();
        }, delay);
      }
    })().catch(() => {}).finally(() => {
      WirelessDebugLifecycle.checking = undefined;
      const again = WirelessDebugLifecycle.recheck || epoch !== WirelessDebugLifecycle.epoch;
      WirelessDebugLifecycle.recheck = false;
      if (again) WirelessDebugLifecycle.checkIdle();
    });
  }

  private static async restore(): Promise<void> {
    const context = WirelessDebugLifecycle.context;
    const epoch = WirelessDebugLifecycle.epoch;
    const feedback = LinkFeedback.current;
    const current = (): boolean => WirelessDebugLifecycle.foreground && epoch === WirelessDebugLifecycle.epoch;
    const allowed = (): boolean => current() && !AppStorage.get<boolean>('deviceAddressEditing') &&
      JobScheduler.runningJobIds().length === 0;
    if (!context || !allowed()) {
      if (current()) feedback?.restore('idle');
      return;
    }
    let outcome: LinkPhase = 'idle';
    feedback?.restore('restoring');
    try {
      if (FixedDebugPort.enabled || FixedDebugPort.resetPending) {
        await FixedDebugPort.restore();
        outcome = FixedDebugPort.linkPhase();
      } else {
        const bridge = new HdcDeviceBridge(context);
        const network = DeviceNetwork.signature;
        const key = network + '|' + await bridge.savedPort();
        if (!allowed() || network !== DeviceNetwork.signature) return;
        if (key !== WirelessDebugLifecycle.automaticKey) {
          WirelessDebugLifecycle.automaticKey = key;
          WirelessDebugLifecycle.automaticAttempts = 0;
          WirelessDebugLifecycle.lastFailure = 'idle';
        }
        if (WirelessDebugLifecycle.automaticAttempts >= 3 && !HdcDeviceBridge.deviceLinked()) {
          outcome = WirelessDebugLifecycle.lastFailure;
          return;
        }
        outcome = await bridge.restoreSavedLink(allowed);
        if (!allowed() || network !== DeviceNetwork.signature) {
          outcome = 'idle';
          return;
        }
        if (outcome === 'connected') {
          WirelessDebugLifecycle.automaticAttempts = 0;
          WirelessDebugLifecycle.lastFailure = 'idle';
        } else if (outcome === 'failed' || outcome === 'authorization') {
          WirelessDebugLifecycle.automaticAttempts++;
          WirelessDebugLifecycle.lastFailure = outcome;
        }
      }
      if (outcome !== 'connected' || !current()) return;
      const revision = AppStorage.get<number>('wirelessLinkRevision') ?? 0;
      AppStorage.setOrCreate<number>('wirelessLinkRevision', revision + 1);
      InstallCoordinator.conditionReady(context, InstallStage.WAITING_DEVICE).catch(() => {});
    } finally {
      if (current()) feedback?.restore(outcome);
    }
  }
  static dispose(): void {
    if (WirelessDebugLifecycle.foreground) WirelessDebugLifecycle.onBackground();
    FixedDebugPort.dispose();
    if (WirelessDebugLifecycle.networkSubscription >= 0) DeviceNetwork.unsubscribe(WirelessDebugLifecycle.networkSubscription);
    WirelessDebugLifecycle.networkSubscription = -1;
    WirelessDebugLifecycle.context = undefined;
    WirelessDebugLifecycle.grabOwners.clear();
    // Keep only the path and idle observers until the last command or job settles.
    WirelessDebugLifecycle.checkIdle();
  }

  private static finishDisposal(): void {
    if (WirelessDebugLifecycle.context || HdcDeviceBridge.needsShutdown()) return;
    if (WirelessDebugLifecycle.subscription >= 0) InstallTaskState.unsubscribe(WirelessDebugLifecycle.subscription);
    WirelessDebugLifecycle.subscription = -1;
    WirelessDebugLifecycle.filesDir = '';
    HdcDeviceBridge.setIdleHandler(undefined);
  }
}
