// What holds in a drawing now, as promises: the bound of each is what was
// measured, rounded to the side where it holds. A font that is brought later
// sets the same words a little wider, so nothing here hangs on where lines end.
import { type Colour, contrast, toRgb } from '../colour.ts'
import type { Counts } from '../eyes/counts.ts'
import type { Seen } from '../eyes/look.ts'
import { area } from '../eyes/palette.ts'
import { toNumber } from '../share.ts'
import type { Values } from '../values.ts'
import type { Role } from './shared.ts'

const TENTHS = 10
/** Words and their grounds. */
const PAIRS: readonly (readonly [Role, Role])[] = [['ink', 'paper'], ['ink.soft', 'paper'], ['ink', 'paper.alt'], ['accent.ink', 'accent']]
/** In percent of the picture. An accent that covers more is a ground. */
const LITTLE = 10
/** So much more can its words cover in another font. */
const WIDER = 1.2

export function promisesOf(values: Values, seen: readonly Seen[]): string[] {
  const colour = (name: Role, dark: boolean): Colour | undefined => { const s = values.get(name), v = (dark ? s?.dark : undefined) ?? s?.light; return v?.kind === 'colour' && v.colour.a === 1 ? v.colour : undefined }
  const each = (read: (s: Seen) => number | undefined) => seen.flatMap(s => read(s) ?? []), most = (count: (c: Counts) => number) => Math.max(0, ...seen.map(s => count(s.counts)))
  const contrasts = PAIRS.flatMap(([one, other]) => {
    const all = each(({ frame: { dark } }) => { const a = colour(one, dark), b = colour(other, dark); return a && b && contrast(a, b) })
    return all.length ? [`contrast(${one}, ${other}) >= ${Math.floor(Math.min(...all) * TENTHS) / TENTHS}`] : []
  })
  const covers = Math.ceil(Math.max(0, ...each(s => { const a = colour('accent', s.frame.dark); return a && toNumber(area(s.tally, toRgb(a))) * 100 * WIDER })))
  const smallest = Math.min(...each(s => s.counts.smallest ?? undefined))
  return [
    ...contrasts, ...(covers > 0 && covers <= LITTLE ? [`area(accent) <= ${covers}%`] : []),
    `faces <= ${most(c => c.faces.length)}`, `weights <= ${most(c => c.weights.length)}`, `sizes <= ${most(c => c.sizes.length)}`,
    ...(Number.isFinite(smallest) ? [`smallest >= ${Math.floor(smallest * TENTHS) / TENTHS}px`] : []),
    `radius <= ${Math.ceil(most(c => c.radius) * TENTHS) / TENTHS}px`, `shadows <= ${most(c => c.shadows)}`,
  ]
}
