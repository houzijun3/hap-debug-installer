# HAP调测安装器 0.1.7 接入

从 0.1.20 起实验性支持鸿蒙电脑。接口始终只操作本机，无需传入设备地址。电脑端安装包须在入口模块的 `deviceTypes` 中声明 `2in1`。

复制 [SDK](https://github.com/houzijun3/hap-debug-installer/tree/v0.1.7/sdk) 中的 Installer.ets，随附 MIT 声明。SDK 和本文示例允许商业及闭源使用。独立应用通过公开接口调用安装器享有[接口调用豁免](https://github.com/houzijun3/hap-debug-installer/blob/main/ADDITIONAL-PERMISSIONS.md)。保留原有 `hapdebuginstaller://fileopen` 检测和文件授权方式，详见 README。

使用显式 Want 指定安装器包名 `io.github.houzijun3.hapdebuginstaller` 和 `InstallAbility`，action 为 `ohos.want.action.viewData`。仅可为本应用请求，调用者由系统提供，包名参数无效。请在用户操作后发起请求。requestId 为 1 至 64 位字母、数字、下划线、点或短横线，每次生成唯一值，并在调用前保存到本机。

- `hapdebuginstaller://subscribe` 使用 repository（仓库网址或 owner/repo）和 preview（布尔值，默认 false）。首次添加或更换来源时需要用户确认信任。重复请求相同订阅会返回已有订阅状态，保留暂停设置。更改通道或附件规则需用户确认。拒绝不会修改现有订阅。
- `hapdebuginstaller://update` 使用 url（GitHub Release 标签页、Release HAP 附件或公开 HTTPS 直链）。可选 version、notes 和 sha256（64 位十六进制）。直链需直接返回文件。用户点更新才安装，单次更新不添加订阅。发布包的真实内部版本号必须更高。
- 原 URI、原 requestId 加 query=true 可在调用方升级退出并重启后查询回执。没有结果时不要假定成功。请保留请求标识以便稍后重查。

```ts
// SPDX-License-Identifier: MIT
import { common } from '@kit.AbilityKit';
import { callInstaller, InstallerRequest } from './Installer';

async function subscribe(context: common.UIAbilityContext, savedId: string) {
  const request = new InstallerRequest();
  request.requestId = savedId;
  request.repository = 'owner/repo';
  request.preview = false;
  return callInstaller(context, 'subscribe', request);
}

async function update(context: common.UIAbilityContext, savedId: string, query: boolean) {
  const request = new InstallerRequest();
  request.requestId = savedId;
  request.url = 'https://github.com/owner/repo/releases/tag/v1.2.0';
  request.query = query;
  return callInstaller(context, 'update', request);
}
```

读取 resultCode 与 want.parameters，0 对应 installed（订阅成功时还需检查 subscribed），1 对应 cancelled，2 对应 failed。返回 requestId、status、bundleName、version、subscribed、retained 和 message。先核对请求标识和本应用包名。不要将返回文本作为脚本执行。
