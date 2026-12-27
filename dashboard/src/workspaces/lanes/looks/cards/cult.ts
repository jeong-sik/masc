import { FLOW_TINTS } from '../../../../flow-views/scene'
import { INK, mix, waxOf } from '../../../../flow-views/kit/candles/tints'
import cardsCss from './cult.css?inline'

const waxes = Array.from({ length: FLOW_TINTS }, (_, tint) => {
  const { light, main, deep } = waxOf(tint)
  return `.lk-card[data-tint="${tint}"]{--light:${light};--wax:${main};--deep:${deep};--lk-accent:${mix(deep, INK, 0.45)}}`
})
export const cards = cardsCss + waxes.join('')
