import { InstallResourceQueue } from './InstallResourceQueue';

export class TaskOwner {
  stopped: boolean = false;
  stop(): void {
    this.stopped = true;
    TaskRegistry.stop(this);
  }
}

export class TaskHandle {
  readonly key: string;
  readonly id: string;
  readonly owner?: TaskOwner;
  private hooks: Set<() => void> = new Set();
  private sealed: boolean = false;
  private running: boolean = false;
  private closing: boolean = false;
  private job: string = '';
  private submitting?: () => void;
  cancelled: boolean = false;
  interactive: boolean = false;

  constructor(key: string, id: string, owner?: TaskOwner) {
    this.key = key;
    this.id = id;
    this.owner = owner;
  }
  active(): boolean { return !this.cancelled && TaskRegistry.get(this.key) === this; }
  check(): void {
    if (!this.active()) throw new Error('已取消');
  }
  bind(job: string, onSubmit?: () => void): void {
    this.check();
    if (this.job) throw new Error('任务已绑定');
    TaskRegistry.bind(job, this);
    this.job = job;
    this.submitting = onSubmit;
  }
  // The system may have accepted the install even if the caller never receives a reply.
  commit(): void {
    this.check();
    if (this.interactive) return; // Explicit confirmations have a separate, single-use InstallApproval.
    if (this.sealed) throw new Error('安装已提交');
    this.sealed = true;
    this.submitting?.();
  }
  listen(hook: () => void): () => void {
    if (!this.active()) hook();
    else this.hooks.add(hook);
    return () => { this.hooks.delete(hook); };
  }
  cancel(): boolean {
    if (this.sealed || !this.active()) return false;
    this.cancelled = true;
    TaskRegistry.resources.cancel(this.id);
    if (this.job) TaskRegistry.resources.cancel(this.job);
    this.hooks.forEach((hook: () => void) => { try { hook(); } catch (_) {} });
    this.hooks.clear();
    return true;
  }
  // A detached page can return before native code finishes. Retain ownership until
  // the scheduler has drained the actual worker and its cancellation cleanup.
  started(): void { this.running = true; }
  drained(): void {
    this.running = false;
    if (this.closing) this.finish();
  }
  finish(): void {
    this.closing = true;
    this.hooks.clear();
    if (!this.running) TaskRegistry.release(this, this.job);
  }
}

export class TaskRegistry {
  private static tasks: Map<string, TaskHandle> = new Map();
  private static jobs: Map<string, TaskHandle> = new Map();
  static bind(id: string, task: TaskHandle): void {
    if (TaskRegistry.jobs.has(id)) throw new Error('正在处理此任务');
    TaskRegistry.jobs.set(id, task);
  }
  static job(id: string): TaskHandle | undefined { return TaskRegistry.jobs.get(id); }
  private static sequence: number = 0;
  static readonly resources: InstallResourceQueue = new InstallResourceQueue();
  static get(key: string): TaskHandle | undefined { return TaskRegistry.tasks.get(key); }
  static begin(key: string, owner?: TaskOwner): TaskHandle | undefined {
    if (owner?.stopped || TaskRegistry.tasks.has(key)) return undefined;
    const handle = new TaskHandle(key, 'task:' + (++TaskRegistry.sequence), owner);
    TaskRegistry.tasks.set(key, handle);
    return handle;
  }
  static release(handle: TaskHandle, job: string): void {
    if (TaskRegistry.jobs.get(job) === handle) TaskRegistry.jobs.delete(job);
    if (TaskRegistry.get(handle.key) === handle) TaskRegistry.tasks.delete(handle.key);
  }
  static stop(owner: TaskOwner): void {
    TaskRegistry.tasks.forEach((handle: TaskHandle) => {
      if (handle.owner === owner) handle.cancel();
    });
  }
  static async phase<T>(name: string, capacity: number, handle: TaskHandle | undefined,
    work: () => Promise<T>): Promise<T> {
    handle?.check();
    const id = handle?.id ?? 'phase:' + (++TaskRegistry.sequence);
    const release = await TaskRegistry.resources.acquire(name, id, true, capacity);
    try {
      handle?.check();
      return await work();
    } finally { release(); }
  }
}
