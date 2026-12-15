// Navigation material and geometry from QSStore (MIT), without the store sidebar.
import { uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hdsMaterial } from '@kit.UIDesignKit';
import { Palette } from './Palette';
import { I18n } from '../data/I18n';

/** Shared native material policy. Keep system foreground resources intact for native inversion. */
export class StoreMaterial {
  private static immersiveSupported: boolean | undefined;
  private static dockMaterials: Map<string, uiMaterial.ImmersiveMaterial> = new Map();
  static supported(mode: string = 'adaptive'): boolean {
    // Preference is not capability: turning it back on must reuse the device result.
    if (mode === 'off') return false;
    if (StoreMaterial.immersiveSupported === undefined) {
      try {
        StoreMaterial.immersiveSupported = deviceInfo.sdkApiVersion >= 26 &&
          uiMaterial.isImmersiveMaterialSupported() === true && MaterialPreferences.supported();
        if(StoreMaterial.immersiveSupported){
          // Some API 26 builds expose the API while the material service cannot
          // initialize. Check once before any control switches to transparent.
          new uiMaterial.ImmersiveMaterial({style:MaterialPreferences.style('adaptive'),
            materialColor:'#00000000',colorInvert:true,applyShadow:false,interactive:false});
        }
      } catch (_) { StoreMaterial.immersiveSupported = false; }
    }
    return StoreMaterial.immersiveSupported;
  }
  static glass(mode: string, dark: boolean, shadow: boolean = true,
    lightColor: string = Palette.forMode(dark).surface): uiMaterial.ImmersiveMaterial {
    if (mode === 'off') throw new Error(I18n.t('沉浸光感已关闭'));
    return new uiMaterial.ImmersiveMaterial({ style: MaterialPreferences.style(mode),
      materialColor: '#00000000', colorInvert: true, applyShadow: shadow, interactive: true,
      lightEffect: { color: MaterialPreferences.lightColor(mode, lightColor) } });
  }
  /** Dock controls cast their shadows outside the clipped native material. */
  static dock(mode: string, dark: boolean): uiMaterial.ImmersiveMaterial {
    const key = mode + ':' + dark;
    const existing = StoreMaterial.dockMaterials.get(key);
    if (existing) return existing;
    const material = StoreMaterial.glass(mode, dark, false);
    StoreMaterial.dockMaterials.set(key, material);
    return material;
  }
  static navigationColor(selected: boolean, icon: boolean = false): ResourceColor {
    if (icon) return selected ? $r('sys.color.icon_emphasize') : $r('sys.color.icon_primary');
    return selected ? $r('sys.color.font_emphasize') : $r('sys.color.font_primary');
  }
}

export type MaterialMode = 'adaptive' | 'strong' | 'balanced' | 'weak' | 'off';

/** User preference maps to the official HDS grades, without overriding device capability. */
export class MaterialPreferences {
  private static immersiveSupported: boolean | undefined;
  static normalize(value: string): MaterialMode {
    return value === 'strong' || value === 'balanced' || value === 'weak' || value === 'off' ? value : 'adaptive';
  }
  /** Component material has no writable device level; vary thickness and touch light instead. */
  static style(value: string): uiMaterial.ImmersiveStyle {
    const mode = MaterialPreferences.normalize(value);
    return mode === 'strong' ? uiMaterial.ImmersiveStyle.ULTRA_THIN : mode === 'weak' ?
      uiMaterial.ImmersiveStyle.REGULAR : uiMaterial.ImmersiveStyle.THIN;
  }
  static lightColor(value: string, color: string): string {
    const mode = MaterialPreferences.normalize(value);
    if (mode !== 'balanced' && mode !== 'weak') return color;
    const alpha = Math.round(255 * (mode === 'balanced' ? 0.7 : 0.35)).toString(16).padStart(2, '0');
    return '#' + alpha + color.substring(1);
  }
  static level(value: string): hdsMaterial.MaterialLevel {
    if (value === 'off') return hdsMaterial.MaterialLevel.SMOOTH;
    if (value === 'adaptive') return hdsMaterial.MaterialLevel.ADAPTIVE;
    if (!MaterialPreferences.supported()) return hdsMaterial.MaterialLevel.SMOOTH;
    return value === 'strong' ? hdsMaterial.MaterialLevel.EXQUISITE : value === 'balanced' ?
      hdsMaterial.MaterialLevel.GENTLE : hdsMaterial.MaterialLevel.SMOOTH;
  }
  static supported(): boolean {
    if (MaterialPreferences.immersiveSupported === undefined) {
      try { MaterialPreferences.immersiveSupported = hdsMaterial.getSystemMaterialTypes()
        .includes(hdsMaterial.MaterialType.IMMERSIVE); }
      catch (_) { MaterialPreferences.immersiveSupported = false; }
    }
    return MaterialPreferences.immersiveSupported;
  }
  static type(value: string = 'adaptive'): hdsMaterial.MaterialType {
    if (value === 'off') return hdsMaterial.MaterialType.NONE;
    return MaterialPreferences.supported()?hdsMaterial.MaterialType.IMMERSIVE:hdsMaterial.MaterialType.ADAPTIVE;
  }
}

export class StoreLayout {
  static readonly navigationBottomMargin: number = 20;
  static readonly navigationHeight: number = 56;
  static navigationBarWidth(width: number, height: number): number {
    const wide = Number.isFinite(width) && (width >= 840 ||
      (width >= 600 && Number.isFinite(height) && height > 0 && width / height >= 0.8));
    const desired = wide ? 320 : 280;
    return Number.isFinite(width) && width > 0 ? Math.min(desired, Math.max(0, width - 24)) : desired;
    }
}

@Component
export struct StoreNavigationSurface {
  @Prop darkMode: boolean = false;
  @Prop sceneScale: number = 1;
  build() {
    Column().width('100%').height('100%')
      .backgroundColor('#A6' + Palette.forMode(this.darkMode).surface.substring(1))
      .backgroundEffect({ radius: 24 / this.sceneScale, saturation: 1.1, brightness: 1,
        color: '#33' + Palette.forMode(this.darkMode).surface.substring(1),
        policy: BlurStyleActivePolicy.ALWAYS_ACTIVE }, { disableSystemAdaptation: true })
      .borderRadius(28 / this.sceneScale).clip(true)
      .border({ width: 0.5 / this.sceneScale, color: Palette.forMode(this.darkMode).border,
        radius: 28 / this.sceneScale })
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants')
  }
}
