/** 촛불시티. The waterfront stays put while the scene lights its towers. */
import { canvasDrawing, css } from '../kit/canvas'
import face from '../fonts/gothic-800.woff2?url&no-inline'
import words from '../fonts/sans-600.woff2?url&no-inline'
import type { LookFont, LookStage } from '../look'
import { districtOf } from './plan'
import { town } from './town'

export { css }
export const fonts: readonly LookFont[] = [
  { family: 'look-city-sign', url: face, weight: '800' },
  { family: 'look-city-words', url: words, weight: '600' },
]
export function mount(stage: LookStage) {
  return canvasDrawing(stage, districtOf, town(stage), 1200)
}
