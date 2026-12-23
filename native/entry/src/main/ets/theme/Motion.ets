import { curves } from '@kit.ArkUI';

// Shared timing for the home window, guide and package details. No global animation clock.
export class Motion {
  static readonly color: number = 160;
  static readonly content: number = 220;
  static readonly tab: number = 260;
  static readonly push: number = 320;
  static readonly pop: number = 280;
  static readonly entrance: number = 420;
  static readonly burst: number = 695;
  static readonly guideTitle: number = 360;
  static readonly guideContent: number = 300;
  static readonly guideItem: number = 260;

  static ease(duration: number, reduced: boolean, delay: number = 0): AnimateParam {
    return { duration: reduced ? 0 : duration, delay: reduced ? 0 : delay, curve: Curve.EaseOut };
  }

  static spring(reduced: boolean, delay: number = 0): AnimateParam {
    if (reduced) return Motion.ease(0, true);
    return { duration: 360, delay: delay, curve: curves.springMotion(0.34, 0.84) };
  }

  static press(reduced: boolean): ClickEffect | null {
    if (reduced) return null;
    return { level: ClickEffectLevel.LIGHT, scale: 0.97 };
  }

  static slide(split: boolean, reduced: boolean): TransitionEffect {
    if (reduced) return TransitionEffect.IDENTITY;
    const enter = TransitionEffect.translate({ x: split ? 0 : 36, y: split ? 10 : 0 })
      .combine(TransitionEffect.opacity(0)).animation(Motion.ease(split ? Motion.content : Motion.push, false));
    const exit = TransitionEffect.translate({ x: split ? 0 : 28, y: split ? 6 : 0 })
      .combine(TransitionEffect.opacity(0)).animation(Motion.ease(split ? 150 : Motion.pop, false));
    return TransitionEffect.asymmetric(enter, exit);
  }

  static appear(reduced: boolean, delay: number = 0, scale: number = 1): TransitionEffect {
    if (reduced) return TransitionEffect.IDENTITY;
    const enter = TransitionEffect.opacity(0).combine(TransitionEffect.scale({ x: scale, y: scale }))
      .combine(TransitionEffect.translate({ y: scale === 1 ? 6 : 0 }))
      .animation(scale === 1 ? Motion.ease(Motion.content, false, delay) : Motion.spring(false, delay));
    return TransitionEffect.asymmetric(enter, TransitionEffect.opacity(0).animation(Motion.ease(130, false)));
  }

  static row(index: number, first: boolean, reduced: boolean): TransitionEffect {
    if (reduced) return TransitionEffect.IDENTITY;
    if (first && index >= 0 && index < 6) return Motion.appear(false, index * 32);
    return TransitionEffect.asymmetric(TransitionEffect.IDENTITY,
      TransitionEffect.opacity(0).animation(Motion.ease(130, false)));
  }

  static indicatorWidth(width: number, count: number): number {
    return count > 0 ? Math.max(0, (width - 4 * (count - 1)) / count) : 0;
  }
}
