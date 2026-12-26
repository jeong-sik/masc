/** A station map of real receipt addresses. Nothing moves until the scene reports a delivery. */
import { canvasDrawing, css } from '../kit/canvas'
import bold from '../fonts/gothic-800.woff2?url&no-inline'
import mid from '../../assets/fonts/gothic-700.woff2?url&no-inline'
import digits from '../../assets/fonts/barlow-700.woff2?url&no-inline'
import type { LookFont, LookStage } from '../look'
import { drawMap } from './map'
import { mapOf } from './plan'

export { css }
export const fonts: readonly LookFont[] = [
  { family: 'look-metro-name', url: bold, weight: '800' },
  { family: 'look-metro-name', url: mid, weight: '700' },
  { family: 'look-metro-number', url: digits, weight: '700' },
]
export const mount = (stage: LookStage) => canvasDrawing(stage, mapOf, drawMap, 920)
