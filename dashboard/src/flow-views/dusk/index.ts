/** 잔광. A fixed light for each person, with details only at focus. */
import medium from '../fonts/sans-500.woff2?url&no-inline'
import normal from '../fonts/sans-400.woff2?url&no-inline'
import { ambient, mark, type Atmosphere } from '../kit/ambient'
import { evening } from '../kit/ambient-colours'
import { font, label, rect } from '../kit/canvas-words'
import type { LookFont, LookStage } from '../look'
import { glow, horizon } from './horizon'

export { css, followsClock } from '../kit/ambient'
export const fonts: readonly LookFont[] = [
  { family: 'look-dusk-text', url: normal, weight: '400' },
  { family: 'look-dusk-text', url: medium, weight: '500' },
]

export const spacing = { column: 166, row: 88 }
const style: Atmosphere = {
  ...evening,
  soft: '#a9b6ce',
  running: '#ffd8a4',
  text: font('look-dusk-text, sans-serif', 400),
  headline: font('look-dusk-text, sans-serif', 500),
  spacing,
  landscape: horizon,
  person(c, { keeper, x, y, width, height }, palette, detail) {
    const { ink, accent, soft, text, running } = palette
    const mid = x + width / 2, light = y + (height - spacing.row) / 2 + 22
    if (keeper.activity === 'turning') {
      glow(c, mid, light, 39, 28, running + '26')
      glow(c, mid, light, 17, 17, running + '6b')
    }
    mark(c, keeper, mid, light, palette, 5.5)
    label(c, keeper.name, rect(x + 4, light + 15, width - 8, 23), text, 16, detail ? accent : ink, 'center', 'name')
    if (detail) label(c, detail, rect(x + 4, light + 40, width - 8, 18), text, 13, soft, 'center')
  },
}

export function mount(stage: LookStage) {
  return ambient(stage, style)
}
