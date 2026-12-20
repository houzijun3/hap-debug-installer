import { common } from '@kit.AbilityKit';
import { WirelessDebugLifecycle } from '../jobs/WirelessDebugLifecycle';
import { preferences } from '@kit.ArkData';

export enum GuideStep {
  Welcome = 0, Privacy = 1, Login = 3, Verify = 4, Prepare = 5,
  Retain = 6, Tutorial = 7, Ready = 8, Complete = 9
}

/** A single durable checkpoint for both UIAbilities. Never persist a file grant or account here. */
export class FirstRun {
  private static store(context: common.UIAbilityContext): preferences.Preferences {
    try { return preferences.getPreferencesSync(context, { name: 'installer-guide' }); }
    catch (_) { throw new Error('无法读取首次设置'); }
  }
  static focus(context: common.UIAbilityContext): void {
    if (!FirstRun.complete(context)) WirelessDebugLifecycle.guideFocus(context);
    AppStorage.setOrCreate<string>('guideOwner', context.abilityInfo.name);
  }
  static blur(context: common.UIAbilityContext): void {
    WirelessDebugLifecycle.guideBlur(context);
    if (AppStorage.get<string>('guideOwner') === context.abilityInfo.name) AppStorage.setOrCreate<string>('guideOwner', '');
  }
  static read(context: common.UIAbilityContext): GuideStep {
    try {
      const step = FirstRun.store(context).getSync('step', 0);
      // 0.1.13 and earlier saved 2 after privacy consent, before login.
      if (step === 2) return GuideStep.Login;
      if (typeof step === 'number' && Number.isInteger(step) && step >= 0 && step <= GuideStep.Complete) return step;
    } catch (_) { /* No business services until a valid checkpoint is available. */ }
    return GuideStep.Welcome;
  }
  static complete(context: common.UIAbilityContext): boolean {
    return FirstRun.read(context) === GuideStep.Complete;
  }
  static save(context: common.UIAbilityContext, next: GuideStep): void {
    const store = FirstRun.store(context);
    const previous = FirstRun.read(context);
    if (previous === GuideStep.Complete) return;
    if (previous === GuideStep.Welcome && next > GuideStep.Privacy ||
      previous === GuideStep.Privacy && next > GuideStep.Privacy && next !== GuideStep.Login) {
      throw new Error('请先阅读隐私声明');
    }
    if (next === GuideStep.Complete && previous !== GuideStep.Ready) throw new Error('请先完成设置');
    try {
      store.putSync('step', next);
      store.flushSync();
    } catch (_) {
      try { store.putSync('step', previous); } catch (_) {}
      throw new Error('设置保存失败，请重试');
    }
  }
  static afterLogin(realName: boolean | undefined): GuideStep {
    return realName === false ? GuideStep.Verify : GuideStep.Prepare;
  }
}
