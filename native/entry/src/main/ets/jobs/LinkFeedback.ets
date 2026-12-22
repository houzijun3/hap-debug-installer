export type LinkPhase = 'idle' | 'waiting' | 'restoring' | 'connected' | 'authorization' | 'failed';

// Display state only. Never use a UI phase to authorize installation or resume work.
// Each foreground session owns its results, including work deferred until after the opening animation.
export class LinkFeedback {
  static current?: LinkFeedback;
  private automatic: LinkPhase = 'waiting';
  private setup: LinkPhase = 'idle';
  private preparing: boolean = false;
  private attempt: number = 0;
  private readonly linked: () => boolean;

  private constructor(linked: () => boolean) {
    this.linked = linked;
  }

  static foreground(linked: () => boolean): LinkFeedback {
    if (!LinkFeedback.current) LinkFeedback.current = new LinkFeedback(linked);
    LinkFeedback.current.restore('waiting');
    return LinkFeedback.current;
  }

  static background(): void {
    LinkFeedback.current = undefined;
    AppStorage.setOrCreate<string>('wirelessDebugPhase', 'idle');
  }

  restore(phase: LinkPhase): void {
    // A deferred check can be skipped because setup already owns the link.
    // Keep that result until the check actually completes or a new session starts.
    const firstProbe = this.automatic === 'waiting' || this.automatic === 'restoring';
    if (phase === 'waiting' || phase === 'connected' ||
      (phase === 'restoring' && (!firstProbe || this.setup === 'connected'))) this.setup = 'idle';
    this.automatic = phase;
    this.publish();
  }

  // Probes by installation and renewal can change the link without a restore event.
  linkChanged(): void {
    if (this.automatic !== 'waiting' && this.automatic !== 'restoring') this.automatic = 'idle';
    this.setup = 'idle';
    this.publish();
  }

  startSetup(): number {
    this.attempt++;
    this.preparing = true;
    if (this.automatic !== 'waiting' && this.automatic !== 'restoring') this.automatic = 'idle';
    this.setup = 'idle';
    this.publish();
    return this.attempt;
  }

  finishSetup(attempt: number, result: LinkPhase): void {
    if (attempt !== this.attempt) return;
    this.preparing = false;
    this.setup = result;
    if (this.automatic === 'connected') this.automatic = 'idle';
    this.publish();
  }

  private publish(): void {
    if (this !== LinkFeedback.current) return;
    const linked = this.linked();
    let phase = this.automatic;
    if (this.preparing) phase = 'restoring';
    else if (linked) phase = 'connected';
    else if (phase === 'idle' || (phase === 'failed' && this.setup === 'authorization')) phase = this.setup;
    // Completion can arrive after another operation has already released the link.
    if (phase === 'connected' && !linked) phase = 'idle';
    AppStorage.setOrCreate<string>('wirelessDebugPhase', phase);
  }
}
