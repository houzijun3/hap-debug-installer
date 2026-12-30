import { IdentitySyncService } from '../data/IdentitySyncService';
import { TaskOwner, TaskRegistry } from '../jobs/TaskRegistry';
import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { UpdateProgress } from '../updates/UpdateProgress';
import { Updates } from '../updates/Updates';
import { UpdateFlow } from '../updates/UpdateFlow';
import { PERIOD } from '../updates/Policy';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { RenewalService } from '../installer/RenewalService';

export default class UpdateWorker extends WorkSchedulerExtensionAbility {
  private owner?: TaskOwner;
  onWorkStart(_work: workScheduler.WorkInfo): void {
    DeviceEnvironment.initialize();
    this.owner?.stop();
    const owner = new TaskOwner();
    this.owner = owner;
    this.run(owner).catch(() => {}).finally(() => {
      if (this.owner === owner) this.owner = undefined;
    });
  }
  onWorkStop(_work: workScheduler.WorkInfo): void { this.owner?.stop(); }
  private async run(owner: TaskOwner): Promise<void> {
    const db = new Updates(this.context);
    const ui = InstallerRuntime.owner();
    if (ui) {
      if (owner.stopped || RenewalService.paused()) return;
      await IdentitySyncService.run(ui, true).catch(() => {});
      if (owner.stopped || RenewalService.paused()) return;
      const updates = RenewalService.updates(() => UpdateFlow.scan(ui, false, false, '', owner)).catch(() => {});
      await Promise.all([updates, RenewalService.run(ui, owner, updates).catch(() => {})]);
      return;
    }
    // A cold extension has no UIAbility signing context. Pre-fetch verified
    // assets and leave submission to the next authorized runtime.
    for (const row of db.list()) {
      if (owner.stopped || InstallerRuntime.owner()) return;
      if (row.paused || db.deferred(row.bundle) || (row.retry ? row.retry > Date.now() : row.checked + PERIOD > Date.now())) continue;
      const handle = TaskRegistry.begin('app:' + row.bundle, owner);
      if (!handle) continue;
      const progress = new UpdateProgress(row.bundle, handle.id);
      try {
        const transfer = new Updates(this.context, handle);
        const item = await UpdateFlow.github(transfer, row.repo, row.preview, row.pattern);
        if (owner.stopped || InstallerRuntime.owner() || db.find(row.bundle)?.revision !== row.revision) continue;
        row.tag = item.source.tag;
        row.notes = item.source.notes;
        row.latest = row.tag;
        row.checked = Date.now();
        row.retry = 0;
        if (!item.digest || item.source.identity !== row.identity) {
          row.status = '摘要缺失或仓库身份已变化，请重新确认';
          row.paused = true;
        } else if (row.seen !== item.digest) {
          row.retry = Date.now();
          row.status = '等待安装器恢复';
          if (await transfer.network()) await transfer.download(item.url, item.digest, item.size, progress);
          else row.status = DeviceEnvironment.waitNetwork();
        }
      } catch (error) {
        row.status = String(error).slice(0, 180);
        row.retry = Date.now() + 60000;
      } finally {
        progress.end();
        handle.finish();
      }
      if (!handle.cancelled && !owner.stopped && !InstallerRuntime.owner() && db.find(row.bundle)?.revision === row.revision) db.save(row);
    }
  }
}
