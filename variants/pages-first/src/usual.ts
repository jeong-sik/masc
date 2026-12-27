// How usual each habit is: how many pages have it that models drew unasked, and
// how many that people made. What is far more usual with models is told to
// whoever draws, since one drawing alone shows nobody that many others look so.
// It is a fact and no fault: nothing is counted against a draft for it.
import table from '../data/usual.json' with { type: 'json' }
import { few } from './few.ts'
import type { Foundation } from './foundation.ts'
import { PHONE, sizeOf } from './frames.ts'
import { type Found, type Habit, HABITS, habitsOf, type Lack, type Looked, READING } from './habits.ts'

/** What was read of one page at one width. */
interface Row { readonly has: readonly string[]; readonly lacks: readonly string[] }
type Width = 'narrow' | 'wide'
interface Group {
  readonly about: string
  /** The habits that nobody looked for in these pages. */
  readonly not_read: readonly string[]
  readonly pages: readonly ({ readonly page: string } & Readonly<Record<Width, Row>>)[]
}
/** The pages that were counted, as scripts/usual-pages.json lists them. */
export interface Sample {
  readonly measured_at: string
  readonly sample_list_version: string
  readonly models: readonly string[]
  readonly ai: Group
  readonly human: Group
}

export interface Count {
  /** Nought says that it was looked for on every page that could have it, and that none has it. */
  readonly matched: number
  /** Nought says that no page could be asked. How usual it is cannot be known then, so nothing is told of it. */
  readonly eligible: number
  readonly excluded: number
  /** Each page once, for the first reason that holds. */
  readonly excluded_by_reason: Readonly<Partial<Record<Lack | 'not_read', number>>>
}
export interface Feature { readonly id: string; readonly what: string; readonly ai: Count; readonly human: Count }
export interface Usual {
  readonly measured_at: string
  readonly sample_list_version: string
  readonly extractor_version: string
  readonly models: readonly string[]
  readonly corpus_size: number
  readonly human_corpus_size: number
  readonly features: Readonly<Record<Width, readonly Feature[]>>
}
const usual = table as unknown as Usual

/** The table, counted from its pages. */
export function counted({ ai, human, models, ...sample }: Sample): Usual {
  const count = ({ key, unless }: (typeof HABITS)[number], { not_read, pages }: Group, at: Width): Count => {
    const excluded_by_reason: Partial<Record<Lack | 'not_read', number>> = {}
    let matched = 0, eligible = 0
    for (const { [at]: { has, lacks } } of pages) {
      const why = not_read.includes(key) ? 'not_read' : unless.find(lack => lacks.includes(lack))
      if (why) excluded_by_reason[why] = (excluded_by_reason[why] ?? 0) + 1
      else { eligible++; if (has.includes(key)) matched++ }
    }
    return { matched, eligible, excluded: pages.length - eligible, excluded_by_reason }
  }
  const at = (width: Width) => HABITS.map((habit): Feature => ({ id: habit.key, what: habit.what, ai: count(habit, ai, width), human: count(habit, human, width) }))
  return { ...sample, extractor_version: READING, models, corpus_size: ai.pages.length, human_corpus_size: human.pages.length, features: { narrow: at('narrow'), wide: at('wide') } }
}

const OFTEN = 5, MORE = 2
/** One page of five has it when a model draws, and that is at least twice as often as when people make one. Cards in a row are as usual with both. */
export const isTold = ({ ai, human }: Pick<Feature, 'ai' | 'human'>): boolean =>
  ai.matched > 0 && human.eligible > 0 && ai.matched * OFTEN >= ai.eligible && ai.matched * human.eligible >= MORE * human.matched * ai.eligible

type Told = Found['has'][number] & Pick<Feature, 'ai' | 'human'> & {
  /** What more pages of people have in its place. */
  readonly instead: string | undefined
}
export interface Shared {
  readonly habits: readonly Told[]
  /** The size at which it has them, or the sizes of its pages. */
  readonly frame: string
}

/** Of what one name of a foundation decides, such as the ground, that which more pages of people have than this. */
function insteadOf(habit: Habit, own: Feature, known: ReadonlyMap<string, Feature>): string | undefined {
  const others = HABITS.filter(({ by }) => by !== undefined && by === habit.by).flatMap(({ key }) => known.get(key) ?? [])
  const most = others.reduce((a, b) => (b.human.matched > a.human.matched ? b : a), own)
  return most === own ? undefined : most.id
}

/** Names that a specimen shows as a page would. Which colour is the accent only a page tells. */
const SHOWN = ['paper', 'title.face']
/** What the pages of a draft have in common with many that models drew, each habit once. What a reason stands beside in the foundation was chosen, and is left out. */
export function usualIn(pages: readonly Looked[], foundation: Foundation | undefined, specimen: boolean, { features }: Usual = usual): Shared | undefined {
  const lines = new Map(foundation?.definitions.map(d => [d.name, d]))
  const isOpen = ({ by }: Habit) => { const line = by === undefined ? undefined : lines.get(by); return line?.because === undefined && (!specimen || (line !== undefined && SHOWN.includes(line.name))) }
  const found = pages.flatMap(seen => {
    const known = new Map(features[seen.frame.width < PHONE ? 'narrow' : 'wide'].map(f => [f.id, f]))
    return habitsOf(seen).has.filter(isOpen).flatMap(({ at, ...habit }) => {
      const own = known.get(habit.key)
      // The marks of a specimen are of elements that nobody wrote.
      return own && isTold(own) ? [{ habit, at: specimen ? undefined : at, on: seen.frame.page, ai: own.ai, human: own.human, instead: insteadOf(habit, own, known) }] : []
    })
  })
  const habits = [...Map.groupBy(found, ({ habit }) => habit.key).values()].map((same): Told => {
    const { habit, ai, human, instead } = same[0]!, places = new Set(same.flatMap(({ at }) => at ?? []))
    // What is true of a page as a whole has no place on it, and goes without saying where all of them have it.
    const at = few(places.size ? [...places] : same.length < pages.length ? same.flatMap(({ on }) => on ?? []) : [])
    return { ...habit, ...(at === '' ? {} : { at }), ai, human, instead }
  })
  return habits.length ? { habits: habits.sort((a, b) => b.ai.matched / b.ai.eligible - a.ai.matched / a.ai.eligible), frame: few([...new Set(pages.map(({ frame }) => sizeOf(frame)))]) } : undefined
}

const DAY = 86_400_000, OLD = 180
export function sayUsual({ habits, frame }: Shared, today: Date, { measured_at }: Pick<Usual, 'measured_at'> = usual): string {
  const each = habits.map(({ what, at, ai, human, instead }) =>
    `${what} (${at === undefined ? '' : `${at}; `}${ai.matched} of ${ai.eligible}; with people ${human.matched} of ${human.eligible}${instead === undefined ? '' : `, more often ${instead}`})`)
  const isOld = today.getTime() - Date.parse(measured_at) > OLD * DAY
  return `what it shares with many pages that models drew, at ${frame}: ${each.join(', ')}${isOld ? `; counted on ${measured_at}, and models can draw otherwise by now` : ''}`
}
