/** Midnight Lodge. The artwork is decorative. Only the host reports a failure. */
import title from '../../assets/fonts/hahmlet.woff2?url&no-inline'
import posterUrl from '../../assets/illustrations/lodge.svg?url&no-inline'
import body from '../fonts/sans-400.woff2?url&no-inline'
import { canvasDrawing } from '../kit/canvas'
import type { LookFont, LookStage } from '../look'
import { programme } from './plan'
import { show } from './stage'

export { css } from '../kit/canvas'
export const followsClock = false
export const fonts: readonly LookFont[] = [
  { family: 'look-lodge-title', url: title, weight: '100 900' },
  { family: 'look-lodge-body', url: body, weight: '400' },
]

export function mount(stage: LookStage) {
  const poster = new Image()
  poster.addEventListener('load', stage.wake, { once: true, signal: stage.signal })
  poster.src = posterUrl
  return canvasDrawing(stage, programme, (p, layout) => show(p, layout, poster))
}
