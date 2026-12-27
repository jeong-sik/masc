/** 먹빛: a painting on handmade paper. Flows are mountains, what they bring is water, and the Keepers stand by the shore. */

import type { LookFont } from '../look'
import css from './ink.css?inline'
import dokdo from '../fonts/dokdo.woff2?url&no-inline'
import yeonsung from '../../assets/fonts/yeonsung.woff2?url&no-inline'
import brush from '../fonts/brush.woff2?url&no-inline'

export { css }

export const fonts: readonly LookFont[] = [
  { family: 'look-ink-brush', url: dokdo, weight: '100 900' },
  { family: 'look-ink-pen', url: yeonsung, weight: '100 900' },
  { family: 'look-ink-letter', url: brush, weight: '100 900' },
]

export { mount } from './mount'
