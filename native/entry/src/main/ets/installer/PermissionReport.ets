import { SideloadAclPolicy } from '../data/SideloadAclPolicy';
import { PackageArchive } from '../jobs/PackageArchive';
const labels: Record<string, string> = {
  'CAMERA': '相机|拍摄照片或视频', 'MICROPHONE': '麦克风|录制周围声音',
  'LOCATION': '精确位置|获取设备的精确位置', 'APPROXIMATELY_LOCATION': '大致位置|获取设备所在区域',
  'LOCATION_IN_BACKGROUND': '后台定位|应用在后台时仍可获取位置',
  'READ_CONTACTS': '读取通讯录|查看联系人信息', 'WRITE_CONTACTS': '写入通讯录|新增或修改联系人',
  'READ_IMAGEVIDEO': '读取图片和视频|查看图库中的照片和视频', 'WRITE_IMAGEVIDEO': '写入图片和视频|修改图库中的图片和视频',
  'SHORT_TERM_WRITE_IMAGEVIDEO': '临时保存图片和视频|在短时间内向图库写入文件',
  'READ_PASTEBOARD': '读取剪贴板|读取你复制的内容', 'READ_AUDIO': '读取音频|访问设备中的音频文件',
  'WRITE_AUDIO': '写入音频|修改设备中的音频文件', 'READ_MEDIA': '读取媒体|访问媒体文件',
  'WRITE_MEDIA': '写入媒体|修改媒体文件', 'MEDIA_LOCATION': '媒体位置信息|读取照片等媒体记录的拍摄位置',
  'READ_DOCUMENT': '读取文档|访问设备中的文档', 'WRITE_DOCUMENT': '写入文档|新建或修改文档',
  'READ_WRITE_DOWNLOAD_DIRECTORY': '读取下载目录|读取和修改下载目录的下载文件',
  'READ_WRITE_DOCUMENTS_DIRECTORY': '读写文档目录|读取和修改文档',
  'READ_WRITE_DESKTOP_DIRECTORY': '读写桌面目录|读取和修改桌面文件',
  'FILE_ACCESS_PERSIST': '持久文件访问|保留已获得的文件访问权限',
  'READ_WRITE_USER_FILE': '读写用户文件|读取和修改用户文件',
  'GET_ALL_BUNDLE_INFO': '已安装应用列表|读取设备上已安装应用的信息',
  'GET_BUNDLE_INFO': '查询应用信息|读取应用的版本和基本信息',
  'READ_CALENDAR': '读取日历|查看日程信息', 'WRITE_CALENDAR': '写入日历|新增或修改日程',
  'READ_WHOLE_CALENDAR': '读取全部日历|查看全部日历和日程', 'WRITE_WHOLE_CALENDAR': '写入全部日历|管理全部日历和日程',
  'ACCESS_BLUETOOTH': '蓝牙|发现或连接附近的蓝牙设备', 'ACCESS_NEARLINK': '星闪|访问附近的星闪设备',
  'DIRECT_CALL': '直接拨号|发起电话呼叫', 'ACTIVITY_MOTION': '运动信息|读取活动和运动信息',
  'READ_HEALTH_DATA': '健康数据|读取个人健康信息', 'CUSTOM_SCREEN_CAPTURE': '屏幕捕获|获取屏幕显示的内容',
  'DISTRIBUTED_DATASYNC': '多设备协同|与其他设备同步数据', 'FLOAT_VIEW': '悬浮窗|在其他应用上方显示内容',
  'APP_TRACKING_CONSENT': '应用跟踪|申请跟踪用户在应用中的活动',
  'INTERNET': '访问互联网|通过网络收发数据', 'GET_NETWORK_INFO': '获取网络信息|读取当前网络连接状态',
  'GET_WIFI_INFO': '获取 Wi-Fi 信息|查看无线网络连接信息', 'VIBRATE': '振动|使用设备振动功能',
  'KEEP_BACKGROUND_RUNNING': '后台运行|申请在后台持续执行任务'
};

export class PermissionEntry {
  key: string = '';
  label: string = '';
  use: string = '';
  sensitive: boolean = false;
  restricted: boolean = false;
  added: boolean = false;
}

export class PermissionReport {
  entries: PermissionEntry[] = [];
  summary: string = '';
  difference: string = '';
  failed: boolean = false;

  static async inspect(path: string): Promise<PermissionReport> {
    const report = new PermissionReport();
    try {
      const keys = await PackageArchive.permissions(path);
      const restricted = SideloadAclPolicy.effective(keys);
      for (const key of Array.from(new Set(keys))) {
        const entry = new PermissionEntry();
        entry.key = key;
        const name = key.slice('ohos.permission.'.length);
        const copy = labels[name]?.split('|');
        entry.label = copy?.[0] || '其他权限';
        entry.use = copy?.[1] || '用途未注明';
        entry.restricted = restricted.includes(key);
        entry.sensitive = SideloadAclPolicy.userGrants.includes(key);
        report.entries.push(entry);
      }
      report.compare(false);
    } catch (_) {
      report.failed = true;
      report.summary = '无法读取安装包权限';
    }
    return report;
  }

  compare(updating: boolean, old?: string[]): void {
    if (this.failed) return;
    for (const entry of this.entries) {
      entry.added = updating && old !== undefined && !old.includes(entry.key);
    }
    this.entries.sort((a: PermissionEntry, b: PermissionEntry) =>
      Number(b.restricted) - Number(a.restricted) || Number(b.added) - Number(a.added) ||
      Number(b.sensitive) - Number(a.sensitive));
    const added = this.entries.filter((entry: PermissionEntry) => entry.added).length;
    this.summary = this.entries.length ? '共 ' + this.entries.length + ' 项' : '未声明应用权限';
    const current = new Set(this.entries.map((entry: PermissionEntry) => entry.key));
    const removed = old?.filter((key: string) => !current.has(key)).length ?? 0;
    this.difference = !updating ? '' : !old ? '无法对比旧版权限' :
      added && removed ? '新增 ' + added + ' 项，减少 ' + removed + ' 项' :
      added ? '新增 ' + added + ' 项权限' : removed ? '减少 ' + removed + ' 项权限' : '与已安装版本相比无变化';
  }
}
