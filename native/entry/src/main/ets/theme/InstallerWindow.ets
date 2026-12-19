import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { FirstRun } from '../installer/FirstRun';
import { Palette } from './Palette';

export class WindowInsets {
  top: number = 0;
  bottom: number = 0;
  left: number = 0;
  right: number = 0;
}

/** Each ability owns its own window. The routed installer shares the entry window. */
export class InstallerWindow {
  static async load(stage: window.WindowStage, context: common.UIAbilityContext, installer: boolean): Promise<void> {
    const win = stage.getMainWindowSync();
    const systemDark = context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate<boolean>('installerSystemDark', systemDark);
    let mode = 0;
    try {
      const store = preferences.getPreferencesSync(context, { name: 'installer-display' });
      mode = Number(store.getSync('appearance', 0));
    } catch (_) {}
    AppStorage.setOrCreate<number>('installerAppearance', mode);
    const dark = mode === 2 || (mode === 0 && systemDark);
    const guided = !FirstRun.complete(context);
    const background = installer && !guided ? InstallerWindow.background(dark) : Palette.forMode(dark).bg;
    // Changing full-screen layout can reset system bar properties.
    if (!DeviceEnvironment.desktop()) await win.setWindowLayoutFullScreen(true).catch(() => console.warn('Full-screen layout unavailable'));
    InstallerWindow.paint(win, background, dark);
    await stage.loadContent(guided ? 'pages/Welcome' : (installer ? 'pages/Installer' : 'pages/Index'));
    // Some builds only accept a backing colour after the content is mounted.
    InstallerWindow.paint(win, background, dark);
  }
  static insets(ui: UIContext): WindowInsets {
    const safe = new WindowInsets();
    if (DeviceEnvironment.desktop()) return safe;
    const win = window.findWindow(ui.getWindowName() ?? '');
    for (const kind of [window.AvoidAreaType.TYPE_SYSTEM, window.AvoidAreaType.TYPE_CUTOUT,
      window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR]) {
      try {
        const area = win.getWindowAvoidArea(kind);
        safe.top = Math.max(safe.top, ui.px2vp(area.topRect.height));
        safe.bottom = Math.max(safe.bottom, ui.px2vp(area.bottomRect.height));
        safe.left = Math.max(safe.left, ui.px2vp(area.leftRect.width));
        safe.right = Math.max(safe.right, ui.px2vp(area.rightRect.width));
      } catch (_) { /* A floating window may have no navigation indicator. */ }
    }
    return safe;
  }
  // Blur the scrolling pixels only. System text and the floating dock are separate layers.
  static statusBlur(top: number, height: number): LinearGradientBlurOptions {
    const edge = Math.min(0.99, (top + 10) / Math.max(1, height));
    return { direction: GradientDirection.Bottom,
      fractionStops: [[1, 0], [0.95, edge * 0.50], [0.45, edge * 0.78], [0, edge], [0, 1]] };
  }
  static background(dark: boolean): string { return dark ? '#000000' : '#F2F3F5'; }
  static paint(win: window.Window, background: string, dark: boolean): void {
    const ink = dark ? '#FFFFFF' : '#171717';
    try { win.setWindowBackgroundColor(background); } catch (_) {}
    if (DeviceEnvironment.desktop()) return;
    win.setWindowSystemBarProperties({ statusBarColor: '#00000000', statusBarContentColor: ink,
      navigationBarColor: '#00000000', navigationBarContentColor: ink }).catch(() => {});
  }
  private win?: window.Window;
  private callback?: () => void;
  private readonly update = (): void => { this.callback?.(); };
  watch(ui: UIContext, callback: () => void): void {
    this.stop();
    try {
      this.win = window.findWindow(ui.getWindowName() ?? '');
      this.callback = callback;
      this.win.on('avoidAreaChange', this.update);
      this.win.on('windowSizeChange', this.update);
    } catch (_) { this.stop(); }
  }
  stop(): void {
    this.callback = undefined;
    try { this.win?.off('avoidAreaChange', this.update); } catch (_) {}
    try { this.win?.off('windowSizeChange', this.update); } catch (_) {}
    this.win = undefined;
  }
}
