// Lines that a foundation sets closer than their letters are tall. Nobody can
// mend the lines of a specimen, so there they stand as far apart as the letters
// need, and the author hears of the lead: on a page it would do the same.
import type { Decided } from '../carry/decided.ts'
import { boundOf, type Check, type Measured } from '../eyes/checks.ts'
import type { Meeting } from '../eyes/meetings.ts'
import type { Block, Line } from '../eyes/words.ts'
import type { Look } from '../eyes/worn.ts'
import { toNumber } from '../share.ts'
import { say } from './colophon.ts'
import { styled } from './kit.ts'
import { stylesOf } from './styles.ts'

/** What the letters of a style need, in em. */
export interface Needs {
  /** From one line to the next. 0 where the lead that is decided does. */
  readonly lead: number
  /** Above and below the words, where their letters reach out of the box of the line. */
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

/** What it reads of a drawing. */
interface Drawn {
  readonly facts: {
    readonly blocks: readonly Pick<Block, 'at' | 'size' | 'lead'>[]
    readonly lines: readonly Pick<Line, 'at' | 'block' | 'row' | 'y' | 'h' | 'ink' | 'area'>[]
    readonly meetings: readonly Pick<Meeting, 'upper' | 'lower'>[]
  }
  readonly worn: { readonly looks: Readonly<Record<string, Pick<Look, 'attributes'>>> }
  readonly measured: readonly Pick<Measured, 'check' | 'value' | 'like'>[]
}

/** The name of the lead that the words of a style are set in. */
function leadIn(decided: Decided): (style: string) => string {
  const { all, reading, loud, heading } = stylesOf(decided)
  // The reason for a face stands in that face, and is a loud sentence otherwise.
  return style => ([...all, reading, loud, heading].find(s => styled(s) === style) ?? loud).lead ?? 'text.lead'
}

/** The room for the lines of this drawing of which it is told that they lie on each other, together with what was `given` before it. None where no more is needed. */
export function crowdedIn({ facts: { blocks, lines, meetings }, worn: { looks }, measured }: Drawn, given: Leads, decided: Decided): Leads | undefined {
  const told = new Set(measured.flatMap(({ check, value, like }) => (TOLD.has(check) && toNumber(value) > boundOf(check) ? like ?? [] : []))), nameOf = leadIn(decided)
  const wearing = (place: number) => {
    const block = blocks[place], style = looks[block?.at ?? '']?.attributes['class']?.split(' ').find(one => one.startsWith('s-'))
    return block && block.lead !== null && style ? { style, name: nameOf(style), lead: block.lead, size: block.size } : undefined
  }
  // Letters of one row that touch are set close, and no lead moves them apart.
  const small = new Set(meetings.flatMap(({ upper, lower }) => {
    const a = lines[upper], b = lines[lower]
    return a && b && (a.block !== b.block || a.row !== b.row) && (told.has(a.at) || told.has(b.at)) ? [wearing(a.block)?.name, wearing(b.block)?.name] : []
  }))
  // Which letter comes to stand above which is chance, and a stroke that only touches another is not told, although the two can read as another letter.
  // So each text in such a lead gets what its tallest and its deepest letters take, from the middle of their line.
  const reach = new Map<string, { readonly lead: number; readonly above: number; readonly below: number }>()
  for (const { block, y, h, ink, area } of lines) {
    const own = wearing(block), middle = y + h / 2
    // Of letters that cannot be set again only the box of their line is known.
    if (!own || !small.has(own.name) || !area) continue
    const { above, below } = reach.get(own.style) ?? NONE
    reach.set(own.style, { lead: own.lead, above: Math.max(above, (middle - ink.y) / own.size), below: Math.max(below, (ink.y + ink.h - middle) / own.size) })
  }
  const more = [...reach].flatMap(([style, { lead, above, below }]) => {
    const needs = hundredths(above + below + AIR), half = Math.max(lead, needs) / 2, had = given.get(style) ?? NONE
    const past = (letters: number) => (letters > half ? hundredths(letters - half + AIR / 2) : 0)
    const now = most(had, { lead: needs > lead ? needs : 0, above: past(above), below: past(below) })
    return now.lead > had.lead || now.above > had.above || now.below > had.below ? [[style, now] as const] : []
  })
  return more.length ? new Map([...given, ...more]) : undefined
}

/** Goes before the styles of the sheet, and wins over them. */
export const leadRules = (leads: Leads): string[] => [...leads].map(([style, { lead, above, below }]) => `main .${style} { ${lead ? `line-height: ${lead}; ` : ''}padding-block: ${above}em ${below}em }`)

export function sayCrowded(decided: Decided, leads: Leads): string[] {
  const nameOf = leadIn(decided), known = new Map<string, Needs>()
  for (const [style, needs] of leads) known.set(nameOf(style), most(needs, known.get(nameOf(style))))
  return [...known].flatMap(([name, { lead, above, below }]) => {
    const value = decided.values.get(name)?.light
    const so = lead ? `two lines lie on each other at it, so they stand ${lead} apart here` : `letters lie on the next words at it, so these stand ${Math.max(above, below)}em farther off here`
    return value ? [`${name} ${say(value)}: ${so}`] : []
  })
}
