/** 촛불일보. A headline is a real question, and each column of ink is one reported half hour. */
import { canvasDrawing, css } from '../kit/canvas'
import type { LookFont, LookStage } from '../look'
import headline from '../fonts/hahmlet.woff2?url&no-inline'
import columns from '../fonts/barlow-narrow-600.woff2?url&no-inline'
import sans from '../fonts/sans-700.woff2?url&no-inline'
import { pageOf } from './plan'
import { print } from './print'
import { press } from './ink'

export { css }
export const fonts: readonly LookFont[] = [
  { family: 'look-news-display', url: headline, weight: '100 900' },
  { family: 'look-news-column', url: columns, weight: '600' },
  { family: 'look-news-text', url: sans, weight: '700' },
]
export const cards = `.lk-card,.lk-words { border: 2px solid currentColor; border-radius: 1px; box-shadow: 5px 5px 0 #221924; }
.lk-card h2 { font-family: look-news-display, serif; }`

export function mount(stage: LookStage) {
  const inks = press(stage)
  return canvasDrawing(stage, pageOf, (frame, page) => print(frame, page, inks))
}
