import { deviceInfo } from '@kit.BasicServicesKit';
import { DeviceInstallTarget } from './DeviceInstallTarget';

/** Hardware identity is process-wide. Window metrics belong to each page. */
export class DeviceEnvironment {
  static initialize(): void {
    let type = '';
    try { type = deviceInfo.deviceType; } catch (_) {}
    DeviceInstallTarget.localKind = DeviceInstallTarget.kind(type || '');
  }

  static desktop(): boolean { return DeviceInstallTarget.localKind === 'pc'; }

  static localType(): string {
    const kind = DeviceInstallTarget.localKind;
    if (!kind) throw new Error('当前设备暂不支持本机调试');
    return kind === 'pc' ? '2in1' : kind;
  }

  static requireCompatible(types: string[]): void {
    if (DeviceEnvironment.localType() === '2in1' && !types.includes('2in1')) {
      throw new Error('安装包未声明支持鸿蒙电脑');
    }
  }

  static waitNetwork(): string {
    return DeviceEnvironment.desktop() ? '等待 Wi-Fi 或有线网络' : '等待 Wi-Fi';
  }
}
