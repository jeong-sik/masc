/** 자개. Each inlay represents a saved address. The light wakes with the pointer. */
import { canvasDrawing, css } from '../kit/canvas'
import face from '../../assets/fonts/hahmlet.woff2?url&no-inline'
import type { LookFont, LookStage } from '../look'
import { cabinet } from './cabinet'
import { inlayOf } from './plan'
import { blossoms } from './shell'

export { css }
export const fonts: readonly LookFont[] = [{ family: 'look-najeon-text', url: face, weight: '100 900' }]

export function mount(stage: LookStage) {
  const flowers = blossoms()
  return canvasDrawing(stage, inlayOf, (p, layout) => cabinet(p, layout, flowers), 1100)
}
