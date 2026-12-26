// How a length goes from a narrow screen to a wide one. A page can let it step
// at one width or at several, and let it grow between two. A foundation lets it
// grow in a straight line, and between the same two widths for all of its lines.
import { turnsIn } from '../between.ts'
import type { Browser } from '../eyes/browser.ts'
import type { Span } from '../expression.ts'
import { USUAL_SCREEN } from '../values.ts'
import { askedAt } from './ask.ts'
import { PRIVATE, type Statement } from './places.ts'
import { deep, parted, type Term } from './syntax.ts'

/** What a length was on a screen of this width. */
export interface Stop { readonly width: number; readonly px: number }

const CLOSE = 0.005
/** The value that it had first, and each further one with the width that it began at. Undefined where it grew. */
export function stepsOf(went: readonly Stop[]): readonly Stop[] | undefined {
  const steps = went.slice(0, 1)
  for (const [i, stop] of went.entries()) {
    const before = went[i - 1]
    if (!before || Math.abs(before.px - stop.px) < CLOSE) continue
    if (stop.width !== before.width + 1) return undefined
    steps.push(stop)
  }
  return steps
}

/** What a line of a foundation comes to on a screen of this width. */
export function grown({ narrow, wide }: Span, screen: Span, width: number): number {
  const along = Math.min(1, Math.max(0, (width - screen.narrow) / (screen.wide - screen.narrow)))
  return narrow + (wide - narrow) * along
}
export const screenText = ({ narrow, wide }: Span): string => `${narrow}px..${wide}px`

/** Between the phone and the desk. */
export const TABLET = 768
/** The widths to look at beside the two ends: a tablet, and both sides of each width at which the style sheets change. */
export function widthsBetween(said: readonly Statement[], narrow: number, wide: number): number[] {
  return [...new Set([TABLET, ...turnsIn(rulesOf(said)).flatMap(turn => [turn, turn + 1])])].filter(width => width > narrow && width < wide).sort((a, b) => a - b)
}

/** The narrowest and the widest screen that somebody would use. */
const LEAST = 200, MOST = 3000
/**
 * The two widths that all lengths of these style sheets grow between, where
 * every clamp() says the same ones. Then each is the same on every screen as it
 * was. All other sheets are read between the usual two.
 */
export async function screenOf(browser: Browser, said: readonly Statement[]): Promise<Span> {
  const clamps = said.flatMap(({ region: { text }, declaration: { property, terms } }) => (property.startsWith(PRIVATE) ? [] : [...deep(terms)].flatMap(t => (t.kind === 'call' && t.name === 'clamp' ? [parted(t.inside, ',').map(part => summed(text, part))] : []))))
  if (!clamps.length) return USUAL_SCREEN
  const { narrow, wide } = USUAL_SCREEN, at = await askedAt(browser, clamps.flat(), [narrow, TABLET, wide]), px = (text: string, width: number) => parseFloat(at(width)(text).length ?? '')
  const ends = clamps.map(([low = '', by = '', high = '']) => {
    const first = px(by, narrow), each = (px(by, wide) - first) / (wide - narrow), begins = [low, high].map(end => narrow + (px(end, narrow) - first) / each)
    const isLine = Math.abs(first + each * (TABLET - narrow) - px(by, TABLET)) < CLOSE, isStill = [low, high].every(end => px(end, narrow) === px(end, wide))
    return isLine && isStill ? { from: Math.min(...begins), to: Math.max(...begins) } : undefined
  })
  const [first] = ends, SAME = 1
  if (!first || !ends.every(one => one && Math.abs(one.from - first.from) < SAME && Math.abs(one.to - first.to) < SAME)) return USUAL_SCREEN
  const [from, to] = [Number(first.from.toFixed(2)), Number(first.to.toFixed(2))]
  // A step that lies outside of the two would be read as if it had no end.
  const isInside = (turn: number) => turn >= Math.max(narrow, from) && turn < Math.min(wide, to), steps = turnsIn(rulesOf(said)).filter(turn => turn >= Math.min(narrow, from) && turn < Math.max(wide, to))
  return from >= LEAST && from < to && to <= MOST && steps.every(isInside) ? { ...USUAL_SCREEN, narrow: from, wide: to } : USUAL_SCREEN
}
const rulesOf = (said: readonly Statement[]) => new Set(said.flatMap(s => s.declaration.within))
/** A part of a function as a text by itself. */
const summed = (text: string, part: readonly Term[]): string => { const [first] = part, last = part.at(-1); return first && last ? `calc(${text.slice(first.from, last.to)})` : '' }
