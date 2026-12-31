/** 클라우드. Strips of coloured paper on a white desk, as wide as what they carried. */
import regular from '../fonts/sans-500.woff2?url&no-inline'
import bold from '../fonts/sans-700.woff2?url&no-inline'
import { canvasDrawing, css } from '../kit/canvas'
import type { LookFont, LookStage } from '../look'
import { drawDesk } from './paper'
import { deskOf } from './plan'

export { css }
export const fonts: readonly LookFont[] = [
  { family: 'look-cloud-text', url: regular, weight: '500' },
  { family: 'look-cloud-text', url: bold, weight: '700' },
]
export const mount = (stage: LookStage) => canvasDrawing(stage, deskOf, drawDesk, 1100)
