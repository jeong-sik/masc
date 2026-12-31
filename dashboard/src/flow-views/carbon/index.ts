/** 카본. Every flow is a spark, and what it brings goes round it. */
import regular from '../fonts/sans-500.woff2?url&no-inline'
import bold from '../fonts/sans-700.woff2?url&no-inline'
import { canvasDrawing, css } from '../kit/canvas'
import type { LookFont, LookStage } from '../look'
import { drawSky } from './orbit'
import { skyOf } from './plan'

export { css }
export const fonts: readonly LookFont[] = [
  { family: 'look-carbon-text', url: regular, weight: '500' },
  { family: 'look-carbon-text', url: bold, weight: '700' },
]
export const mount = (stage: LookStage) => canvasDrawing(stage, skyOf, drawSky, 1100)
