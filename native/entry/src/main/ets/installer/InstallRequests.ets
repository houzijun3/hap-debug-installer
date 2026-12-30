import type { Candidate } from '../updates/UpdateFlow';
import type { InstallJob } from '../jobs/InstallJob';
import { Want } from '@kit.AbilityKit';

export type InstallOutcome = 'installed' | 'cancelled' | 'failed';
export class InstallRequest {
  finishSession: number = -1;
  finishRevision: number = -1;
  id: number = 0;
  requestId: string = '';
  callerCode: string = '';
  uri: string = '';
  caller: string = '';
  operation: string = '';
  link: string = '';
  digest: string = '';
  notes: string = '';
  preview: boolean = false;
  query: boolean = false;
}
export class InstallResponse {
  status: InstallOutcome = 'cancelled';
  bundleName: string = '';
  version: string = '';
  subscribed: boolean = false;
  retained: boolean = false;
  opened: boolean = false;
  message: string = '';
}
export class InstallRequests {
  // A picker grant belongs to EntryAbility. Keep its sandbox preview separate
  // from exported Want requests, including when both windows are in use.
  static update?: Candidate;
  private static local?: InstallJob;
  private static failure: string = '';
  static localPending(): boolean { return !!InstallRequests.local || !!InstallRequests.failure; }
  static stageLocalFailure(message: string): void {
    if (InstallRequests.localPending()) throw new Error('已有本地安装请求');
    InstallRequests.failure = message;
    InstallRequests.interaction++;
  }
  static takeLocalFailure(): string {
    const message = InstallRequests.failure;
    InstallRequests.failure = '';
    return message;
  }
  static stageLocal(preview: InstallJob): void {
    if (InstallRequests.localPending()) throw new Error('已有本地安装请求');
    InstallRequests.local = preview;
    InstallRequests.interaction++;
  }
  static takeLocal(): InstallJob | undefined {
    const preview = InstallRequests.local;
    InstallRequests.local = undefined;
    return preview;
  }
  private static queue: InstallRequest[] = [];
  private static nextId: number = 0;
  private static interaction: number = 0;
  static revision(): number { return InstallRequests.interaction; }
  private static completeHandler: ((request: InstallRequest, response: InstallResponse) => Promise<void>) | undefined;
  static configure(handler: (request: InstallRequest, response: InstallResponse) => Promise<void>): void {
    InstallRequests.completeHandler = handler;
  }
  static receive(want: Want): void {
    const request = new InstallRequest(); request.id = ++InstallRequests.nextId;
    const streams = want.parameters?.['ability.params.stream'];
    request.uri = want.uri || (typeof streams === 'string' ? streams :
      Array.isArray(streams) && streams.length === 1 && typeof streams[0] === 'string' ? streams[0] as string : '');
    request.requestId = typeof want.parameters?.['requestId'] === 'string' ? want.parameters['requestId'] as string : '';
    if (request.uri === 'hapdebuginstaller://update' || request.uri === 'hapdebuginstaller://subscribe') {
      request.operation = request.uri.split('//')[1];
      const param = (key: string): string => {
        const value = want.parameters?.[key];
        return typeof value === 'string' ? value : '';
      };
      request.caller = param('ohos.aafwk.param.callerBundleName');
      request.query = want.parameters?.['query'] === true;
      request.link = param(request.operation === 'subscribe' ? 'repository' : 'url');
      request.digest = param('sha256');
      request.notes = (param('version') + '\n' + param('notes')).trim().slice(0, 12000);
      request.preview = want.parameters?.['preview'] === true;
    }
    const code = want.parameters?.['ohos.extra.param.key.callerRequestCode'];
    if (typeof code === 'string') request.callerCode = code;
    else if (typeof code === 'number' && Number.isInteger(code)) request.callerCode = String(code);
    InstallRequests.queue.push(request);
    InstallRequests.interaction++;
    InstallRequests.publish();
  }
  static current(): InstallRequest | undefined { return InstallRequests.queue[0]; }
  static superseded(id: number, stage: string): boolean {
    return InstallRequests.current()?.id === id && InstallRequests.queue.length > 1 &&
      (stage === 'blocked' || stage === 'retry' || stage === 'connect' || stage === 'login');
  }
  static pending(): boolean { return InstallRequests.queue.length > 0; }
  private static publish(): void {
    AppStorage.setOrCreate<number>('installerRequestRevision', (AppStorage.get<number>('installerRequestRevision') ?? 0) + 1);
  }
  static async finish(id: number, response: InstallResponse): Promise<void> {
    const current = InstallRequests.current();
    if (!current || current.id !== id) throw new Error('安装会话已变化');
    InstallRequests.queue.shift();
    InstallRequests.publish();
    try {
      if (InstallRequests.completeHandler) await InstallRequests.completeHandler(current, response);
    } catch (error) {
      InstallRequests.queue.unshift(current);
      InstallRequests.publish();
      throw error as Error;
    }
  }
  static dispose(): number[] {
    const ids = InstallRequests.queue.map((request: InstallRequest) => request.id);
    InstallRequests.queue = []; InstallRequests.completeHandler = undefined;
    InstallRequests.publish(); return ids;
  }
}
