// What one value is on its way from the narrow screen to the wide one, and in
// the dark. A line of a foundation has one value, or runs straight from one
// length to another.
import { plain } from '../css.ts'
import type { Value } from '../expression.ts'
import { joined, same } from './value.ts'
import { stepsOf, type Stop } from './widths.ts'

/** What a value is in the light on both screens, and in the dark where that is another. */
export interface Course { readonly light: Value; readonly dark: Value | undefined }
/** `went` tells what it was on every screen that was looked at, where it is a length in px. */
export interface Gone extends Course { readonly went: readonly Stop[] }

const STEPPED = 'they change with the width of the screen, and a foundation changes only lengths in px so'
const STAIRS = 'they have more than two values from a narrow screen to a wide one, and a line of a foundation runs straight from one to another'

/** One line for a value, or why there is none. `stairs` are the values of a length that steps more than once. */
export type Ran = { readonly is: Gone; readonly stairs?: never } | { readonly is?: never; readonly why: string; readonly stairs?: string }

/** `day` holds the value on screens of these widths. */
export function courseOf(day: readonly Value[], widths: readonly number[], night: Value | undefined): Ran {
  const from = day[0], to = day.at(-1), light = from && to && joined(from, to)
  const went = day.flatMap((v, i): Stop[] => { const width = widths[i]; return width !== undefined && v.kind === 'number' && v.unit === 'px' ? [{ width, px: v.wide }] : [] })
  if (!to || !light || (went.length < day.length && !day.every(v => same(v, to)))) return { why: STEPPED }
  const steps = stepsOf(went) ?? []
  if (steps.length > 2) return { why: STAIRS, stairs: steps.map(({ width, px }, i) => `${plain(px)}px${i ? ` from ${width}px on` : ''}`).join(', ') }
  return { is: { light, dark: night && !same(night, to) ? night : undefined, went } }
}
