export type UpdateStep = '正在检查' | '正在下载' | '正在校验' | '正在签名' | '正在安装' | '更新完成';

export class UpdateFrame {
  bundle: string;
  step: UpdateStep;
  bytes: number;
  total: number;
  constructor(bundle: string, step: UpdateStep, bytes: number = 0, total: number = 0) {
    this.bundle = bundle;
    this.step = step;
    this.bytes = bytes;
    this.total = total;
  }
}

type ProgressObserver = (frames: UpdateFrame[]) => void;

// One live handle per bundle. Late network callbacks can never replace a newer task.
export class UpdateProgress {
  private static tasks: Map<string, UpdateProgress> = new Map<string, UpdateProgress>();
  private static observers: Set<ProgressObserver> = new Set<ProgressObserver>();
  private frame: UpdateFrame;
  private lastBytesAt: number = -1;
  private expiry: number = -1;

  constructor(bundle: string) {
    this.frame = new UpdateFrame(bundle, '正在检查');
    UpdateProgress.tasks.get(bundle)?.cancelExpiry();
    UpdateProgress.tasks.set(bundle, this);
    UpdateProgress.emit();
  }

  private static snapshots(): UpdateFrame[] {
    const rows: UpdateFrame[] = [];
    UpdateProgress.tasks.forEach((task: UpdateProgress) => { rows.push(task.frame); });
    return rows;
  }
  static watch(observer: ProgressObserver): void {
    UpdateProgress.observers.add(observer);
    observer(UpdateProgress.snapshots());
  }
  static unwatch(observer: ProgressObserver): void {
    UpdateProgress.observers.delete(observer);
    if (UpdateProgress.observers.size === 0) {
      UpdateProgress.tasks.forEach((task: UpdateProgress) => {
        if (task.frame.step === '更新完成') task.end();
      });
    }
  }
  private static emit(): void {
    if (!UpdateProgress.observers.size) return;
    const rows = UpdateProgress.snapshots();
    UpdateProgress.observers.forEach((observer: ProgressObserver) => {
      try { observer(rows); } catch (_) { /* A detached view must not interrupt installation. */ }
    });
  }
  static clear(bundle: string): void { UpdateProgress.tasks.get(bundle)?.end(); }
  private current(): boolean { return UpdateProgress.tasks.get(this.frame.bundle) === this; }
  private cancelExpiry(): void {
    if (this.expiry >= 0) clearTimeout(this.expiry);
    this.expiry = -1;
  }
  stage(step: UpdateStep): void {
    if (!this.current() || this.frame.step === step || this.frame.step === '更新完成') return;
    this.frame = new UpdateFrame(this.frame.bundle, step);
    UpdateProgress.emit();
  }
  downloaded(bytes: number, total: number): void {
    if (!this.current() || this.frame.step === '更新完成') return;
    const now = Date.now();
    if (bytes && this.frame.step !== '正在下载') return;
    if (bytes && this.lastBytesAt >= 0 && now - this.lastBytesAt < 100) return;
    this.lastBytesAt = bytes ? now : -1;
    this.frame = new UpdateFrame(this.frame.bundle, '正在下载', bytes, total);
    UpdateProgress.emit();
  }
  end(success: boolean = false): void {
    if (!this.current()) return;
    this.cancelExpiry();
    if (success && UpdateProgress.observers.size) {
      this.stage('更新完成');
      if (this.current()) this.expiry = setTimeout(() => this.end(), 1250);
      return;
    }
    UpdateProgress.tasks.delete(this.frame.bundle);
    UpdateProgress.emit();
  }
}
