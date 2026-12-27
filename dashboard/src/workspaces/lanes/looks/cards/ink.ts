import { FLOW_TINTS } from '../../../../flow-views/scene'
import { hexOf, textColour } from '../../../../flow-views/ink/inks'
import cardsCss from './ink.css?inline'

const dressed = Array.from({ length: FLOW_TINTS }, (_, tint) => `.lk-card[data-tint="${tint}"]{--pigment:${hexOf(tint)};--lk-accent:${textColour(tint)}}`)
export const cards = cardsCss + dressed.join('')
