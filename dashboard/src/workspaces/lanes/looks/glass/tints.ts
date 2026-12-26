/** The sixteen glasses of the window, and what each makes of the light that goes through it. */

import type { Oklch } from '../kit/colour'
import { FLOW_TINTS } from '../scene'

export interface Tint {
  /** The large piece of the pane, behind its words. */
  readonly glass: Oklch
  /** The light on the stone. */
  readonly light: Oklch
}

const tint = (hue: number, light: number, chroma: number, glass: number, glassChroma: number): Tint =>
  ({ glass: [glass, glassChroma, hue], light: [light, chroma, hue] })

/** Every two of them differ clearly, as glass and as light. */
const TINTS: readonly Tint[] = [
  tint(70, 0.76, 0.19, 0.5, 0.19),
  tint(270, 0.55, 0.16, 0.39, 0.19),
  tint(256, 0.51, 0.35, 0.45, 0.33),
  tint(353, 0.66, 0.28, 0.52, 0.27),
  tint(142, 0.89, 0.26, 0.37, 0.2),
  tint(92, 0.93, 0.07, 0.36, 0.12),
  tint(43, 0.76, 0.31, 0.55, 0.29),
  tint(109, 0.93, 0.26, 0.54, 0.2),
  tint(178, 0.89, 0.18, 0.55, 0.16),
  tint(8, 0.5, 0.18, 0.36, 0.15),
  tint(156, 0.59, 0.25, 0.55, 0.29),
  tint(304, 0.55, 0.26, 0.54, 0.29),
  tint(322, 0.74, 0.24, 0.42, 0.17),
  tint(237, 0.87, 0.08, 0.55, 0.19),
  tint(-10, 0.77, 0.1, 0.55, 0.1),
  tint(213, 0.65, 0.11, 0.41, 0.11),
]

export function tintOf(flowTint: number): Tint {
  const found = TINTS[flowTint]
  if (found === undefined) throw new RangeError(`tint ${flowTint} of ${FLOW_TINTS}`)
  return found
}
