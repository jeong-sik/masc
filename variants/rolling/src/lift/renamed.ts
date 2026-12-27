// A page whose values have names, as far as that can be told without drawing
// it: which decisions its author made, the foundation that holds them, and the
// sheet that says their names.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { turnsIn } from '../between.ts'
import { schemeOf, toCss } from '../css.ts'
import type { Seen } from '../eyes/look.ts'
import { ground } from '../ground.ts'
import { declarations } from '../syntax.ts'
import { attributeOf, isElement, nodesOf, pageOf } from '../tree.ts'
import type { Choice, Stays } from './choices.ts'
import { type Decision, decisionsOf } from './decisions.ts'
import { draft, type Drafted, type Line } from './draft.ts'
import type { Sheets } from './drawn.ts'
import { heldBy } from './kept.ts'
import { linesOf } from './lines.ts'
import { isOurs, type Statement } from './places.ts'
import { everyOne, type Readings } from './readings.ts'
import { rewrite, type Rewritten } from './rewrite.ts'
import { rolesOf } from './roles.ts'
import { screenText } from './widths.ts'

/** A page as it was drawn at first, with the choices that were found in it. */
export interface Original {
  readonly name: string
  readonly about: string | undefined
  readonly sheets: Sheets
  readonly readings: Readings
  readonly seen: readonly Seen[]
  /** What the page says of the light and the dark to its fields and scroll bars. */
  readonly scheme: string
  readonly made: readonly Choice[]
}
export interface Renamed extends Rewritten, Pick<Drafted, 'read' | 'values' | 'plainly'> {
  readonly decisions: readonly Decision[]
  readonly lines: readonly Line[]
  /** What the engine lays under the sheet. */
  readonly css: string
  readonly stay: readonly Stays[]
}

const WHOLE = /^(?::root|html|body|:host)$/i
/** Whether a declaration is for the whole page, and for nothing else. */
export const isWhole = (one: Statement): boolean => {
  const { region, declaration: { selectors: [selector, inner] } } = one
  return isOurs(one) || (region.kind === 'sheet' && selector !== undefined && inner === undefined && selector.split(',').every(part => WHOLE.test(part.trim())))
}
const WIDTHS = /^@media (?:(?:only )?screen and )?\([^()]*\bwidth\b[^()]*\)(?: and \([^()]*\bwidth\b[^()]*\))*$/i
/** Rules that only say on which screen or in which layer something holds. */
const ofScreen = (rule: string) => WIDTHS.test(rule) || /^@layer\b/i.test(rule) || /^@media (?:(?:only )?screen and )?\(prefers-color-scheme: ?(?:dark|light)\)$/i.test(rule)

const BEYOND = 'they are for screens narrower or wider than those that the page was read on'
/** The declarations of these custom properties that the foundation takes the place of. One that is for another screen than those that were read stays, and holds there. */
function givingWay(said: readonly Statement[], named: ReadonlySet<string>, readings: Readings): { readonly gone: readonly Statement[]; readonly beyond: readonly Statement[] } {
  const { narrow, wide } = readings, mine = said.filter(s => named.has(s.declaration.property) && isWhole(s)), holds = (s: Statement) => everyOne(readings).some(r => heldBy(said, r, s.declaration.property) === s)
  const beyond = mine.filter(s => { const turns = turnsIn(s.declaration.within); return !holds(s) && turns.length > 0 && turns.every(turn => turn < narrow.width || turn >= wide.width) })
  return { beyond, gone: mine.filter(s => holds(s) || (!beyond.includes(s) && s.declaration.within.every(ofScreen))) }
}

/** `kept` are choices that stay in the sheet as they are, each with the reason. Those that no line can say are added. Undefined where nothing is left. */
export function renamed({ name, about, sheets, readings, seen, scheme, made }: Original, kept: Map<Choice, string>): Renamed | undefined {
  const { source, said, own } = sheets
  for (;;) {
    const mine = made.filter(c => !kept.has(c)), carried = new Set(mine.flatMap(c => c.own ?? []))
    const { decisions, stay } = decisionsOf(mine, rolesOf(mine, readings.wide, seen), [...own].filter(p => !carried.has(p)), sheets.screen)
    if (!decisions.length) return undefined
    const lines = linesOf(decisions, readings, said), { read, values, plainly, refused } = draft({ name, about, screen: screenText(sheets.screen) }, lines)
    for (const [line, why] of refused) for (const c of decisions.find(d => d.name === line.name)?.choices ?? []) kept.set(c, why)
    if (refused.size) continue

    const { gone, beyond } = givingWay(said, new Set(decisions.flatMap(d => d.choices.flatMap(c => c.own ?? []))), readings)
    const { sheet, stops, notes } = rewrite(sheets, { decisions, lines: new Map(read.definitions.map(d => [d.name, d])), gone: new Set(gone.map(s => s.declaration)), spared: new Set([...kept.keys()].flatMap(c => c.places)), wide: readings.wide })
    const below = ground(values), plain = scheme === 'normal' && (schemeOf(values) !== 'light' || nodesOf(pageOf(source)).some(n => isElement(n) && n.tagName === 'meta' && attributeOf(n, 'name')?.toLowerCase() === 'color-scheme'))
    return { decisions, lines, read, values, plainly, stay: [...stay, ...beyond.map(({ declaration: { property, within } }) => ({ what: `${property} ${within.join(' ')}`, sort: undefined, why: BEYOND }))], stops, notes, sheet: begun(sheet, plain ? `${without(below)}\n:root { color-scheme: normal }` : without(below)), css: toCss(read, values) + below }
  }
}

/**
 * What takes these rules back, so that the look of the browser alone lies under
 * the styles of a page again. Each is as strong as the one that it takes back
 * and no stronger: in what `<use>` copies, Chromium takes all layers for one.
 */
function without(css: string): string {
  const rules = Map.groupBy(declarations(css, 'sheet'), d => d.selectors.join(' '))
  return `@layer ground {\n${[...rules].map(([selector, all]) => `  ${selector} { ${all.map(d => `${d.property}: revert-layer`).join('; ')} }`).join('\n')}\n}`
}
/** A page with these styles before all others in its head. */
function begun(source: string, styles: string): string {
  const page = pageOf(source), root = page.childNodes.find(isElement), head = root?.childNodes.find((n): n is Tree.Element => isElement(n) && n.tagName === 'head')
  const type = page.childNodes.find(n => n.nodeName === '#documentType')
  const at = head?.sourceCodeLocation?.startTag?.endOffset ?? root?.sourceCodeLocation?.startTag?.endOffset ?? type?.sourceCodeLocation?.endOffset ?? 0
  return `${source.slice(0, at)}\n<style>\n/* This page was made without the ground that a foundation lays under a sheet. */\n${styles}\n</style>${source.slice(at)}`
}
