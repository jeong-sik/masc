/** 촛불 기계: an instrument on a pink desk. Flows are the modules of its rack, Keepers the keys of its board, and what was delivered runs through the cables between them. */

import type { LookFont } from '../look'
import { FLOW_TINTS } from '../scene'
import cardsCss from './cards.css?inline'
import css from './machine.css?inline'
import { hueOf } from './tints'
import barlow600 from '../fonts/barlow-600.woff2?url&no-inline'
import barlow700 from '../../../../assets/fonts/barlow-700.woff2?url&no-inline'
import barlowNarrow600 from '../fonts/barlow-narrow-600.woff2?url&no-inline'
import gothic500 from '../fonts/gothic-500.woff2?url&no-inline'
import gothic700 from '../../../../assets/fonts/gothic-700.woff2?url&no-inline'
import gothic800 from '../fonts/gothic-800.woff2?url&no-inline'
import sans600 from '../fonts/sans-600.woff2?url&no-inline'

export { css }

const plastics = Array.from({ length: FLOW_TINTS }, (_, tint) => {
  const { deep, main, top } = hueOf(tint)
  return `.lk-card[data-tint="${tint}"]{--print:${deep};--plastic:${main};--top:${top}}`
})
export const cards = plastics.join('') + cardsCss

export const fonts: readonly LookFont[] = [
  { family: 'look-machine-figures', url: barlow600, weight: '100 600' },
  { family: 'look-machine-figures', url: barlow700, weight: '700 900' },
  { family: 'look-machine-narrow', url: barlowNarrow600, weight: '100 900' },
  { family: 'look-machine-korean', url: gothic500, weight: '100 500' },
  { family: 'look-machine-korean', url: gothic700, weight: '600 700' },
  { family: 'look-machine-korean', url: gothic800, weight: '800 900' },
  { family: 'look-machine-dots', url: sans600, weight: '100 900' },
]
export { mount } from './mount'
