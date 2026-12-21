import { Motion } from '../theme/Motion';

// The review stays mounted. Only release the details layer after the return
// animation finishes, so taps cannot reach the install button underneath.
export class DetailsTransition {
  mounted: boolean = false;
  moving: boolean = false;
  progress: number = 0;
  private revision: number = 0;

  settle(open: boolean): void {
    this.revision++;
    this.progress = open ? 1 : 0;
    this.mounted = open;
    this.moving = false;
  }

  move(ui: UIContext, open: boolean, reduced: boolean): void {
    // Back may reverse the incoming transition. A second back during the
    // outgoing transition must not cancel the installation.
    if (open ? this.mounted : !this.mounted || this.progress === 0) return;
    if (reduced) {
      this.settle(open);
      return;
    }
    const revision = ++this.revision;
    this.moving = true;
    this.mounted = true;
    const options = Motion.ease(open ? Motion.push : Motion.pop, false);
    options.onFinish = (): void => {
      if (this.revision === revision) this.settle(open);
    };
    try {
      ui.animateTo(options, () => { this.progress = open ? 1 : 0; });
    } catch (_) {
      this.settle(open);
    }
  }
}
