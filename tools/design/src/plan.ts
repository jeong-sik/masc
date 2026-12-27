// Which pictures a draft has: every page of its sheet at every size that is
// asked for, and the page that one look is about.
import { listed } from './difference/say.ts'
import type { Frame } from './eyes/look.ts'
import { nameOf, sizeOf } from './frames.ts'
import { pageIn } from './page-name.ts'
import { thereAre, Unclear } from './pages.ts'

/** So many are drawn for one question, with what is only measured. That is a talk of forty slides, or twelve pages at two sizes with one more each. */
const MOST_DRAWN = 40
/** At so many more widths a page is measured. */
const MOST_BETWEEN = 4

/** A page with its sizes. A sheet that names no page is one without a name. */
export interface Sitting {
  readonly page: string | undefined
  readonly frames: readonly Frame[]
  /** For these there was no room. The page is laid out there all the same, since each size can ask for fonts of its own. */
  readonly undrawn: readonly Frame[]
}
export interface Plan {
  readonly sittings: readonly Sitting[]
  /** At so many widths that nobody asked for each page is measured, at most. */
  readonly between: number
  /** What was asked for and is no picture, a line each. */
  readonly idle: readonly string[]
}

export function planned(names: readonly string[], frames: readonly Frame[]): Plan {
  const open = frames.filter(({ page }) => page === undefined), nowhere = frames.filter(({ page }) => page !== undefined && !names.includes(page))
  // One that is asked for by its name is drawn at the sizes that name it, and at no others.
  const all = names.map(page => { const own = frames.filter(frame => frame.page === page); return own.length ? own : open.map(frame => ({ ...frame, page })) }), sized = new Set(all.flat().map(sizeOf))
  const idle = [
    ...nowhere.map(frame => `nothing is drawn at ${nameOf(frame)}: there is no page ${frame.page}; ${thereAre(names)}`),
    ...(names.length ? open.filter(frame => !sized.has(sizeOf(frame))).map(frame => `nothing is drawn at ${nameOf(frame)}: every page is asked for at other sizes`) : []),
  ]
  if (nowhere.length === frames.length) throw new Unclear(idle.join('\n'))
  if (!names.length) return { sittings: [{ page: undefined, frames: open, undrawn: [] }], between: MOST_BETWEEN, idle }
  // Every page at its first size comes before any page at its second.
  const inTurn = Array.from({ length: Math.max(...all.map(own => own.length)) }, (_, i) => all.flatMap(own => own[i] ?? [])).flat(), drawn = new Set(inTurn.slice(0, MOST_DRAWN))
  return {
    sittings: names.map((page, i) => ({ page, frames: all[i]!.filter(frame => drawn.has(frame)), undrawn: all[i]!.filter(frame => !drawn.has(frame)) })),
    between: Math.min(MOST_BETWEEN, Math.floor((MOST_DRAWN - drawn.size) / names.length)), idle,
  }
}

/**
 * The page that somebody looks at: the one that the frame names, or that of
 * the places that they ask for. What stands on every page is looked at on the
 * first one. Says why where it could be any page.
 */
export function onePage(names: readonly string[], frame: Frame, marks: readonly string[]): Frame | string {
  const asked = [...new Set(marks.flatMap(mark => pageIn(mark) ?? []))], page = frame.page ?? asked[0] ?? (marks.length ? names[0] : undefined), other = asked.find(name => name !== page)
  if (page === undefined) return names.length ? `say which page, such as "${names[0]} ${sizeOf(frame)}"; ${thereAre(names)}` : frame
  if (!names.includes(page)) return `there is no page ${page}; ${thereAre(names)}`
  if (other !== undefined) return `one page is looked at at a time, and this asks for ${listed([page, other])}`
  return { ...frame, page }
}
