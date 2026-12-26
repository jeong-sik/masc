// Lines that a foundation sets closer than their letters are tall. Nobody can
// mend the lines of a specimen, so there they stand as far apart as the letters
// need, and the author hears of the lead: on a page it would do the same.
import type { Decided } from '../carry/decided.ts'
import { boundOf } from '../eyes/checks.ts'
import type { Seen } from '../eyes/look.ts'
import { say } from './colophon.ts'
import { styled } from './kit.ts'
import { stylesOf } from './styles.ts'

/** How far apart the lines of a style have to be, in em, by its class. */
export type Leads = ReadonlyMap<string, number>

/** Those whose letters lie on others in this drawing. */
export function crowdedIn({ facts: { blocks, lines, meetings }, worn: { looks } }: Pick<Seen, 'facts' | 'worn'>): Leads {
  const needs = new Map<string, number>()
  for (const { upper, lower, deep, part } of meetings) {
    const a = lines[upper], b = lines[lower]
    // Letters of one row that touch are set close, and no lead moves them apart.
    if (!a || !b || part <= boundOf('tight') || (a.block === b.block && a.row === b.row)) continue
    const places = [...new Set([a.block, b.block])], moved = places.flatMap(i => {
      const block = blocks[i], style = looks[block?.at ?? '']?.attributes['class']?.split(' ').find(one => one.startsWith('s-'))
      return block && block.lead !== null && style ? [{ style, lead: block.lead, size: block.size }] : []
    })
    // What a line is given goes above and below its letters in halves, so one whose neighbour stays as it is needs twice as much.
    for (const { style, lead, size } of moved) needs.set(style, Math.max(Math.ceil((lead + (places.length / moved.length) * (deep / size)) * 100) / 100, needs.get(style) ?? 0))
  }
  return needs
}

/** Goes before the styles of the sheet, and wins over them. */
export const leadRules = (leads: Leads): string[] => [...leads].map(([style, lead]) => `main .${style} { line-height: ${lead} }`)

export function sayCrowded(decided: Decided, leads: Leads): string[] {
  const { all, reading, loud, heading } = stylesOf(decided), most = new Map<string, number>()
  for (const [style, needs] of leads) {
    // The reason for a face stands in that face, and is a loud sentence otherwise.
    const { lead = 'text.lead' } = [...all, reading, loud, heading].find(s => styled(s) === style) ?? loud
    most.set(lead, Math.max(needs, most.get(lead) ?? 0))
  }
  return [...most].flatMap(([lead, needs]) => { const value = decided.values.get(lead)?.light; return value ? [`${lead} ${say(value)}: two lines lie on each other at it, so they stand ${needs} apart here`] : [] })
}
