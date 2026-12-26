import { FLOW_TINTS } from '../../../../flow-views/scene'
import { hueOf } from '../../../../flow-views/machine/tints'
import cardsCss from './machine.css?inline'

const plastics = Array.from({ length: FLOW_TINTS }, (_, tint) => {
  const { deep, main, top } = hueOf(tint)
  return `.lk-card[data-tint="${tint}"]{--print:${deep};--plastic:${main};--top:${top}}`
})
export const cards = plastics.join('') + cardsCss
