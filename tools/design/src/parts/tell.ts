// What is told of a sheet of parts: which part can be in which state, where
// nobody sees that it is, and which of them only looks as if it could be used.
import { holesIn, slotOf } from '../built.ts'
import type { Part } from '../expand.ts'
import { few } from '../few.ts'
import type { State } from '../protocol.ts'
import { faint, silent } from '../tell-states.ts'
import { nodesOf, partOf } from '../tree.ts'
import { STATES } from './layout.ts'
import { MOST } from './rows.ts'
import type { Came, Tried } from './set-out.ts'
import { type Kit, markOf } from './sheet.ts'

/** A set in which nothing answers a pointer is made so. One part that does not, among others that do, was forgotten. */
const AS_THE_OTHERS: ReadonlySet<State> = new Set<State>(['hover', 'pressed'])

/** What it takes, as somebody would write it. */
function takenBy({ html }: Part): string {
  const tree = partOf(html), slots = new Set([...nodesOf(tree)].flatMap(node => slotOf(node) ?? []))
  return few([...holesIn(tree).keys(), ...[...slots].map(name => (name ? `slot="${name}"` : 'what is written in it'))]) || 'nothing'
}

export function tellKit({ rows, over, texts }: Kit, { tried, live, shut, hung }: Came): string[] {
  if (!rows.length) return ['this draft has no parts, so nothing is drawn at parts: name what comes back in it, and send it in parts']
  const named = (all: Iterable<number>) => [...new Set(all)].map(row => markOf(rows[row]!)).join(', '), kinds = Map.groupBy(rows.entries(), ([, { part }]) => part)
  /** One line for all rows of which the same is to be said. */
  const together = (say: (one: Tried) => string | undefined) => [...Map.groupBy(tried, one => { const said = say(one); return said && `${one.state}: ${said}` })]
    .flatMap(([said, all]) => (said ? [`${said}: ${named(all.map(one => one.row))}`] : []))
  const answered = new Set(tried.filter(({ noticed }) => noticed === 'moves' || noticed?.points).map(one => one.state))
  const bare = rows.filter(r => r.at === undefined).map(r => r.part), whole = kinds.size > 1 ? `these ${kinds.size} parts` : rows[0]!.part
  const statesOf = (part: string) => STATES.filter(state => tried.some(one => one.state === state && rows[one.row]!.part === part)).join(', ')
  return [
    ...(live.size ? [] : [`nothing in ${whole} can be pressed or typed into: no input, select, textarea, button or link is there. What is only drawn as a field goes out as a drawing`]),
    ...[...Map.groupBy(kinds, ([part, its]) => [statesOf(part), its.some(([row]) => live.has(row)) ? '' : 'nothing in it is pressed or typed into'].filter(Boolean).join('; '))]
      .map(([said, those]) => `${those.map(([part, its]) => (its.length > 1 ? `${part} (${its.length} kinds)` : part)).join(', ')}: ${said}`),
    ...together(({ state, able, noticed }) => {
      if (noticed === 'moves') return 'something begins to move there, and a picture stands still'
      if (noticed?.points) return faint(state, noticed.contrast)
      return !noticed || (AS_THE_OTHERS.has(state) && !answered.has(state)) ? undefined : silent(state, able)
    }),
    ...(hung.length ? [`what opens there stands in the middle of the window, since no style places it at its button; here it hangs below: ${named(hung)}`] : []),
    ...[...Map.groupBy(shut, one => (one.isDrawn ? 'a browser has one list open at a time, so these are shown shut' : 'the list of a select is drawn by the system, so it is on no picture'))]
      .map(([said, those]) => `${said}: ${named(those.map(one => one.row))}`),
    ...over.map(({ part, at }) => `${part} comes in more than ${MOST} kinds, and these are not here: ${few(at)}`),
    ...bare.map(part => `the page does not use ${part}, so it stands here with nothing given to it; it takes ${takenBy(texts.find(t => t.name === part)!)}`),
  ]
}
