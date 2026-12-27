// How a length goes from a narrow screen to a wide one. A page can let it step
// at one width or at several, and let it grow between two. A foundation lets it
// grow in a straight line, and between the same two widths for all of its lines.
import { turnsIn } from '../between.ts'
import type { Browser } from '../eyes/browser.ts'
import type { Span } from '../expression.ts'
import { deep, parted, type Term } from '../syntax.ts'
import { USUAL_SCREEN } from '../values.ts'
import { askedAt } from './ask.ts'
import { PRIVATE, type Statement } from './places.ts'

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

/** The three parts of every clamp() among the terms of a text, each as a text by itself. Words name the function, too, with nothing in it. */
export const clampsIn = (text: string, terms: readonly Term[]): string[][] =>
  [...deep(terms)].flatMap(t => (t.kind === 'call' && t.name === 'clamp' ? [parted(t.inside, ',').map(part => summed(text, part))] : [])).filter(parts => parts.length === 3 && parts.every(Boolean))

/** The narrowest and the widest screen that somebody would use. */
const LEAST = 200, MOST = 3000
/** Widths that are one to whoever wrote them: the numbers in a clamp() are cut to a few digits. */
const SAME = 1
/** The two widths that all lengths grow between, where every clamp() says the same ones. Then each is the same on every screen as it was. */
export async function endsOf(browser: Browser, clamps: readonly (readonly string[])[]): Promise<Span | undefined> {
  if (!clamps.length) return undefined
  const asked = async (...widths: number[]) => { const at = await askedAt(browser, clamps.flat(), widths); return (text: string, width: number) => parseFloat(at(width)(text).length ?? '') }
  const { narrow, wide } = USUAL_SCREEN, px = await asked(narrow, TABLET, wide)
  const ends = clamps.map(([low = '', by = '', high = '']) => {
    const first = px(by, narrow), each = (px(by, wide) - first) / (wide - narrow), begins = [low, high].map(end => narrow + (px(end, narrow) - first) / each)
    const isLine = Math.abs(first + each * (TABLET - narrow) - px(by, TABLET)) < CLOSE, isStill = [low, high].every(end => px(end, narrow) === px(end, wide))
    return isLine && isStill ? { from: Math.min(...begins), to: Math.max(...begins) } : undefined
  })
  const all = ends.filter(one => one !== undefined), [first] = all
  if (!first || all.length < ends.length || !all.every(one => Math.abs(one.from - first.from) < SAME && Math.abs(one.to - first.to) < SAME)) return undefined
  // Outside of its own two widths each stands still. So on the outermost of them all have come to the very numbers that somebody wrote.
  const from = Math.min(...all.map(one => one.from)), to = Math.max(...all.map(one => one.to))
  if (!(from >= LEAST && from < to && to <= MOST)) return undefined
  // The browser says six digits of a length, which leaves a width open by some hundredths of a px. So the nearest whole one is tried.
  const there = await asked(Math.round(from), Math.round(to))
  /** Whether every length has come to its end on a screen of this width, and one of them only just. */
  const isEnd = (width: number) => Math.min(...clamps.map(([low = '', by = '', high = '']) => Math.max(there(low, width) - there(by, width), there(by, width) - there(high, width)))) === 0
  const endAt = (width: number, outwards: (n: number) => number) => (isEnd(Math.round(width)) ? Math.round(width) : outwards(width * 100) / 100)
  return { ...USUAL_SCREEN, narrow: endAt(from, Math.floor), wide: endAt(to, Math.ceil) }
}
/** The two widths that style sheets are read between: those of their lengths, or the usual ones. */
export async function screenOf(browser: Browser, said: readonly Statement[]): Promise<Span> {
  const ends = await endsOf(browser, said.flatMap(({ region: { text }, declaration: { property, terms } }) => (property.startsWith(PRIVATE) ? [] : clampsIn(text, terms))))
  if (!ends) return USUAL_SCREEN
  // A length that steps becomes one that grows. It is what it was on the usual two only where it has come to its ends there, with its step in between.
  const { narrow, wide } = USUAL_SCREEN, isWithin = ends.narrow >= narrow && ends.wide <= wide
  return turnsIn(rulesOf(said)).filter(turn => turn >= Math.min(narrow, ends.narrow) && turn < Math.max(wide, ends.wide)).every(turn => isWithin && turn >= ends.narrow && turn < ends.wide) ? ends : USUAL_SCREEN
}
const rulesOf = (said: readonly Statement[]) => new Set(said.flatMap(s => s.declaration.within))
/** A part of a function as a text by itself. */
const summed = (text: string, part: readonly Term[]): string => { const [first] = part, last = part.at(-1); return first && last ? `calc(${text.slice(first.from, last.to)})` : '' }
