# HAP调测安装器

用于 HarmonyOS 手机、平板和电脑的本机调测安装工具。基于 [QSStore](https://github.com/thx853068675-dev/QSStore) 独立维护，主体按 [AGPL-3.0-only](LICENSE) 开源。独立应用享有[公开接口调用豁免](ADDITIONAL-PERMISSIONS.md)。[SDK 和示例](sdk/) 采用 MIT，允许商业及闭源接入。历史版本许可不变。

1.0.3 修复旧签名身份被误判为共享设备，支持选择自动轮换证书与 WebDAV 首次登记主设备。安装完成后点「完成」或成功打开应用，自动关闭安装器窗口。

发布包未签名，首次安装请先阅读[使用与恢复说明](USAGE.md)。

[下载](https://github.com/houzijun3/hap-debug-installer/releases) · [构建](native/README.md) · [开放源代码许可](THIRD_PARTY_NOTICES.md)

## 第三方应用接入

[自动更新与第三方接入文档](INTEGRATION.md)

从 0.1.5 起，其他鸿蒙应用可以先检测安装器，再将单个 HAP 交给它。安装前仍需用户在安装器中确认。

**1. 声明要查询的链接**

在调用方的 `entry/src/main/module.json5` 中，将 `hapdebuginstaller` 加入 `module.querySchemes`。如果已有其他项，保留它们。

```json5
{
  "module": {
    "querySchemes": ["hapdebuginstaller"]
  }
}
```

**2. 检测助手并打开 HAP**

在用户点击安装后调用以下函数。传入当前页面的 `UIAbilityContext` 和有权授予读取权限的本地 HAP 文件 URI。对于已下载到应用沙箱的文件，可用 `@kit.CoreFileKit` 的 `fileUri.getUriFromPath(path)` 生成 URI。

```ts
import { bundleManager, common, wantConstant } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';

export async function openInstaller(context: common.UIAbilityContext, uri: string) {
  try {
    if (!bundleManager.canOpenLink('hapdebuginstaller://fileopen')) return undefined;

    const requestId = util.generateRandomUUID();
    const result = await context.startAbilityForResult({
      bundleName: 'io.github.houzijun3.hapdebuginstaller',
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.default'],
      type: 'openharmony.hap',
      uri,
      flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION,
      parameters: { requestId }
    });
    return result.want?.parameters?.['requestId'] === requestId ? result : undefined;
  } catch (error) {
    return undefined;
  }
}
```

专用链接只用于检测。`canOpenLink` 无法确认处理链接的应用身份，因此传递文件时要保留示例中的 `bundleName`。这条接入路径无需查询已安装应用列表。

**3. 处理结果**

- 未检测到链接、查询或拉起异常、回调不匹配时，示例返回 `undefined`。此时保留原文件，可提供「另存为 HAP」。
- 返回码 `0`、`1`、`2` 分别对应已安装、已取消、安装失败。报告成功前还应核对返回参数中的 `status` 为 `installed`，且 `bundleName` 与待安装应用一致。
- 没有收到匹配的回调时，安装结果尚未确认。可在安装器的「管理」页核对，详见[使用说明](USAGE.md#其他应用调用)。
