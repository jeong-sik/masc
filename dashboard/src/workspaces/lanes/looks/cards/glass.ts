import { FLOW_TINTS } from '../../../../flow-views/scene'
import { tintOf } from '../../../../flow-views/glass/tints'
import cardsCss from './glass.css?inline'

/** Dark words on a flow's colour, and that colour on the dark card, are readable from this lightness on. */
const BRIGHT = 0.76
/** Light words on a pane of any colour are readable up to this lightness. */
const DEEP = 0.46

const dressed = Array.from({ length: FLOW_TINTS }, (_, tint) => {
  const { glass: [depth, ...hue], light: [l, c, h] } = tintOf(tint)
  return `.lk-card[data-tint="${tint}"]{--glass:${Math.min(DEEP, depth)} ${hue.join(' ')};--light:${l} ${c} ${h};--bright:${Math.max(BRIGHT, l)} ${c} ${h}}`
})
export const cards = cardsCss + dressed.join('')
