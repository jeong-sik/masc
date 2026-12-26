/** 유리빛: a gothic window whose panes are as tall as a flow is busy. Their light falls on the Keepers it reached. */

import type { LookFont } from '../look'
import css from './glass.css?inline'
import gotisch from '../fonts/gotisch.woff2?url&no-inline'
import grenze from '../../assets/fonts/grenze.woff2?url&no-inline'
import hahmlet from '../../assets/fonts/hahmlet.woff2?url&no-inline'

export { css }

export const fonts: readonly LookFont[] = [
  { family: 'look-glass-hahmlet', url: hahmlet, weight: '500 900' },
  { family: 'look-glass-gotisch', url: gotisch, weight: '100 900' },
  { family: 'look-glass-grenze', url: grenze, weight: '100 900' },
]

export { mount } from './mount'
