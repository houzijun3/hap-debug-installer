export type LinkPhase = 'idle' | 'waiting' | 'restoring' | 'connected' | 'authorization' | 'failed';

// Display state only. Never use a UI phase to authorize installation or resume work.
// Each foreground session owns its results, including work deferred until after the opening animation.
export class LinkFeedback {
  static current?: LinkFeedback;
  private automatic: LinkPhase = 'waiting';
  private setup: LinkPhase = 'idle';
  private pending: number = 0;

  static foreground(): void {
    if (!LinkFeedback.current) LinkFeedback.current = new LinkFeedback();
    LinkFeedback.current.restore('waiting');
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

  startSetup(): void {
    this.pending++;
    if (this.automatic !== 'waiting' && this.automatic !== 'restoring') this.automatic = 'idle';
    this.setup = 'idle';
    this.publish();
  }

  finishSetup(result: LinkPhase): void {
    this.pending--;
    this.setup = result;
    if (this.automatic === 'connected') this.automatic = 'idle';
    this.publish();
  }

  private publish(): void {
    if (this !== LinkFeedback.current) return;
    let phase = this.automatic;
    if (this.pending > 0) phase = 'restoring';
    else if (this.setup === 'connected') phase = 'connected';
    else if (phase === 'idle' || (phase === 'failed' && this.setup === 'authorization')) phase = this.setup;
    AppStorage.setOrCreate<string>('wirelessDebugPhase', phase);
  }
}
