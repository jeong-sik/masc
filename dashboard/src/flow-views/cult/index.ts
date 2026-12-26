/** 촛불 교단: flows are horned moons that bleed wax onto the candles they reach, and waiting work is a red cloth. */

import type { LookFont } from '../look'
import { FLOW_TINTS } from '../scene'
import cardsCss from './cards.css?inline'
import css from './cult.css?inline'
import { INK, mix, waxOf } from '../kit/candles/tints'
import rocker from '../fonts/rocker.woff2?url&no-inline'
import germ from '../../assets/fonts/germ.woff2?url&no-inline'
import bagel from '../../assets/fonts/bagel.woff2?url&no-inline'
import sans600 from '../fonts/sans-600.woff2?url&no-inline'
import sans700 from '../fonts/sans-700.woff2?url&no-inline'

export { css }

const waxes = Array.from({ length: FLOW_TINTS }, (_, tint) => {
  const { light, main, deep } = waxOf(tint)
  return `.lk-card[data-tint="${tint}"]{--light:${light};--wax:${main};--deep:${deep};--lk-accent:${mix(deep, INK, 0.45)}}`
})
export const cards = cardsCss + waxes.join('')

export const fonts: readonly LookFont[] = [
  { family: 'look-cult-number', url: rocker, weight: '100 900' },
  { family: 'look-cult-name', url: germ, weight: '100 900' },
  { family: 'look-cult-korean', url: bagel, weight: '100 900' },
  { family: 'look-cult-small', url: sans600, weight: '100 600' },
  { family: 'look-cult-small', url: sans700, weight: '700 900' },
]

export { mount } from './mount'
