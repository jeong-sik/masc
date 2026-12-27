// What was read off something, short enough for one answer. The foundation of
// a whole system can be ten times as long as that, and so can the list of what
// did not come along. Both are handed over whole beside it, and what is left
// out here is counted.
import { write } from '../cross.ts'
import { cut } from '../difference/say.ts'
import { type Definition, type Facet, FACETS, type Foundation } from '../foundation.ts'
import type { Outcome } from '../loss.ts'
import type { Answers } from '../protocol.ts'
import { sharedAs } from './shared.ts'
import type { Told } from './told.ts'

export interface Lifted {
  /** What it was read off, such as css. */
  readonly from: string
  readonly read: Foundation
  /** The page again, with names in the place of its values. */
  readonly sheet: string | undefined
  /** Whether that page is the picture that it was, in a sentence. */
  readonly held?: string
  readonly told: readonly Told[]
}

/** An answer to a Keeper holds 12,000 bytes, and tells of the first drawing as well. */
const MOST = 8_000
/** What is told beside the foundation leaves it the rest, however much there is to tell. */
const BESIDE = 3_500
const bytes = (lines: readonly string[]): number => lines.reduce((sum, line) => sum + Buffer.byteLength(line) + 1, 0)

/** As many of these lines as there is room for, and how many more there are. */
function fitting(lines: readonly string[], room: number): readonly string[] {
  if (bytes(lines) <= room) return lines
  let left = room - bytes([`${lines.length} more lines`])
  const over = lines.findIndex(line => (left -= bytes([line])) < 0)
  return [...lines.slice(0, over), `${lines.length - over} more lines`]
}

// -- The foundation. --

const BEGINNINGS = 10
/** How these names begin, the most first. The largest part is taken apart further for as long as the list stays short. */
function beginnings(names: readonly string[]): string {
  const startOf = (name: string, words: number) => name.split(/(?<=[.-])/).slice(0, words).join('')
  let parts: readonly { readonly words: number; readonly names: readonly string[] }[] = [{ words: 0, names }]
  for (;;) {
    const largest = parts.reduce((most, part) => (part.names.length > most.names.length ? part : most)), words = largest.words + 1
    if (largest.names.length < 2) break
    const apart = [...Map.groupBy(largest.names, name => startOf(name, words)).values()].map(alike => ({ words, names: alike }))
    if (parts.length > 1 && apart.length > 1 && parts.length - 1 + apart.length > BEGINNINGS) break
    parts = parts.flatMap(part => (part === largest ? apart : [part]))
  }
  const shown = parts.toSorted((a, b) => b.names.length - a.names.length).slice(0, BEGINNINGS), others = names.length - shown.reduce((sum, part) => sum + part.names.length, 0)
  return [...shown.map(({ words, names: [first = '', ...more] }) => (more.length ? `${startOf(first, words)}* ${more.length + 1}` : first)), ...(others ? [`and ${others} others`] : [])].join(', ')
}

const linesOf = (read: Foundation): string[] => write(read).trimEnd().split('\n')
const NO_REASONS = 'Its reasons, which stand after the word because, are left out here.'
const withoutReasons = (read: Foundation): Foundation => ({
  ...read, definitions: read.definitions.map(d => ({ ...d, because: undefined })), promises: read.promises.map(p => ({ ...p, because: undefined })),
})

/** A foundation in so many bytes: all of it, or without its reasons, or the facets that fit and the names that all foundations share. */
function shownOf(read: Foundation, room: number): readonly string[] {
  const bare = withoutReasons(read), reasons = [...read.definitions, ...read.promises].some(row => row.because) ? [NO_REASONS] : []
  const whole = [linesOf(read), [...linesOf(bare), ...reasons]].find(lines => bytes(lines) <= room)
  if (whole) return whole
  const digest = (facets: readonly Facet[]) => {
    const isShown = ({ name, facet }: Definition) => facet === undefined || facets.includes(facet) || sharedAs(name) !== undefined
    const others = Map.groupBy(bare.definitions.filter(d => !isShown(d)), d => d.facet)
    return [
      ...linesOf({ ...bare, definitions: bare.definitions.filter(isShown) }), ...reasons,
      'Names that are not shown here, by how they begin:', ...[...others].map(([facet, all]) => `  ${facet}, ${all.length}: ${beginnings(all.map(d => d.name))}`),
    ]
  }
  const sizeOf = (facet: Facet) => bare.definitions.filter(d => d.facet === facet).length
  const facets = FACETS.toSorted((a, b) => sizeOf(a) - sizeOf(b)).reduce<readonly Facet[]>((all, facet) => (bytes(digest([...all, facet])) <= room ? [...all, facet] : all), [])
  return fitting(digest(facets), room)
}

// -- What is told beside it. --

const TITLES: readonly (readonly [Outcome, string])[] = [
  ['frozen', 'A change of a name does not reach these:'],
  ['approximated', 'These are not certain, or not quite as they were:'],
  ['dropped', 'These did not come along:'],
]
/** Letters of one name, such as a long shadow or an address. */
const NAME = 60
/** Letters of all the names in one line. */
const NAMES = 320
/** As many names as there is room for, and the first in any case. */
function some(names: readonly string[], room: number): string {
  const short = names.map(name => cut(name.replace(/\s+/g, ' ').trim(), NAME))
  let used = 0
  const over = short.findIndex((name, i) => (used += name.length + 2) > room && i > 0)
  return over < 0 ? short.join(', ') : `${short.slice(0, over).join(', ')} and ${short.length - over} more`
}
/** All of which the same is said stands in one line. */
const beside = (told: readonly Told[]): string[] => TITLES.flatMap(([outcome, title]) => {
  const lines = [...Map.groupBy(told.filter(t => t.outcome === outcome), t => t.say)].map(([say, all]) => {
    const kinds = [...Map.groupBy(all, t => t.kind)]
    return `  ${kinds.map(([kind, same]) => `${kind ? `${kind} ` : ''}${some(same.flatMap(t => t.what), NAMES / kinds.length)}`).join('; ')}: ${say}`
  })
  return lines.length ? [title, ...lines] : []
})

// -- Both. --

function accountOf({ read, held, told }: Lifted): readonly string[] {
  const more = [...(held === undefined ? [] : [held]), ...beside(told)], shown = shownOf(read, MOST - Math.min(bytes(more), BESIDE))
  return [...shown, ...fitting(more, MOST - bytes(shown))]
}

/** All of it, and what is said of it in short. */
export const answerOf = (lifted: Lifted): Answers['lift'] => ({
  foundation: write(lifted.read), ...(lifted.sheet === undefined ? {} : { sheet: lifted.sheet }), say: accountOf(lifted),
  lost: lifted.told.map(({ kind, what, outcome, say }) => ({ in: lifted.from, what: `${kind ? `${kind}: ` : ''}${what.join(', ')}`, outcome, say })),
})
