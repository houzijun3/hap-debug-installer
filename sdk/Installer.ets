// SPDX-License-Identifier: MIT
import { common, Want } from '@kit.AbilityKit';

export class InstallerRequest {
  requestId: string = '';
  repository: string = '';
  preview: boolean = false;
  url: string = '';
  version: string = '';
  notes: string = '';
  sha256: string = '';
  query: boolean = false;
}

export async function callInstaller(context: common.UIAbilityContext, operation: 'subscribe' | 'update',
  request: InstallerRequest): Promise<common.AbilityResult> {
  const want: Want = {
    bundleName: 'io.github.houzijun3.hapdebuginstaller',
    abilityName: 'InstallAbility',
    action: 'ohos.want.action.viewData',
    uri: 'hapdebuginstaller://' + operation,
    parameters: { requestId: request.requestId, repository: request.repository, preview: request.preview,
      url: request.url, notes: request.notes, version: request.version, sha256: request.sha256, query: request.query }
  };
  const result = await context.startAbilityForResult(want);
  if (result.want?.parameters?.['requestId'] !== request.requestId) throw new Error('请求回执不匹配');
  return result;
}
