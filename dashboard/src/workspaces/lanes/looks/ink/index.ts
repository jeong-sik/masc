/** 먹빛: a painting on handmade paper. Flows are mountains, what they bring is water, and the Keepers stand by the shore. */

import type { LookFont } from '../look'
import { FLOW_TINTS } from '../scene'
import cards from './cards.css?inline'
import css from './ink.css?inline'
import { hexOf, textColour } from './inks'
import dokdo from '../fonts/dokdo.woff2?url&no-inline'
import yeonsung from '../../../../assets/fonts/yeonsung.woff2?url&no-inline'
import brush from '../fonts/brush.woff2?url&no-inline'

export { css }

const dressed = Array.from({ length: FLOW_TINTS }, (_, tint) => `.lk-card[data-tint="${tint}"]{--pigment:${hexOf(tint)};--lk-accent:${textColour(tint)}}`)
const cardsCss = `${cards}${dressed.join('')}`
export { cardsCss as cards }

export const fonts: readonly LookFont[] = [
  { family: 'look-ink-brush', url: dokdo, weight: '100 900' },
  { family: 'look-ink-pen', url: yeonsung, weight: '100 900' },
  { family: 'look-ink-letter', url: brush, weight: '100 900' },
]

export { mount } from './mount'
