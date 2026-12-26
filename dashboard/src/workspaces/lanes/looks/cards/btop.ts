import { FLOW_TINTS } from '../../../../flow-views/scene'
import { shade } from '../../../../flow-views/btop/colours'
import cardsCss from './btop.css?inline'

const tinted = Array.from({ length: FLOW_TINTS }, (_, tint) =>
  `.lk-card[data-tint="${tint}"]{--a:${shade(tint, 0.97)};--b:${shade(tint, 0.62)};--c:${shade(tint, 0.84)};--deep:${shade(tint, 0.24)}}`)
export const cards = `${cardsCss}${tinted.join('')}`
