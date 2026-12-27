// Lines that a foundation sets closer than their letters are tall. Nobody can
// mend the lines of a specimen, so there they stand as far apart as the letters
// need, and the author hears of the lead: on a page it would do the same.
import type { Decided } from '../carry/decided.ts'
import { boundOf, type Check } from '../eyes/checks.ts'
import type { Seen } from '../eyes/look.ts'
import { toNumber } from '../share.ts'
import { say } from './colophon.ts'
import { styled } from './kit.ts'
import { stylesOf } from './styles.ts'

/** What the letters of a style need, in em. */
export interface Needs {
  /** From one line to the next. 0 where the lead that is decided does. */
  readonly lead: number
  /** Between the words and others above or below them. */
  readonly above: number
  readonly below: number
}
/** By the class of the style. */
export type Leads = ReadonlyMap<string, Needs>

/** What is told of lines that lie on each other. Where one hides much of another, that alone is. */
const TOLD: ReadonlySet<Check> = new Set<Check>(['tight', 'overlap', 'covered', 'covered.word'])
/** Letters that only just miss each other still look as if they touched. */
const AIR = 0.07

const most = (a: Needs, b: Partial<Needs> = {}): Needs => ({ lead: Math.max(a.lead, b.lead ?? 0), above: Math.max(a.above, b.above ?? 0), below: Math.max(a.below, b.below ?? 0) })
const NONE: Needs = { lead: 0, above: 0, below: 0 }
const hundredths = (n: number) => Math.ceil(n * 100) / 100

/** What clears the lines of this drawing of which that is told, together with what was `given` before it. None where nothing lies on anything. */
export function crowdedIn({ facts: { blocks, lines, meetings }, worn: { looks }, measured }: Pick<Seen, 'facts' | 'worn' | 'measured'>, given: Leads): Leads | undefined {
  const told = new Set(measured.flatMap(({ check, value, like }) => (TOLD.has(check) && toNumber(value) > boundOf(check) ? like ?? [] : [])))
  const wearing = (place: number) => {
    const block = blocks[place], style = looks[block?.at ?? '']?.attributes['class']?.split(' ').find(one => one.startsWith('s-'))
    return block && block.lead !== null && style ? { style, lead: block.lead, size: block.size } : undefined
  }
  // Letters of one row that touch are set close, and no lead moves them apart.
  const met = meetings.flatMap(({ upper, lower, deep }) => { const a = lines[upper], b = lines[lower]; return a && b && (a.block !== b.block || a.row !== b.row) && [a, b].some(line => told.has(line.at)) ? [{ a, b, deep }] : [] })
  const leads = new Map(given), give = (style: string, needs: Partial<Needs>) => { leads.set(style, most(leads.get(style) ?? NONE, needs)) }
  for (const { a, b, deep } of met) {
    const own = a.block === b.block ? wearing(a.block) : undefined
    if (own) give(own.style, { lead: hundredths(own.lead + deep / own.size + AIR) })
  }
  // A larger lead goes above and below each line in halves, so it parts the words from others too.
  for (const { a, b, deep } of met) {
    if (a.block === b.block) continue
    const [over, under] = [wearing(a.block), wearing(b.block)], one = over ?? under
    const parted = [over, under].reduce((sum, w) => sum + (w ? (Math.max(leads.get(w.style)?.lead ?? 0, w.lead) - w.lead) * w.size / 2 : 0), 0)
    if (!one || deep <= parted) continue
    const { above, below } = given.get(one.style) ?? NONE, more = (deep - parted) / one.size + AIR
    give(one.style, over ? { below: hundredths(below + more) } : { above: hundredths(above + more) })
  }
  return met.length ? leads : undefined
}

/** Goes before the styles of the sheet, and wins over them. */
export const leadRules = (leads: Leads): string[] => [...leads].map(([style, { lead, above, below }]) => `main .${style} { ${lead ? `line-height: ${lead}; ` : ''}padding-block: ${above}em ${below}em }`)

export function sayCrowded(decided: Decided, leads: Leads): string[] {
  const { all, reading, loud, heading } = stylesOf(decided), known = new Map<string, Needs>()
  for (const [style, needs] of leads) {
    // The reason for a face stands in that face, and is a loud sentence otherwise.
    const { lead = 'text.lead' } = [...all, reading, loud, heading].find(s => styled(s) === style) ?? loud
    known.set(lead, most(needs, known.get(lead)))
  }
  return [...known].flatMap(([name, { lead, above, below }]) => {
    const value = decided.values.get(name)?.light
    const so = lead ? `two lines lie on each other at it, so they stand ${lead} apart here` : `letters lie on the next words at it, so these stand ${Math.max(above, below)}em farther off here`
    return value ? [`${name} ${say(value)}: ${so}`] : []
  })
}
