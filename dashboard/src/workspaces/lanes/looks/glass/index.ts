/** 유리빛: a gothic window whose panes are as tall as a flow is busy. Their light falls on the Keepers it reached. */

import type { LookFont } from '../look'
import css from './glass.css?inline'
import cards from './cards.css?inline'
import { FLOW_TINTS } from '../scene'
import { tintOf } from './tints'
import gotisch from '../fonts/gotisch.woff2?url&no-inline'
import grenze from '../../../../assets/fonts/grenze.woff2?url&no-inline'
import hahmlet from '../../../../assets/fonts/hahmlet.woff2?url&no-inline'

export { css }

/** Dark words on a flow's colour, and that colour on the dark card, are readable from this lightness on. */
const BRIGHT = 0.76
/** Light words on a pane of any colour are readable up to this lightness. */
const DEEP = 0.46

const dressed = Array.from({ length: FLOW_TINTS }, (_, tint) => {
  const { glass: [depth, ...hue], light: [l, c, h] } = tintOf(tint)
  return `.lk-card[data-tint="${tint}"]{--glass:${Math.min(DEEP, depth)} ${hue.join(' ')};--light:${l} ${c} ${h};--bright:${Math.max(BRIGHT, l)} ${c} ${h}}`
})
const cardsCss = `${cards}${dressed.join('')}`
export { cardsCss as cards }

export const fonts: readonly LookFont[] = [
  { family: 'look-glass-hahmlet', url: hahmlet, weight: '500 900' },
  { family: 'look-glass-gotisch', url: gotisch, weight: '100 900' },
  { family: 'look-glass-grenze', url: grenze, weight: '100 900' },
]

export { mount } from './mount'
