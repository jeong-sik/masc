/** btop: the monitor of a workspace, taken to its end. The day is a skyline of dots, and the Keepers a wall of gauges. */

import type { LookFont } from '../look'
import { FLOW_TINTS } from '../scene'
import css from './btop.css?inline'
import cardsCss from './cards.css?inline'
import { shade } from './colours'
import martian from '../../../../assets/fonts/martian.woff2?url&no-inline'
import sans400 from '../fonts/sans-400.woff2?url&no-inline'
import sans500 from '../fonts/sans-500.woff2?url&no-inline'
import sans600 from '../fonts/sans-600.woff2?url&no-inline'
import sans700 from '../fonts/sans-700.woff2?url&no-inline'

export { css }

const tinted = Array.from({ length: FLOW_TINTS }, (_, tint) =>
  `.lk-card[data-tint="${tint}"]{--a:${shade(tint, 0.97)};--b:${shade(tint, 0.62)};--c:${shade(tint, 0.84)};--deep:${shade(tint, 0.24)}}`)
export const cards = `${cardsCss}${tinted.join('')}`

export const fonts: readonly LookFont[] = [
  { family: 'look-btop-number', url: martian, weight: '100 800' },
  { family: 'look-btop-korean', url: sans400, weight: '100 400' },
  { family: 'look-btop-korean', url: sans500, weight: '500' },
  { family: 'look-btop-korean', url: sans600, weight: '600' },
  { family: 'look-btop-korean', url: sans700, weight: '700 900' },
]

export { mount } from './mount'
