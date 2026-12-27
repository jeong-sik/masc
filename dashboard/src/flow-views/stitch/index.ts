/** 조각보. Bobbins correspond to flows and a needle to each actual receiving address. */
import { canvasDrawing, css } from '../kit/canvas'
import face from '../../assets/fonts/gothic-700.woff2?url&no-inline'
import weight from '../../assets/fonts/bagel.woff2?url&no-inline'
import type { LookFont, LookStage } from '../look'
import { swatches } from './materials'
import { quiltOf } from './plan'
import { sew } from './sew'

export { css }
export const fonts: readonly LookFont[] = [
  { family: 'look-stitch-print', url: face, weight: '700' },
  { family: 'look-stitch-felt', url: weight, weight: '700' },
]
export function mount(stage: LookStage) {
  const cloth = swatches()
  return canvasDrawing(stage, quiltOf, (frame, layout) => sew(frame, layout, cloth), 850)
}
