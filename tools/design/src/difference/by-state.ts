// Two sheets of parts, each taken apart into a drawing for each state. In all of
// these a part goes by the mark that it has at rest. So what a change does to it
// in every state is told once, as what it does to a page at every width is.
import { few } from '../few.ts'
import { STATES } from '../parts/layout.ts'
import { atRest, endOf, stateAt } from '../parts/sheet.ts'
import type { Changed, State } from '../protocol.ts'
import type { Remembered, Spot } from '../remember.ts'
import { PAGE, partKey } from './keys.ts'
import type { Marks } from './laid.ts'
import { listed } from './say.ts'

/** A frame of both drawings. */
export interface Both { readonly was: Remembered; readonly is: Remembered }
type Spots = Readonly<Record<string, Spot>>

/** A kind of a part that is on both sheets, by its marks there. */
interface Row {
  readonly was: string; readonly is: string
  /** What an edit calls that which was written of it: its use on the page, or the part itself where the page has none. */
  readonly key: string
  /** Where it lies in each of the drawings, along both axes. */
  readonly place: number
}
/** So far from each other, in px, that nothing of one row is taken to stand in line with something of another. */
const APART = 100_000

export interface ByState {
  /** The rows that both sheets have, in each state that both have them in, and the frame of the sheet. Rules and names are told at rest, also where no row is left. */
  readonly states: readonly (Both & { readonly sheet: string })[]
  /** What no drawing of one state can tell: rows, states and room that only one of the two has. */
  readonly changes: readonly Changed[]
  readonly same: readonly string[]
}

const partOf = (row: string): string => row.split(':')[0]!
const rowsOf = (spots: Spots): string[] => Object.keys(spots).filter(mark => !stateAt(mark))
const seatOf = (row: string, state: State | undefined): string => (state ? `${row}:${state}` : row)
const statesOf = (spots: Spots, row: string): State[] => STATES.filter(state => seatOf(row, state) in spots)

/** By the rows after, those before. A row goes on in the one that is used in the same way, or else by the same element, as far as an edit tells which that is now, or else in the one with its number. */
function pairedRows(before: Spots, after: Spots, uses: ReadonlyMap<string, string>): ReadonlyMap<string, string> {
  const from = new Map<string, string>(), left = new Set(rowsOf(before))
  const tries: ((was: string, is: string) => boolean)[] = [
    (was, is) => before[was]!.like === after[is]!.like,
    (was, is) => after[is]!.at !== undefined && uses.get(before[was]!.at ?? '') === after[is]!.at,
    (was, is) => was === is,
  ]
  for (const fits of tries) for (const is of rowsOf(after)) {
    const was = from.has(is) ? undefined : [...left].find(one => partOf(one) === partOf(is) && fits(one, is))
    if (was !== undefined && left.delete(was)) from.set(is, was)
  }
  return from
}

/** The mark that the page gives an element, the cell that it stands in, and the way down from there. */
const STEPS = /^([^@/]*@)?([^/]*)(.*)$/
/** What an element is called in every state, the place of its row, how far it goes, and the ids there without the end that says which state it is. */
interface Own { readonly mark: string; readonly place: number; readonly x: number; readonly y: number; readonly ids: (text: string) => string }

/** What a sheet shows in one state. Places are counted from the corners of its cells, which lie elsewhere as soon as a part above them is higher. */
function inState({ frame, spots = {}, nodes, worn, built, lined, ...drawn }: Remembered, state: State | undefined, rows: ReadonlyMap<string, Row>): Remembered {
  /** Nothing for what stands in another state. What stands in no cell, such as the page itself, is there in each. */
  const own = (mark: string): Own | undefined => {
    const [, given = '', cell = '', inner = ''] = STEPS.exec(mark) ?? [], spot = spots[cell], row = rows.get(atRest(cell))
    if (!spot) return { mark, place: -1, x: 0, y: 0, ids: text => text }
    if (!row || stateAt(cell) !== state) return undefined
    const { is, place } = row
    return { mark: given + is + inner, place, x: place - spot.x, y: place - spot.y, ids: text => text.replaceAll(endOf(cell), endOf(is)) }
  }
  const named = (mark: string): string => own(mark)?.mark ?? mark
  /** In the order of the rows after the change. Nobody moved a kind that only has another number now. */
  const each = <T, R>(all: Readonly<Record<string, T>>, make: (one: T, own: Own) => R): Record<string, R> =>
    Object.fromEntries(Object.entries(all).flatMap(([mark, one]) => { const its = own(mark); return its ? [{ its, one }] : [] })
      .sort((a, b) => a.its.place - b.its.place).map(({ its, one }) => [its.mark, make(one, its)] as const))
  return {
    ...drawn, frame: `${state ?? 'rest'}${frame.replace('parts', '')}`, long: 0,
    nodes: nodes.flatMap(n => { const its = own(n.mark); return its ? [{ ...n, mark: its.mark, within: n.within && named(n.within), x: n.x + its.x, y: n.y + its.y }] : [] }),
    worn: {
      ...worn,
      shared: worn.shared.flatMap(s => { const its = own(s.home); return its ? [{ ...s, home: its.mark, id: its.ids(s.id), shows: s.shows.map(its.ids) }] : [] }),
      looks: each(worn.looks, ({ attributes, shows, line, bare, ...look }, { x, y, ids }) => ({
        ...look, attributes: Object.fromEntries(Object.entries(attributes).map(([name, value]) => [name, ids(value)])),
        ...(shows ? { shows: shows.map(ids) } : {}), ...(line ? { line: [line[0] + x, line[1] + x, line[2] + y] as const } : {}),
        ...(bare ? { bare: { ...bare, within: bare.within && named(bare.within) } } : {}),
      })),
    },
    built: {
      ...built,
      places: each(built.places, ({ within, fills, draws, ...place }) => ({
        ...place, ...(within ? { within: named(within) } : {}), draws: draws.map(named),
        fills: Object.fromEntries(Object.entries(fills).map(([slot, marks]) => [slot, marks && marks.map(named)])),
      })),
    },
    lined: each(lined, (one, { x }) => ({ ...one, x: one.x + x, right: one.right + x })),
    spots: Object.fromEntries([...rows].map(([row, { is, key }]) => [is, { ...spots[seatOf(row, state)]!, at: key }])),
  }
}

/** The first frame tells which rows there are. `told` are the names that come to something else: each of them can have made a part wider. */
export function byState([first, ...more]: readonly [Both, ...Both[]], marks: Marks | undefined, told: ReadonlySet<string>): ByState {
  const { was: { spots: before = {} }, is: { spots: after = {} } } = first, uses = new Map(marks), from = pairedRows(before, after, uses), kept = new Set(from.values())
  const keyIn = (spots: Spots, called: (at: string) => string) => (row: string): string => { const { at } = spots[row]!; return !marks ? PAGE : at === undefined ? partKey(partOf(row)) : called(at) }
  const old = keyIn(before, at => uses.get(at) ?? `was ${at}`), now = keyIn(after, at => at)
  const all = rowsOf(after).flatMap((is, i): Row[] => { const was = from.get(is); return was === undefined ? [] : [{ was, is, key: before[was]!.at === undefined ? now(is) : old(was), place: i * APART }] })

  /** Another text of a part, or another use of it, can make other kinds and states of it. */
  const wrote = (rows: readonly string[]) => [...new Set(rows.map(partOf))].flatMap(part => {
    const its = (spots: Spots) => rowsOf(spots).filter(row => partOf(row) === part)
    return [partKey(part), ...its(before).map(old), ...its(after).map(now)]
  })
  const saying = (rows: readonly string[], key: string, say: (be: string) => string, by: Iterable<string> = []): Changed =>
    ({ key, because: [...new Set([...wrote(rows), ...by])].filter(k => k !== key), say: `${few(rows)} ${say(rows.length > 1 ? 'are' : 'is')}` })
  const shown = all.flatMap(({ was, is }) => {
    const had = statesOf(before, was), has = statesOf(after, is), come = has.filter(s => !had.includes(s)), gone = had.filter(s => !has.includes(s))
    return come.length + gone.length ? [{ is, other: [...(come.length ? [`with ${listed(come)}`] : []), ...(gone.length ? [`without ${listed(gone)}`] : [])].join(', ') }] : []
  })
  /** The same picture in the same states, wherever on the sheet that is now. */
  const isSame = (row: Row): boolean => [first, ...more].every(({ was: { spots: olds = {} }, is: { spots: news = {} } }) => {
    const has = statesOf(news, row.is)
    return statesOf(olds, row.was).join() === has.join() && [undefined, ...has].every(state => {
      const print = news[seatOf(row.is, state)]?.print
      return print !== undefined && print === olds[seatOf(row.was, state)]?.print
    })
  })
  const same = all.filter(isSame).map(row => row.is)
  /** Why a row cannot be held against the one before. */
  const odd = ({ was, is }: Row): string | undefined => {
    const had = before[was]!, has = after[is]!
    if (marks && had.at !== undefined && has.at !== undefined && uses.get(had.at) !== has.at) return `shown by another use now, ${has.at}`
    // What is as wide as its room is as wide as the sheet makes that, and nobody asked for it.
    return had.width === has.width ? undefined : `laid out in ${has.width}px now, was ${had.width}px`
  }
  const changes = [
    ...[...Map.groupBy(rowsOf(after).filter(is => !from.has(is)), now)].map(([key, those]) => saying(those, key, be => `${be} new`)),
    ...[...Map.groupBy(rowsOf(before).filter(was => !kept.has(was)), old)].map(([key, those]) => saying(those, key, be => `of before ${be} gone`)),
    ...[...Map.groupBy(shown, ({ is, other }) => `${partOf(is)} ${other}`).values()].map(those =>
      saying(those.map(o => o.is), marks ? partKey(partOf(those[0]!.is)) : PAGE, be => `${be} shown in other states now: ${those[0]!.other}`)),
    ...all.flatMap(row => {
      const why = same.includes(row.is) ? undefined : odd(row)
      return why === undefined ? [] : [saying([row.is], `${row.is} apart`, be => `${be} ${why}, so nothing else of it is compared`, [row.key, ...told])]
    }),
  ]

  const rows = all.filter(row => odd(row) === undefined), states = [first, ...more].flatMap(({ was, is }) => [undefined, ...STATES].flatMap((state): ByState['states'] => {
    const here = rows.filter(row => seatOf(row.was, state) in (was.spots ?? {}) && seatOf(row.is, state) in (is.spots ?? {}))
    return here.length || !state ? [{ sheet: is.frame, was: inState(was, state, new Map(here.map(row => [row.was, row]))), is: inState(is, state, new Map(here.map(row => [row.is, row]))) }] : []
  }))

  const other = rowsOf(after).filter(row => !same.includes(row))
  const those = !other.length ? 'every part is' : other.length < same.length ? `all parts but ${few(other)} are` : `${few(same)} ${same.length > 1 ? 'are' : 'is'}`
  return { states, changes, same: same.length ? [`${those} the same to the pixel in every state`] : [] }
}
