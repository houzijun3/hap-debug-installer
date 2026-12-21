import { DeviceEnvironment } from '../jobs/DeviceEnvironment';
import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { UpdateProgress } from '../updates/UpdateProgress';
import { Updates } from '../updates/Updates';
import { UpdateFlow } from '../updates/UpdateFlow';
import { PERIOD } from '../updates/Policy';
import { InstallerRuntime } from '../installer/InstallerRuntime';
import { RenewalService } from '../installer/RenewalService';

export default class UpdateWorker extends WorkSchedulerExtensionAbility {
  private progress?: UpdateProgress;
  private stopped: boolean = false;
  onWorkStart(_work: workScheduler.WorkInfo): void {
    DeviceEnvironment.initialize();
    this.stopped = false;
    this.run().catch(() => {});
  }
  onWorkStop(_work: workScheduler.WorkInfo): void { this.stopped = true; this.progress?.end(); }
  private async run(): Promise<void> {
    const db = new Updates(this.context);
    const ui = InstallerRuntime.owner();
    if (ui) {
      if (!this.stopped && !RenewalService.paused()) await RenewalService.run(ui).catch(() => {});
      if (this.stopped || InstallerRuntime.owner() !== ui) return;
      await RenewalService.updates(() => UpdateFlow.scan(ui));
      return;
    }
    // A cold extension has no UIAbility signing context. Pre-fetch verified
    // assets and leave submission to the next authorized runtime.
    for (const row of db.list()) {
      if (this.stopped || InstallerRuntime.owner()) return;
      if (row.paused || (row.retry ? row.retry > Date.now() : row.checked + PERIOD > Date.now())) continue;
      const progress = new UpdateProgress(row.bundle);
      this.progress = progress;
      try {
        const item = await UpdateFlow.github(db, row.repo, row.preview, row.pattern);
        if (this.stopped || InstallerRuntime.owner() || db.find(row.bundle)?.revision !== row.revision) continue;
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
          if (await db.network()) await db.download(item.url, item.digest, item.size, progress);
          else row.status = DeviceEnvironment.waitNetwork();
        }
      } catch (error) {
        row.status = String(error).slice(0, 180);
        row.retry = Date.now() + 60000;
      } finally {
        progress.end();
        if (this.progress === progress) this.progress = undefined;
      }
      if (!this.stopped && !InstallerRuntime.owner() && db.find(row.bundle)?.revision === row.revision) db.save(row);
    }
  }
}
