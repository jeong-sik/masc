// Our own DESIGN.md read back. It says each line of its foundation in a
// sentence that is always built alike, with all that its author wrote. So this
// makes lines of them again, and hands those to what reads any foundation.
import { hasDark, valueOf } from '../carry/decided.ts'
import { bare, HEADINGS, OPENING, told as comesTo } from '../carry/guide.ts'
import { cssName } from '../css.ts'
import { cut } from '../difference/say.ts'
import { namesIn, readValue, refuse } from '../expression.ts'
import { type Definition, needs, readFoundation, SCREEN } from '../foundation.ts'
import { orderOf } from '../order.ts'
import { settle, USUAL_SCREEN } from '../values.ts'
import type { Lifted } from './account.ts'
import { FACET } from './lines.ts'
import { sharedAs } from './shared.ts'
import { tellAll } from './told.ts'
import { tried } from './value.ts'

const CODE = '`([^`]+)`', WHICH = `(?:, which is ${CODE})?`, END = '(?:\\.|, because (.+))$'
/** Its name, how it is made and what that comes to, the same for the dark or what it comes to there by itself, and why. */
const LINE = new RegExp(`^- ${CODE} is ${CODE}${WHICH}(?:, and in the dark ${CODE}${WHICH}|, and ${CODE} in the dark)?${END}`)
const PROMISE = new RegExp(`^- ${CODE}${END}`)
const ABOUT = /^Version \S+, for whoever builds with it next\.(?: (.+))?$/, SCREENS = /16px on a screen ([\d.]+)px wide, 18px on one ([\d.]+)px wide|All of it is for one width, ([\d.]+)px/
const READING = 'How to read what was decided', PROMISES = 'Promises'
/** What these two say in every such file. */
const isUsual = (row: string) => row.startsWith(OPENING) || row.endsWith('A change that breaks one undoes a decision.')

/** Markdown has a backslash before each sign that is only a letter there. */
const wordsOf = (markdown: string) => markdown.replace(/\\([^])/g, '$1')
/** The sentence ends with a full stop, and the reason in it has none. */
const why = (reason: string | undefined) => (reason === undefined ? '' : ` because ${wordsOf(reason).replace(/(?<!\.)\.$/, '')}`)
const namesOf = (text: string | undefined) => (text === undefined ? [] : namesIn(tried(() => readValue(text)).is))

interface Sentence {
  readonly property: string
  readonly made: string
  readonly dark: string | undefined
  readonly because: string
  /** What the file says that it comes to, in the light and in the dark. */
  readonly comes: readonly [light: string, dark: string | undefined]
}
function sentenceOf(row: string): Sentence | undefined {
  const [is, property = '', made = '', comes = made, dark, night = dark, follows, reason] = LINE.exec(row) ?? []
  // What is made of no other name follows none.
  return is === undefined ? undefined : { property, made, dark: dark ?? (namesOf(made).length ? undefined : follows), because: why(reason), comes: [comes, night ?? follows] }
}

const SHORT = 80
/** Each row of the file as a line of a foundation, or a sentence that will be one when all names are known. */
function linesOf(rows: readonly string[]) {
  const odd: string[] = [], sections: string[] = []
  let heading = '', about: string | undefined
  const lines = rows.map((row): string | Sentence => {
    const [, title] = /^## (.+)$/.exec(row) ?? []
    heading = title ?? heading
    const facet = HEADINGS.find(([name]) => name === heading)?.[1][0], isRead = facet !== undefined || heading === READING || heading === PROMISES
    if (title !== undefined) { if (!isRead) sections.push(title); return facet ?? '' }
    about ??= heading ? undefined : ABOUT.exec(row)?.[1]
    const [, narrow, wide, only] = (heading === READING ? SCREENS.exec(row) : undefined) ?? []
    if (only !== undefined) return `${SCREEN} = ${only}px`
    if (narrow !== undefined) return Number(narrow) === USUAL_SCREEN.narrow && Number(wide) === USUAL_SCREEN.wide ? '' : `${SCREEN} = ${narrow}px..${wide}px`
    const [, promise, reason] = (heading === PROMISES ? PROMISE.exec(row) : undefined) ?? [], line = promise !== undefined ? `keep ${promise}${why(reason)}` : facet && sentenceOf(row)
    if (line === undefined && isRead && row.trim() && !isUsual(row)) odd.push(cut(row.trim(), SHORT))
    return line ?? ''
  })
  return { about: about && wordsOf(about).replaceAll('"', "'"), lines, odd, sections }
}

export function fromGuide(source: string, name: string): Lifted {
  const { about, lines, odd, sections } = linesOf(source.split(/\r\n?|\n/)), sentences = lines.filter(line => typeof line !== 'string')
  // The names stand there as CSS has them, without full stops. Another line that is made of one says how it was written.
  const written = new Map([...sentences.flatMap(({ made, dark }) => [...namesOf(made), ...namesOf(dark)]), ...lines.flatMap(line => (typeof line === 'string' ? [...line.matchAll(/^keep \w+\(([^)]*)\)/g)].flatMap(([, of = '']) => of.split(/,\s*/)) : []))].map(one => [cssName(one), one] as const))
  const nameOf = (property: string) => written.get(property) ?? sharedAs(property.slice('--'.length))?.role ?? property.slice('--'.length)
  const wrong = (problems: readonly { readonly line: number; readonly why: string }[]) => refuse(`this file of ours was changed so that its foundation cannot be read. ${problems.map(({ line, why }) => `Line ${line}: ${why}`).join('. ')}`)

  // The name stands where the file has its title, so each line is on the row that somebody finds it on.
  const read = readFoundation([`foundation ${name}${about ? ` "${about}"` : ''}`, ...lines.slice(1).map(line => (typeof line === 'string' ? line : `${nameOf(line.property)} = ${line.made}${line.dark === undefined ? '' : ` | dark: ${line.dark}`}${line.because}`))].join('\n'))
  if (!read.ok) return wrong(read.problems)
  const { definitions } = read.value, order = orderOf(needs(read.value)), lineOf = (one: string) => definitions.find(d => d.name === one)?.line ?? 0
  if (order.kind === 'missing') return wrong([{ line: lineOf(order.name), why: `it needs ${order.wanted}, which is not here` }])
  if (order.kind === 'circle') return wrong([{ line: lineOf(order.names[0] ?? ''), why: `it is made of itself, by way of ${order.names.join(', ')}` }])
  const settled = settle(read.value, order.names)
  if (!settled.ok) return wrong(settled.problems)

  // Type and sizes stand under one heading there.
  const decided = { read: read.value, values: settled.value }, isUnclear = ({ name: one, facet }: Definition) => facet === 'type' && !sharedAs(one)
  const facetOf = (d: Definition) => { const light = valueOf(decided, d.name, false), shared = sharedAs(d.name); return d.facet !== 'type' ? d.facet : shared ? FACET[shared.sort] : light.kind === 'number' && light.unit === 'px' ? 'scale' : 'type' }
  const stale = sentences.filter(({ property, comes: [light, dark] }) => { const one = nameOf(property), is = (night: boolean) => comesTo(valueOf(decided, one, night)); return bare(is(false)) !== bare(light) || (dark === undefined ? hasDark(decided, one) : bare(is(true)) !== bare(dark)) })
  return {
    from: 'design.md', read: { ...read.value, definitions: definitions.map(d => ({ ...d, facet: facetOf(d) })) }, sheet: undefined,
    told: [
      ...tellAll(definitions.filter(isUnclear).map(d => d.name), 'approximated', 'The file has type and sizes under one heading. Lengths in px stand under scale here, and the rest under type.'),
      ...tellAll(stale.map(s => s.property), 'dropped', 'How these are made comes to another value than the one that the file says beside it. How they are made holds, so change that.'),
      ...tellAll(odd, 'dropped', 'These rows say no value in the way that the others do, so they were not read.'),
      ...tellAll(sections, 'dropped', 'No value is decided there. The page and its parts came out in files of their own, so where page.html stands beside this file, import that to go on with the page.'),
    ],
  }
}
