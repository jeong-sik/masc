// One page as it is, and beside that the same in several cases: brought into a
// state, or with other content. The draft stays as it is.
import { sets, type Sheet } from './board.ts'
import type { Box } from './difference/pixels.ts'
import type { Able } from './eyes/able.ts'
import type { Measured } from './eyes/checks.ts'
import { placeAround } from './eyes/content.ts'
import { holding } from './eyes/hold.ts'
import { allOf, type Region, type Seen, TALLEST } from './eyes/look.ts'
import { type Prints, sameAt } from './eyes/prints.ts'
import { MARK } from './expand.ts'
import { type Broken, brokenNow } from './fresh.ts'
import type { Case, State, Stress } from './protocol.ts'
import { ableIn, clipped, compared, MARGIN, type Nothing, ONE_BY_ONE, reachOf, restOf, spanned, type Stage, touched, wrongIn } from './states.ts'
import { fill, type Filled, isThere, type Unchanged } from './stress.ts'

export interface Cased {
  readonly cases: readonly Case[]
  /** The mark of what the pictures show, or all of the page. */
  readonly at: string | undefined
  readonly scale: number
}

/** A page in a state. */
export interface Posed {
  /** Those that were put into it, all at once. */
  readonly on: readonly Able[]
  /** The marks of others that could open too. */
  readonly left: readonly string[]
  /** The animations that begin with it, by their names. */
  readonly moves: readonly string[]
  /** Not a point of the page looks otherwise. */
  readonly same: boolean
  /** The marks of those that look as at rest, and so does what lies next to them. */
  readonly mute: readonly string[]
  readonly flaws: readonly Measured[]
  readonly broken: Broken
}
/** The marks of all that can be so there. They are written so, and the page at rest shows it. */
export interface Already { readonly already: readonly string[] }

/** What came of a case. */
export type Met =
  | (Extract<Case, { readonly state: State }> & { readonly came: Posed | Already | Nothing })
  | (Extract<Case, { readonly stress: Stress }> & { readonly came: Filled | Unchanged })

export interface Cases {
  readonly rest: Seen
  /** In the order in which they were asked for. */
  readonly met: readonly Met[]
  /** The page at rest, and in each case that came about. None where no case did. */
  readonly picture: Sheet | undefined
}

/** How a case is called, in the picture and beside it. */
export const labelOf = (one: Case): string => `${'state' in one ? one.state : one.stress}${one.at === undefined ? '' : ` ${one.at}`}`

/** Brings a page into a state, shows it, and lets it go again. `still` is the page at rest. */
async function pose(stage: Stage, still: Prints, state: State, at: string | undefined, show: (now: Seen, reach: readonly Box[]) => Promise<void>): Promise<Posed | Already | Nothing> {
  const { drawing, seen, dress, values, promises } = stage, isMet = !ONE_BY_ONE.has(state), found = await ableIn(stage, state, at, seen.whole.height, isMet)
  if (!found?.able.length) return { missing: !found, unseen: found?.unseen ?? [] }
  const free = found.able.filter(one => !one.was)
  if (!free.length) return { already: found.able.map(one => one.mark) }
  // What is open lies over the page, and over others that open.
  const on = state === 'open' ? free.slice(0, 1) : free, hold = await holding(drawing), moves = await hold.put(state, on.map(one => found.able.indexOf(one)))
  await dress(seen.frame)
  await drawing.settle()
  const now = await drawing.see(seen.frame), posed = await drawing.prints(), all = allOf(now), rest = restOf(stage), changes = compared(rest, { ...rest, nodes: now.nodes, worn: now.worn, long: all.height })
  await show(now, reachOf(changes, all))
  await hold.back()
  const around = ({ box: { x, y, width, height } }: Able): Region => ({ x: x - MARGIN, y: y - MARGIN, width: width + 2 * MARGIN, height: height + 2 * MARGIN })
  return {
    on, left: free.slice(on.length).map(one => one.mark), moves,
    same: posed.tiles === still.tiles, mute: on.filter(one => sameAt(still, posed, around(one))).map(one => one.mark),
    flaws: wrongIn(state, touched(on, changes, state), seen.measured, now.measured), broken: brokenNow(promises, values, seen, now, isMet || on.length === 1),
  }
}

interface Shot {
  readonly label: string
  readonly picture: Buffer
  /** At so much of its size on the page. */
  readonly fine: number
  readonly page: Region
  /** What of the page is to be seen. */
  readonly about: Box
}
/** Of one picture, so that one page has the memory to put the one at rest and those of all cases together. */
const MOST_POINTS = 16_000_000

/** Does its work on the page at rest, opened anew each time. */
export type Once = <T>(work: (stage: Stage) => Promise<T>) => Promise<T>

/** None when there is no such element. */
export const inCases = (once: Once, { cases, at, scale }: Cased): Promise<Cases | undefined> => once(async (stage): Promise<Cases | undefined> => {
  if (at !== undefined && !await isThere(stage, at)) return undefined
  const { browser, seen } = stage, shots: Shot[] = [], met: Met[] = []
  const shoot = async (label: string, { drawing }: Stage, now: Seen, reach: readonly Box[]): Promise<void> => {
    const page = allOf(now), { width, height } = page, fine = Math.min(scale, TALLEST / Math.max(width, height), Math.sqrt(MOST_POINTS / (width * height)))
    const own: Box = at === undefined ? { x: 0, y: 0, right: width, bottom: height } : await drawing.run(placeAround, MARK, at), wide = spanned([own, ...reach])
    // What an element opens can lie beside it. What reaches further than a screen would make all of them small.
    shots.push({ label, picture: await drawing.picture(page, fine), fine, page, about: wide.bottom - wide.y > now.frame.height ? own : wide })
  }
  // The page at rest, for the states to be held against. Each state is let go again, and other content has a page of its own.
  let still: Prints | undefined
  await shoot('at rest', stage, seen, [])
  for (const one of cases) {
    const whom = one.at ?? at, label = labelOf(one)
    if ('state' in one) {
      still ??= await stage.drawing.prints()
      met.push({ ...one, came: await pose(stage, still, one.state, whom, (now, reach) => shoot(label, stage, now, reach)) })
      continue
    }
    // Other content is not taken back, so it is put into a page of its own.
    met.push({ ...one, came: await once(async other => {
      const came = await fill(other, one.stress, whom)
      if ('done' in came) await shoot(label, other, came.now, [])
      return came
    }) })
  }
  if (shots.length === 1) return { rest: seen, met, picture: undefined }
  // All show the same place at the same size, so that they can be held against each other.
  const place = spanned(shots.map(s => s.about)), by = Math.min(...shots.map(s => s.fine))
  const { shown: [least, most], ...sheet } = await sets(browser, shots.map(({ label, picture, page }) => {
    const { x, y, width, height } = clipped(place, page)
    return [{ label, picture, width: width * by, height: height * by, within: { x: x * by, y: y * by, width: page.width * by, height: page.height * by } }]
  }))
  return { rest: seen, met, picture: { ...sheet, shown: [least * by, most * by] } }
})
