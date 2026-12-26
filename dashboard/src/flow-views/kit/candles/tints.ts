/** The colours of the hall: sixteen waxes for flows, and the ink that outlines everything. */

import { FLOW_TINTS } from '../../scene'

export const INK = '#1b0512'
export const NIGHT = '#1b0516'
export const BONE = '#fae8c8'
export const BLOOD = '#d8112f'
/** What stands outside the light sinks into this. */
export const DARK = '#3a1030'

export interface Wax {
  /** The gloss, and the disc a number stands on. */
  readonly light: string
  readonly main: string
  /** The shaded side, and a pool of it. */
  readonly deep: string
  /** The glass of the arch it hangs in: a jewel, never the brown that the wax itself would make in the dark. */
  readonly glass: string
}

const wax = (light: string, main: string, deep: string, glass: string): Wax => ({ light, main, deep, glass })

/** Neighbours in this list are far apart in colour: flows made one after another get neighbouring numbers. None is blood red. */
const WAXES: readonly Wax[] = [
  wax('#ffb8d6', '#ff5aa0', '#e2207a', '#5e0f4c'),
  wax('#b2ffdc', '#2fe0a0', '#07a37c', '#0a4a58'),
  wax('#f4c6ff', '#e08aff', '#a94bd6', '#4c1470'),
  wax('#9be6ff', '#31a9ff', '#2a5cff', '#27197e'),
  wax('#ecc096', '#b9763c', '#7d4519', '#651238'),
  wax('#d5dbff', '#8290ff', '#4a52e6', '#2c2088'),
  wax('#ffd0b8', '#ff8657', '#e04f2a', '#6e1236'),
  wax('#fff6a6', '#ffe838', '#d3ae08', '#581a66'),
  wax('#8fe6d8', '#16a392', '#0a6a68', '#0c4460'),
  wax('#ffdce4', '#ffa3b8', '#d9607e', '#5f1046'),
  wax('#d6b4ff', '#9c5eff', '#6a2cf0', '#43148c'),
  wax('#ffe27d', '#ffb01f', '#ff6d14', '#701434'),
  wax('#c8fbff', '#3fe4ee', '#0fa0b8', '#123f7a'),
  wax('#bdf7ae', '#4fce3e', '#218a2a', '#0c4e4c'),
  wax('#ffc0f2', '#ee48d6', '#a51c9e', '#5c0c6c'),
  wax('#f1ff9c', '#c4ee3e', '#83bd14', '#321c78'),
]

export function waxOf(tint: number): Wax {
  const found = WAXES[tint]
  if (found === undefined) throw new RangeError(`tint ${tint} of ${FLOW_TINTS}`)
  return found
}

type Channels = readonly [number, number, number]

const channels = (hex: string): Channels => {
  const n = Number.parseInt(hex.slice(1), 16)
  return [n >> 16, n >> 8 & 255, n & 255]
}

const known = new Map<string, string>()

/** `t` of the way from one colour to the other. Both are `#rrggbb`. */
export function mix(from: string, to: string, t: number): string {
  if (t <= 0) return from
  if (t >= 1) return to
  const step = Math.round(t * 64), key = `${from}${to}${step}`
  const made = known.get(key)
  if (made !== undefined) return made
  const a = channels(from), b = channels(to), part = (i: 0 | 1 | 2) => Math.round(a[i] + (b[i] - a[i]) * step / 64)
  const mixed = `#${(part(0) << 16 | part(1) << 8 | part(2)).toString(16).padStart(6, '0')}`
  known.set(key, mixed)
  return mixed
}

/** A candle that sleeps upstairs or below: violet dusk, in which only strong colours keep a trace of themselves. */
export function dusk(colour: string, night: number): string {
  if (colour === INK) return colour
  const [r, g, b] = channels(colour), top = Math.max(r, g, b), strong = top === 0 ? 0 : (top - Math.min(r, g, b)) / top
  const bright = (0.3 * r + 0.59 * g + 0.11 * b) / 255
  return mix(mix(mix('#2b0f5c', '#a678ff', bright), colour, 0.08 + 0.62 * strong * strong), '#190a2c', night)
}

/** How far everything sinks into the dark that is not lit while something else is. Its words stay readable. */
export const DIM = 0.7
export const sunk = (colour: string, light: number): string => mix(colour, DARK, DIM * (1 - light))
export const sinkWax = (from: Wax, into: string, by: number): Wax => by <= 0 ? from : { ...from, light: mix(from.light, into, by), main: mix(from.main, into, by), deep: mix(from.deep, into, by) }
/** The wax of a flow that is switched off: cold ash with a breath of its colour. */
export const ASH = '#6f6479'
