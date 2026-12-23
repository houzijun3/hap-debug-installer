import { TaskHandle } from './TaskRegistry';

export class TimeoutError extends Error {
  readonly code: number = 2300028;
  constructor(message: string) { super(message); }
}

// For interruptible I/O only. The owning try/finally closes the transport on rejection.
export class Deadline {
  private idle: number = -1;
  private expire?: () => void;
  touch(): void {
    if (!this.expire) return;
    if (this.idle >= 0) clearTimeout(this.idle);
    this.idle = setTimeout(this.expire, 30000);
  }
  async stream(work: () => Promise<number>, task?: TaskHandle): Promise<number> {
    const stalled = new Promise<number>((_resolve, reject) => {
      this.expire = () => reject(new TimeoutError('下载长时间无进度，请重试'));
      this.touch();
    });
    try {
      return await Deadline.wait(() => Promise.race([work(), stalled]), 720000, '下载超时，请重试', task);
    } finally {
      if (this.idle >= 0) clearTimeout(this.idle);
      this.expire = undefined;
    }
  }
  static async wait<T>(work: () => Promise<T>, ms: number, message: string, task?: TaskHandle): Promise<T> {
    task?.check();
    if (ms <= 0) throw new TimeoutError(message);
    let timer = -1;
    let unsubscribe: (() => void) | undefined;
    const limit = new Promise<T>((_resolve, reject) => {
      timer = setTimeout(() => reject(new TimeoutError(message)), ms);
      unsubscribe = task?.listen(() => reject(new Error('已取消')));
    });
    try {
      const result = await Promise.race([limit, work()]);
      task?.check();
      return result;
    } finally {
      clearTimeout(timer);
      unsubscribe?.();
    }
  }
}
