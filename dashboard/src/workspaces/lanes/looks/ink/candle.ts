/** A Keeper with a brush: line first, then light colour. Lengths are in units of which a candle is about 45 high. */

import type { Rgb } from '../kit/colour'
import { randomOf } from '../kit/seeds'
import type { LookStage } from '../look'
import type { SceneKeeper } from '../scene'
import { clamp, FAR_INK, lerp, SOOT, type Drop, type Ink, type Point, type Strokes } from './brush'
import { CLEAR, inkOf } from './inks'
import { wear, WEAR } from './wardrobe'

export type Candle = NonNullable<ReturnType<LookStage['candle']>>
/** Lit in full, asleep: faint and unlit, fallen on its side, or only a bare outline without a face. */
export type Mood = 'lit' | 'asleep' | 'fallen' | 'bare'

const WAX: Readonly<Record<Candle['wax'], Rgb>> = {
  ivory: inkOf('#ece2c8'), peach: inkOf('#eba777'), mint: inkOf('#a5dcc2'), lavender: inkOf('#bfaaec'), sky: inkOf('#9cc2f2'), butter: inkOf('#efdc86'), rose: inkOf('#eda4b8'), charcoal: inkOf('#5a5666'),
}
const HORN: Readonly<Record<Candle['hornColour'], Rgb>> = { crimson: inkOf('#a3283c'), soot: inkOf('#3f3846'), brass: inkOf('#cf952c'), bone: inkOf('#ddd3c0'), blossom: inkOf('#e27fa2') }
export const FLAME: Readonly<Record<Candle['flame'], Rgb>> = { ember: inkOf('#e8551f'), azure: inkOf('#2a7ed8'), jade: inkOf('#22a878'), violet: inkOf('#7a4fd0'), pink: inkOf('#e4488f'), gold: inkOf('#e59a1c') }
const BLOOD = inkOf('#8e2a22'), BLUSH = inkOf('#dc5468'), SCORCH = inkOf('#c07a36')

/** Half the width and the height of its wax, as it stands. */
const waxOf = (candle: Candle | null): { readonly a: number; readonly h: number } => candle === null ? { a: 16, h: 43 } : { a: candle.halfWidth * 56, h: candle.halfHeight * 108 }

/** Half the width and the height of what is seen of a Keeper: who has stopped lies on its side. */
export function shapeOf(candle: Candle | null, activity: SceneKeeper['activity']): { readonly a: number; readonly h: number } {
  const { a, h } = waxOf(candle)
  return activity === 'down' ? { a: h / 2, h: a * 2 } : { a, h }
}

/** What draws in the units of one candle: x from its middle, y up from its foot. */
export interface Hand {
  readonly a: number
  readonly h: number
  /** Where the eyes and the mouth are. */
  readonly eye: { readonly x: number; readonly y: number }
  readonly mouth: number
  readonly u: number
  readonly line: (points: readonly Point[], o?: Partial<Ink> & { readonly k?: number }) => void
  readonly wash: (points: readonly Point[], half: number, col: Rgb, dens: number, o?: Partial<Ink>) => void
  readonly dot: (x: number, y: number, r: number, o?: Drop) => void
}

export function paintCandle(into: Strokes, candle: Candle | null, name: string, x: number, foot: number, u: number, mood: Mood): void {
  const r = randomOf(name), { a, h } = waxOf(candle), fallen = mood === 'fallen', asleep = mood === 'asleep' || fallen, bare = mood === 'bare', strong = asleep ? 0.62 : bare ? 0.8 : 1, colour = asleep ? 0.52 : bare ? 0 : 1
  const onSheet = (px: number, py: number): readonly [number, number] => fallen ? [x + (h / 2 - py) * u, foot - (a + px) * u] : [x + px * u, foot - py * u]
  const place = (points: readonly Point[]): Point[] => points.map(([px, py, press]) => { const [sx, sy] = onSheet(px, py); return [sx + (r() - 0.5) * 0.35 * u, sy + (r() - 0.5) * 0.35 * u, press ?? 1] })
  const thin = clamp(0.52 * u, 0.55, 1.6), soon = (from: number): readonly [number, number] => [from * 0.7, from * 0.7 + 0.2]
  const hand: Hand = {
    a, h, u, eye: { x: a * 0.56, y: h * 0.6 }, mouth: h * 0.37,
    line: (points, { k = 1, ...o } = {}) => { into.add(place(points), { w: thin * k, dens: 3.8 * strong, wet: 0.45, dry: [0, 0.45], halo: 0.18, rim: 0.15, grain: 0.4, tail: 0.5, seed: r() * 90, t: soon(0.35 + r() * 0.3), ...o }) },
    wash: (points, half, col, dens, o = {}) => { if (colour > 0) into.add(place(points), { w: half * u, kind: 'wash', col, dens: dens * colour, wet: 0.8, rim: 0.3, grain: 0.45, head: 0.35, tail: 0.35, halo: 0.12, seed: r() * 90, t: soon(0.1 + r() * 0.3), ...o }) },
    dot: (px, py, radius, o = {}) => { into.drop(...onSheet(px, py), Math.max(0.55, radius * u), { dens: 4.4 * strong, wet: 0.5, rim: 0.1, dry: [0.12, 0], grain: 0.25, halo: 0.15, reach: 1.5, seed: r() * 90, t: soon(0.8), ...o, ...(fallen ? { sx: o.sy ?? 1, sy: o.sx ?? 1 } : {}) }) },
  }
  const { line, wash, dot } = hand, dark = candle?.wax === 'charcoal' && !bare, wax = candle === null ? null : WAX[candle.wax], style = candle?.style ?? 'classic'
  const wears = fallen ? null : candle?.wears ?? null, wide = fallen ? h / 2 : a

  // A breath of ink under the foot.
  if (!bare) into.add([[x - (wide + 5) * u, foot + 1.6 * u, 0.6], [x + 1.5 * u, foot + 2.2 * u, 1], [x + (wide + 7) * u, foot + 1.4 * u, 0.5]], { w: 2.1 * u, kind: 'wash', dens: asleep ? 0.4 : 0.8, col: FAR_INK, wet: 1, rim: 0.2, halo: 0.3, t: [0, 0.2] })
  if (wears !== null && !bare) { wear(WEAR.base, wears.base, hand); wear(WEAR.back, wears.back, hand) }

  if (wax !== null) {
    wash([[(r() - 0.5) * 0.5, h - 0.6], [0, 1]], a * 1.02, wax, dark ? 1.05 : 1.15, { head: 0.14, tail: 0.14 })
    if (!dark) wash([[a * 0.52, h - 2], [a * 0.56, 1.5]], a * 0.42, [wax[0] * 0.8 + 0.1, wax[1] * 0.8 + 0.1, wax[2] * 0.8 + 0.1], 0.85, { side: -1, sharp: 1.5, rim: 0.1 })
  }
  if (style === 'gothic') for (let i = 0; i < 5; i++) wash([[lerp(-a * 0.75, a * 0.75, i / 4), 1, 1], [lerp(-a * 0.75, a * 0.75, i / 4) + (r() - 0.5) * 2, 8 + r() * 9, 0.3]], a * 0.22, SCORCH, 0.8, { shape: 'tip', rim: 0.3 })
  if (style === 'gore') {
    wash([[-a * 0.9, h - 2.5], [a * 0.9, h - 2.2]], 2.6, BLOOD, 1.1, { head: 0.5, tail: 0.5 })
    for (let i = 0; i < 5; i++) {
      const px = lerp(-a * 0.86, a * 0.86, (i + r() * 0.4) / 4.4), long = Math.abs(Math.abs(px) - a * 0.56) < 4.6 ? 3 + r() * 3 : 7 + r() * 12
      wash([[px, h - 2, 1], [px + (r() - 0.5), h - 2 - long * 0.6, 0.75], [px + (r() - 0.5), h - 2 - long, 1.1]], 0.9 + r() * 0.7, BLOOD, 1, { rim: 0.35, wet: 0.7 })
    }
    if (!bare) dot(0.4, 7.2, 3.1, { col: BLOOD, dens: asleep ? 0.8 : 1.6, wet: 0.8, rim: 0.4, dry: [0.3, 0.2] })
  }
  if (candle !== null) horns(hand, candle, bare)

  // Down the left, along the foot, down the right. The top has melted.
  line([[-a, h - 1.5, 1.1], [-a - 0.4, h * 0.5, 0.85], [-a + 0.2, 1.2, 1.05]], { k: 1.15 })
  line([[-a + 0.6, 0.4, 0.9], [0, -0.5, 1.2], [a - 0.4, 0.5, 1]], { k: 1.2 })
  line([[a, h - 1, 1], [a + 0.5, h * 0.55, 1.15], [a - 0.1, 1, 0.9]], { k: 1.3 })
  line(Array.from({ length: 7 }, (_, i): Point => [lerp(-a - 0.2, a + 0.2, i / 6), h + Math.sin(i * 2.1 + r() * 2) * 0.8, 0.8 + r() * 0.4]))
  for (const { x: at, length, width } of candle?.drips ?? []) {
    const px = at * 56, long = length * 54, w = width * 34
    dot(px, h - long * 0.55, w, { col: CLEAR, sy: long / 4 / w, dens: 0.6, wet: 0, rim: 0, grain: 0, dry: [0, 0], t: soon(0.6) })
    line([[px - w, h - 0.4, 0.8], [px - w * 0.95, h - long * 0.8, 0.8], [px, h - long - 1, 1], [px + w * 0.95, h - long * 0.8, 0.8], [px + w, h - 0.4, 0.8]], { k: 0.75 })
  }
  line([[0, h, 1], [0.4, h + 2.2, 0.9], [0.2, h + 4.4, 0.8]], { k: 1.1 })
  if (bare) return
  face(hand, fallen && candle !== null ? { ...candle, eyes: 'happy', mouth: 'flat' } : candle, dark, asleep)
  if (wears === null) return
  wear(WEAR.neck, wears.neck, hand)
  wear(WEAR.face, wears.face, hand)
  wear(WEAR.head, wears.head, hand)
  wear(WEAR.hand, wears.hand, hand)
}

/** One pressed stroke for each horn, heavy at the root, between two lines. */
function horns({ a, h, line, wash }: Hand, { horns: kind, hornColour, hornLength }: Candle, bare: boolean): void {
  const col = HORN[hornColour], o = { rim: 0.35, wet: 0.6, t: [0.15, 0.35] as const }, k = hornLength
  const up = (s: number, long: number, out: number) => {
    const root = s * (a - 4), tip = s * (a - 3 + out)
    if (!bare) wash([[root, h - 0.5], [s * (a - 3 + out * 0.4), h + long * 0.5], [tip, h + long]], 2.6, col, 1.4, { shape: 'tip', taper: 0.8, ...o })
    line([[root - 2.2, h - 1, 0.8], [s * (a - 3 + out * 0.4) - 1.7, h + long * 0.5, 0.9], [tip, h + long, 0.7]], { k: 0.9 })
    line([[root + 2.2, h - 1, 0.8], [s * (a - 3 + out * 0.4) + 1.3, h + long * 0.5, 0.8], [tip, h + long, 0.6]], { k: 0.8 })
  }
  switch (kind) {
    case 'one': up(-1, 14 * k, 0.6); break
    case 'nub': up(-1, 8 * k, 0.6); up(1, 8 * k, 0.6); break
    case 'long': up(-1, 13.5 * k, 2.2); up(1, 13.5 * k, 2.2); break
    case 'ram': for (const s of [-1, 1]) {
      if (!bare) wash([[s * (a - 3.5), h - 0.5, 1], [s * (a + 0.5), h + 6 * k, 0.95], [s * (a + 4.5), h + 7.6 * k, 0.8], [s * (a + 7), h + 1.4, 0.35]], 1.9, col, 1.4, { head: 0.6, tail: 0.2, ...o })
      line([[s * (a - 5), h, 0.8], [s * (a - 0.6), h + 7.8 * k, 1], [s * (a + 4.7), h + 9.4 * k, 0.9], [s * (a + 7.4), h + 1, 0.6]], { k: 0.9 })
      line([[s * (a - 1.6), h - 0.4, 0.7], [s * (a + 2.2), h + 4.6 * k, 0.8], [s * (a + 4.4), h + 5.6 * k, 0.7], [s * (a + 7), h + 1.2, 0.5]], { k: 0.75 })
    } break
  }
}

function face({ a, eye: { x: ex, y: ey }, mouth: my, line, dot }: Hand, candle: Candle | null, dark: boolean, asleep: boolean): void {
  const pale = dark ? { col: CLEAR, dens: 5, wet: 0, rim: 0, halo: 0, grain: 0 } : {}
  const spark = (x: number, y: number, r: number) => dot(x, y, r, { col: dark ? SOOT : CLEAR, dens: 6, wet: 0, rim: 0, grain: 0, dry: [0, 0], t: [0.75, 0.9] })
  const shut = (x: number) => line([[x - 3, ey - 0.8, 0.8], [x, ey + 1.7, 1.15], [x + 3, ey - 0.8, 0.8]], { k: 1.2, ...pale })
  const both = (draw: (x: number) => void) => { draw(-ex); draw(ex) }
  const large = (x: number) => { dot(x, ey, 3, { sy: 1.32, sx: 0.92, ...pale }); spark(x - 0.9, ey + 1.5, 0.95); spark(x + 0.9, ey - 1.6, 0.5) }
  switch (candle?.eyes ?? 'dot') {
    case 'bean': both((x) => { dot(x, ey, 2.3, { sy: 1.4, sx: 0.9, ...pale }); spark(x - 0.6, ey + 1.2, 0.7) }); break
    case 'dot': both((x) => dot(x, ey, 1.8, pale)); break
    case 'happy': both(shut); break
    case 'sleepy': both((x) => { dot(x, ey - 0.6, 2.1, { sy: 0.72, ...pale }); line([[x - 3.2, ey + 0.9, 0.9], [x + 3.2, ey + 0.9, 1]], { k: 1.25, ...pale }) }); break
    case 'sparkle': both(large); break
    case 'wink': large(-ex); line([[ex - 3, ey + 0.3, 0.8], [ex + 0.3, ey + 1.6, 1.1], [ex + 3, ey - 0.4, 0.8]], { k: 1.25, ...pale }); break
  }
  switch (candle?.mouth ?? 'flat') {
    case 'w': line([[-2.7, my + 0.8, 0.8], [-1.4, my - 0.8, 1], [0, my + 0.7, 0.8], [1.4, my - 0.8, 1], [2.7, my + 0.8, 0.8]], { k: 0.85, ...pale }); break
    case 'smile': line([[-2.8, my + 1, 0.8], [0, my - 1, 1.1], [2.8, my + 1, 0.8]], { k: 0.9, ...pale }); break
    case 'o': dot(0, my, 1.35, { sy: 1.15, ...pale }); break
    case 'flat': line([[-2.3, my, 1], [2.3, my + 0.1, 0.9]], { k: 1, ...pale }); break
    case 'fang':
      line([[-3.4, my + 1, 0.8], [0, my - 0.4, 1.1], [3.4, my + 1, 0.8]], { k: 0.95, ...pale })
      for (const s of [-1, 1]) line([[s * 2.6, my + 0.6, 0.6], [s * 1.9, my - 1.9, 0.9], [s * 1.2, my + 0.1, 0.6]], { k: 0.75, ...pale })
      break
  }
  if (candle?.blush === true) for (const s of [-1, 1]) dot(s * (a - 3.4), my + 2.4, 2.1, { col: BLUSH, dens: asleep ? 0.45 : 0.75, wet: 1, sy: 0.65, halo: 0.5 })
}

/** What a flow left here. */
export function paintBlot(into: Strokes, x: number, y: number, size: number, seed: string, col: Rgb): void {
  const r = randomOf(seed)
  into.drop(x, y, size, { dens: 1.45, reach: 2.7, col, wet: 1, dry: [0.75, 0.12], rim: 0.45, halo: 1.1, grain: 0.5, t: [0, 0.3], seed: r() * 90 })
  for (let i = 0; i < 3 + size / 3; i++) {
    const a = r() * 6.28, d = size * (1.25 + r() * 0.9)
    into.drop(x + Math.cos(a) * d, y + Math.sin(a) * d * 0.8, 0.7 + r() * r() * size * 0.2, { dens: 1.3, col, wet: 0.8, dry: [0.4, 0], rim: 0.3, halo: 0.5, t: [0.3, 0.5], seed: r() * 90 })
  }
}
