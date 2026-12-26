/** 여백. Ink on warm paper. The landscape is still and carries no status. */
import headline from '../../assets/fonts/hahmlet.woff2?url&no-inline'
import sans from '../fonts/sans-400.woff2?url&no-inline'
import { ambient, mark, type Atmosphere } from '../kit/ambient'
import { paper } from '../kit/ambient-colours'
import { font, label, rect } from '../kit/canvas-words'
import type { LookFont, LookStage } from '../look'
import { hills } from './hills'

export { css, followsClock } from '../kit/ambient'
export const fonts: readonly LookFont[] = [
  { family: 'look-quiet-ink', url: headline, weight: '100 900' },
  { family: 'look-quiet-text', url: sans, weight: '400' },
]

export const spacing = { column: 192, row: 60 }
const style: Atmosphere = {
  ...paper,
  soft: '#586a60',
  running: '#286857',
  text: font('look-quiet-text, sans-serif', 400),
  headline: font('look-quiet-ink, serif', 510),
  spacing,
  landscape: hills,
  person(c, { keeper, x, y, width, height }, palette, detail) {
    const { ink, accent, text, soft } = palette
    const mid = y + height / 2 - 8
    mark(c, keeper, x + 6, mid, palette, 5)
    label(c, keeper.name, rect(x + 24, mid - 14, width - 38, 28),
      text, 17, detail ? accent : ink, 'left', 'name')
    if (detail) label(c, detail, rect(x + 24, mid + 13, width - 38, 19), text, 13, soft)
  },
}

export function mount(stage: LookStage) {
  return ambient(stage, style)
}
