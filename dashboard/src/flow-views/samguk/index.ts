/** 촛불지. A pixel map in the workspace's own palette. */
import { canvasDrawing, css } from '../kit/canvas'
import text from '../fonts/sans-700.woff2?url&no-inline'
import bold from '../fonts/gothic-800.woff2?url&no-inline'
import type { LookFont, LookStage } from '../look'
import { atlasOf } from './plan'
import { show } from './show'

export { css }
export const fonts: readonly LookFont[] = [
  { family: 'look-samguk-type', url: text, weight: '700' },
  { family: 'look-samguk-bold', url: bold, weight: '800' },
]
export function mount(stage: LookStage) {
  return canvasDrawing(stage, atlasOf, show(), 1340)
}
