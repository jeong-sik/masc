/**
 * Mountains. A rock is an outline from its left foot over the top to its right foot, and the strokes that hang from
 * it. Rocks are laid back to front, and the one in front keeps its paper free of the ink of those behind.
 */

import type { Rgb } from '../kit/colour'
import { randomOf } from '../kit/seeds'
import { clamp, FAR_INK, lerp, smoothLine, SOOT, Strokes, type Ink, type Point } from './brush'
import type { Art, Rocks } from './easel'
import type { Rock } from './inks'

type Pair = readonly [number, number]
interface Outline { readonly line: readonly Pair[]; readonly at: (x: number) => number; readonly x0: number; readonly x1: number; readonly top: number; readonly peak: number; readonly w: number }

export interface Mountain {
  /** Its middle, its foot, its width and its height. */
  readonly x: number
  readonly foot: number
  readonly w: number
  readonly h: number
  readonly rock: Rock
  /** Null where it is not known how busy the flow is, or nothing ran: bare stone. */
  readonly pigment: Rgb | null
  readonly seed: string
}

/** Outlines in a box of 1 by 1, from the upper left, back to front. */
const MASSIF: readonly (readonly Pair[])[] = [
  [[0.263, 1], [0.29, 0.72], [0.323, 0.46], [0.357, 0.29], [0.39, 0.17], [0.43, 0.07], [0.47, 0.016], [0.513, 0], [0.55, 0.027], [0.583, 0.104], [0.62, 0.175], [0.647, 0.295], [0.673, 0.47], [0.7, 0.72], [0.727, 1]],
  [[0.14, 1], [0.17, 0.78], [0.203, 0.585], [0.237, 0.437], [0.273, 0.355], [0.307, 0.339], [0.337, 0.404], [0.36, 0.557], [0.38, 0.776], [0.397, 1]],
  [[0.63, 1], [0.65, 0.72], [0.673, 0.492], [0.703, 0.366], [0.74, 0.317], [0.78, 0.344], [0.817, 0.448], [0.85, 0.634], [0.88, 0.83], [0.907, 1]],
  [[0, 1], [0.04, 0.858], [0.08, 0.727], [0.12, 0.667], [0.16, 0.683], [0.197, 0.78], [0.23, 0.902], [0.253, 1]],
  [[0.8, 1], [0.827, 0.87], [0.857, 0.754], [0.893, 0.71], [0.933, 0.743], [0.97, 0.863], [1, 1]],
  [[0.283, 1.02], [0.31, 0.836], [0.343, 0.694], [0.383, 0.607], [0.423, 0.59], [0.463, 0.65], [0.49, 0.78], [0.51, 1.02]],
  [[0.57, 1.02], [0.583, 0.87], [0.61, 0.743], [0.647, 0.689], [0.683, 0.72], [0.717, 0.836], [0.747, 1.02]],
]
const DOME: readonly (readonly Pair[])[] = [
  [[0.1, 1], [0.18, 0.66], [0.27, 0.36], [0.37, 0.12], [0.48, 0], [0.59, 0.06], [0.69, 0.28], [0.78, 0.6], [0.87, 1]],
  [[0, 1.02], [0.07, 0.8], [0.16, 0.62], [0.26, 0.6], [0.35, 0.76], [0.42, 1.02]],
  [[0.58, 1.02], [0.67, 0.78], [0.78, 0.58], [0.88, 0.64], [0.95, 0.83], [1, 1.02]],
]
const HILL: readonly (readonly Pair[])[] = [
  [[0, 1], [0.15, 0.575], [0.28, 0.22], [0.4, 0.02], [0.49, 0], [0.6, 0.16], [0.77, 0.56], [0.95, 1]],
  [[0.36, 1.02], [0.5, 0.7], [0.67, 0.53], [0.84, 0.68], [1, 1.02]],
]
/** Middle, top and width of each needle. */
const NEEDLES: readonly (readonly [number, number, number])[] = [
  [0.53, 0, 0.21], [0.34, 0.136, 0.17], [0.73, 0.085, 0.17], [0.17, 0.297, 0.15], [0.9, 0.263, 0.15], [0.44, 0.21, 0.14], [0.64, 0.246, 0.14], [0.25, 0.415, 0.16], [0.41, 0.373, 0.16], [0.58, 0.39, 0.18],
  [0.76, 0.415, 0.16], [0.93, 0.49, 0.14], [0.09, 0.525, 0.14], [0.17, 0.636, 0.15], [0.34, 0.593, 0.15], [0.5, 0.62, 0.17], [0.68, 0.65, 0.15], [0.84, 0.68, 0.13],
]
/** How wide each kind stands for its height. */
export const SPREAD: Readonly<Record<Rock, number>> = { massif: 1.64, needles: 0.86, hill: 1.72, dome: 1.45 }

const OUTLINES = { massif: MASSIF, dome: DOME, hill: HILL } as const
/** Its rocks as plain lines, from left to right. */
function linesOf(m: Omit<Mountain, 'pigment'>): readonly (readonly Pair[])[] {
  const flip = randomOf(m.seed)() < 0.5, left = m.x - m.w / 2, top = m.foot - m.h
  const lines: readonly (readonly Pair[])[] = m.rock === 'needles'
    ? [[[0, 1], [0.05, 0.6], [0.1, 0.36], [0.3, 0.12], [0.5, 0], [0.62, 0.06], [0.8, 0.14], [0.92, 0.32], [0.97, 0.6], [1, 1]]] : OUTLINES[m.rock]
  return lines.map((line) => { const at = line.map(([x, y]): Pair => [left + (flip ? 1 - x : x) * m.w, top + y * m.h]); return flip ? at.reverse() : at })
}

/** Where the sky begins above a mountain at `x`, near enough to stand words beside it and to know what a hand is on. Its foot where it has none. */
export function skylineOf(m: Omit<Mountain, 'pigment'>): (x: number) => number {
  const placed = linesOf(m)
  return (x) => Math.min(m.foot, ...placed.flatMap((line) => x < (line[0]?.[0] ?? 0) || x > (line.at(-1)?.[0] ?? 0) ? [] : [heightAt(line, x)]))
}

/** A flow that is switched off has sunk into the haze: no line, no pigment, only the breath of ink of far things. */
export function paintShadow(m: Omit<Mountain, 'pigment'>): Art & { readonly rocks: Rocks } {
  const add = new Strokes(), r = randomOf(m.seed), shapes = linesOf(m).map((points, i) => ({ line: outlineOf(points, 0.7, r).line, foot: m.foot + 30, rock: i + 1 }))
  for (const { line, rock } of shapes) add.curtain(line, () => m.h * 0.75, { dens: 0.62, col: FAR_INK, bristle: 3, sharp: 1.1, rim: 0.1, halo: 0.3, rock, clip: 0.9 })
  return { add, rocks: { shapes, mist: [m.foot - Math.min(m.h * 0.62, 106), m.foot] } }
}

export function paintMountain(m: Mountain): Art & { readonly rocks: Rocks } {
  const add = new Strokes(), r = randomOf(m.seed), shapes: { readonly line: readonly Pair[]; readonly foot: number; readonly rock: number }[] = []
  const { foot, h } = m, left = m.x - m.w / 2, top = foot - h, flip = r() < 0.5, small = clamp(m.w / 420, 0.24, 1)
  const place = ([x, y]: Pair): Pair => [left + (flip ? 1 - x : x) * m.w, top + y * h]
  const outline = (points: readonly Pair[], rough: number): Outline => {
    const jag = points.map(([x, y], i): Pair => i === 0 || i === points.length - 1 ? [x, y] : [x + (r() - 0.5) * 0.016, y + (r() - 0.5) * 0.03])
    const placed = jag.map(place)
    if (flip) placed.reverse()
    return outlineOf(placed, rough, r)
  }
  const claim = (line: readonly Pair[]) => { shapes.push({ line, foot: foot + 30, rock: shapes.length + 1 }); return shapes.length }
  const sheer = (o: { readonly line: Outline; readonly rock: number; readonly bare?: boolean; readonly brow: number }) => rockFace(add, r, o.line, o.rock, foot, m.pigment, o.brow, small)

  if (m.rock === 'needles') {
    const many = Math.round(clamp(m.w / 9, 3, NEEDLES.length)), some = NEEDLES.slice(0, many), wide = Math.sqrt(NEEDLES.length / many)
    for (const [x, y, w] of some) needle(add, r, place([x, y]), Math.min(w * wide * m.w, h * 0.5), foot, claim, m.pigment)
  } else if (m.rock === 'hill') {
    for (const [i, points] of HILL.entries()) if (i === 0 || m.w > 150) { const line = outline(points, 0.8 * small); softHill(add, r, line, claim(line.line), foot, m.pigment, small, m.w > 90 && i === 0) }
  } else {
    const all = m.rock === 'massif' ? MASSIF : DOME, shown = m.w > 300 ? all : m.w > 110 ? all.slice(0, 3) : all.slice(0, 1)
    for (const [i, points] of shown.entries()) {
      const line = outline(points, 3.2 * small), rock = claim(line.line)
      sheer({ line, rock, brow: i === 0 ? 1.7 : i < 3 ? 1.4 : 0.4 })
      if (m.w > 130 && (i === 1 || i === 2)) for (let k = 0; k < 2 + r() * 2; k++) pine(add, r, line, line.peak + (r() - 0.62) * line.w * 0.5, 14 + r() * 14 * small, rock)
    }
  }
  return { add, rocks: { shapes, mist: [foot - Math.min(h * 0.62, 106), foot] } }
}

function outlineOf(points: readonly Pair[], rough: number, r: () => number): Outline {
  const x0 = points[0]?.[0] ?? 0, x1 = points.at(-1)?.[0] ?? 0, w = x1 - x0, knots = Array.from({ length: Math.ceil(w / 9) + 3 }, r)
  const chip = (x: number) => { const k = Math.max(0, (x - x0) / 9), i = Math.floor(k); return lerp(knots[i % knots.length] ?? 0, knots[(i + 1) % knots.length] ?? 0, k - i) - 0.5 }
  const line: Pair[] = []
  let last = -Infinity, top = Infinity, peak = 0
  for (const [x, y] of smoothLine(points, 3).points) {
    if (x <= last + 0.5) continue
    const at = y + chip(x) * rough * 2
    line.push([x, at])
    last = x
    if (at < top) { top = at; peak = x }
  }
  return { line, x0, x1, top, peak, w, at: (x) => heightAt(line, x) }
}

/** The line at `x`. */
export function heightAt(line: readonly Pair[], x: number): number {
  const i = line.findIndex((p) => p[0] >= x), b = line[i], a = line[i - 1]
  if (b === undefined) return line.at(-1)?.[1] ?? 0
  return a === undefined ? b[1] : lerp(a[1], b[1], (x - a[0]) / (b[0] - a[0]))
}

/** 인왕: a rock of wet black planes. Each fold is a brush laid on its side: black along the edge, clear water away from it. */
function rockFace(add: Strokes, r: () => number, o: Outline, rock: number, foot: number, pigment: Rgb | null, brow: number, small: number): void {
  const H = foot - o.top, big = clamp(o.w / 260, 0.3, 1.1), dark = 1.05, base = { rock, clip: 0.96 }
  const when = (y: number): Pair => { const k = clamp((y - o.top) / H); return [k * 0.4, 0.4 + k * 0.5] }
  const path = (x: number, y0: number, long: number): Point[] => {
    const k = (x - o.peak) / (o.w / 2), a = r() * 6, bow = (r() - 0.5) * 7 * big
    return Array.from({ length: 6 }, (_, i) => { const t = i / 5; return [x + k * long * 0.22 * t ** 0.7 + Math.sin(t * 3.1 + a) * 2.4 * big + bow * t * (1 - t) * 3, y0 + long * t, lerp(1, 0.86, t) * (0.88 + r() * 0.24)] })
  }
  if (pigment !== null) for (let i = 0, n = Math.max(3, Math.round(o.w / 24)); i < n; i++) {
    const x = lerp(o.x0, o.x1, (i + 0.5) / n) + (r() - 0.5) * 12 * big, y0 = o.at(x), long = (foot - y0) * (0.85 + r() * 0.3)
    if (long > 12) add.add(path(x, y0 + long * 0.06, long), { w: Math.min(o.w / n * 1.1, (15 + r() * 14) * (0.6 + big * 0.5)), kind: 'wash', dens: 0.4 + r() * 0.46, wet: 0.9, rim: 0.16, col: pigment, fade: [0.26, 0.4], halo: 0.15, t: when(y0), ...base })
  }
  add.curtain(o.line, () => Math.min(H * 0.42, 120), { dens: 1.5 * brow * (0.5 + small * 0.5), col: SOOT, sharp: 2.4, rim: 0.3, halo: 0.5, fade: [0.05, 0.05], t: [0.05, 0.3], ...base })
  add.curtain(o.line, () => Math.min(H * 0.62, 150), { dens: 0.95 * dark, col: FAR_INK, sharp: 1.7, rim: 0.25, halo: 0.25, fade: [0.03, 0.03], t: [0, 0.3], ...base })
  const n = Math.max(2, Math.round(o.w / 32)), cuts = Array.from({ length: n }, (_, i) => clamp((i + 0.15 + r() * 0.55) / n, 0.03, 0.95))
  for (const [i, f] of cuts.entries()) {
    const x = lerp(o.x0, o.x1, f), y0 = o.at(x) + 2, room = foot - y0
    if (room < 14) continue
    const wide = ((cuts[i + 1] ?? 1) - f) * o.w, heavy = clamp(0.62 + 0.35 * (f - 0.45) * 1.4 + (r() - 0.5) * 0.5, 0.25, 1.15) * dark, long = room * (0.55 + r() * 0.4), t = when(y0), w = clamp(wide * 0.3, 2.2, 21)
    // Broad and pale, then narrower and black over it, then the line of the fold itself.
    add.add(path(x + w * 0.9, y0, long), { w: w * 1.15, dens: 1.25 * heavy, side: 0.92, sharp: 1.15, wet: 0.8, dry: [0, 0.18 + r() * 0.2], rim: 0.25, halo: 0.4, fade: [0, 0.6], bristle: 0.7, t, ...base })
    add.add(path(x + w * 0.5, y0 + r() * 6, long * (0.55 + r() * 0.35)), { w: w * 0.62, dens: 3 * heavy, side: 0.85, sharp: 1.3, wet: 0.7, dry: [0, 0.32 + r() * 0.3], rim: 0.3, halo: 0.6, fade: [0, 0.5], bristle: 0.6, t, ...base })
    if (r() < 0.75) add.add(path(x + wide * (0.45 + r() * 0.3), y0 + r() * 10, long * (0.3 + r() * 0.4)), { w: w * (0.3 + r() * 0.4), dens: (1.2 + r() * 1.8) * heavy, side: r() < 0.7 ? 0.7 : -0.7, wet: 0.55, dry: [0.05, 0.5 + r() * 0.2], rim: 0.2, halo: 0.3, fade: [0, 0.45], bristle: 0.6, t, ...base })
    add.add(path(x + 1, y0 - 1, long * (0.35 + r() * 0.45)), { w: (0.9 + r() * 1.3) * (0.4 + big * 0.6), shape: 'tip', taper: 0.5, dens: 4 * Math.min(1, heavy + 0.2), dry: [0, 0.45], halo: 0.3, t, ...base })
  }
  for (let i = 0, m = Math.round(o.w / 22); i < m; i++) {
    const x = lerp(o.x0 + o.w * 0.05, o.x1 - o.w * 0.05, r()), y0 = o.at(x) + (0.05 + r() * 0.45) * H, room = foot - y0
    if (room < 20) continue
    add.add(path(x, y0, room * (0.1 + r() * 0.28)), { w: 0.7 + r() * 1.3 * big, shape: 'tip', dens: 3.4 * dark, dry: [0.05, 0.5], halo: 0.2, t: when(y0), ...base })
    const l = (8 + r() * 16) * (0.4 + big * 0.7)
    if (r() < 0.4) add.add([[x, y0, 1], [x + l * 0.6, y0 + l * 0.35, 0.9], [x + l, y0 + l * 0.9, 0.5]], { w: 1.2 + r() * 2.6 * big, dens: 2.4 * dark, side: 0.6, dry: [0.1, 0.55], halo: 0.2, t: when(y0), ...base })
  }
  contour(add, r, o, dark, 0.45 + 0.55 * small, base)
}

/** The line around a rock: it presses at the shoulders, thins on the lit side, breaks where the mist takes it. */
function contour(add: Strokes, r: () => number, o: Outline, dark: number, thick: number, base: Partial<Ink>): void {
  const all = o.line, n = all.length, cuts = [0, 0.27 + r() * 0.08, 0.58 + r() * 0.1, 1]
  for (let k = 0; k < 3; k++) {
    const from = Math.floor((cuts[k] ?? 0) * n) + (k > 0 ? Math.floor(n * 0.015) : 0), part: Point[] = []
    for (let i = from; i < Math.min(n, Math.ceil((cuts[k + 1] ?? 1) * n) + 2); i += Math.max(1, Math.floor(n / 34))) { const p = all[i]; if (p !== undefined) part.push([p[0] + (r() - 0.5) * 1.4 * thick, p[1] + (r() - 0.5) * 1.4 * thick, 0.35 + r() * r() * 1.35]) }
    if (part.length < 3) continue
    add.add(k === 0 ? part.reverse() : part, { w: 2.3 * thick, dens: 3.9 * dark, wet: 0.5, dry: [0, 0.56], halo: 0.45, rim: 0.2, fade: [0, k === 1 ? 0 : 0.5], t: k === 1 ? [0, 0.2] : [0.05, 0.55], ...base })
  }
}

/** 수직준: a needle of rock, drawn with upright strokes. */
function needle(add: Strokes, r: () => number, [x, top]: Pair, w: number, foot: number, claim: (line: readonly Pair[]) => number, pigment: Rgb | null): void {
  const lean = (r() - 0.5) * w * 0.5, k = 0.7 + r() * 0.7, step = r() < 0.4 ? 0.1 + r() * 0.08 : 0, y = (f: number) => lerp(top, foot, f), fine = clamp(w / 28, 0.4, 1.2)
  const o = outlineOf([[x - w * 0.62, foot], [x - w * 0.5, y(0.52)], [x - w * 0.42 + lean * 0.5, y(0.22 - step * 0.5)], [x - w * 0.2 + lean, y(0.05)], [x + lean, top], [x + w * 0.17 + lean, y(0.045 * k + step)], [x + w * 0.41 + lean * 0.5, y(0.22 * k + step)], [x + w * 0.52, y(0.56)], [x + w * 0.64, foot]], 1.3 * fine, r)
  const rock = claim(o.line), base = { rock, clip: 0.96, t: [r() * 0.2, 0.5 + r() * 0.4] as const }
  if (pigment !== null) for (const dx of [-0.16, 0.2]) add.add([[x + lean + w * dx, y(0.07 + r() * 0.08)], [x + w * dx, y(0.5)], [x + w * dx, foot]], { w: w * 0.34, kind: 'wash', dens: 0.62 + r() * 0.48, col: pigment, wet: 0.9, rim: 0.2, fade: [0.12, 0.42], halo: 0.15, ...base })
  add.curtain(o.line, () => Math.min(60, (foot - top) * 0.32), { dens: 0.55, col: FAR_INK, sharp: 1.8, rim: 0.2, fade: [0.05, 0.05], ...base })
  const edge = (f: number, right: boolean) => { const line = right ? [...o.line].reverse() : o.line, below = line.findIndex((p) => p[1] <= y(f)); return line[Math.max(0, below - 1)]?.[0] ?? x }
  // The left side is a wet dark stroke that hugs the edge, the right one paler.
  add.add([0.03, 0.15, 0.35, 0.6, 0.85].map((f): Point => [edge(f, false) + w * 0.13, y(f)]), { w: w * 0.17, dens: 2.6, side: 0.9, sharp: 1.3, dry: [0, 0.45], wet: 0.7, halo: 0.4, fade: [0, 0.5], ...base })
  add.add([0.1, 0.22, 0.4, 0.65, 0.85].map((f): Point => [edge(f, true) - w * 0.1, y(f)]), { w: w * 0.1, dens: 1.5, side: -0.8, sharp: 1.3, dry: [0, 0.55], wet: 0.6, halo: 0.2, fade: [0, 0.5], ...base })
  for (let i = 0, n = Math.max(2, Math.round(w / 6)); i < n; i++) {
    const f = (i + 0.5 + (r() - 0.5) * 0.8) / n, px = x + lean * 0.8 + (f - 0.5) * w * 0.66, y0 = y(0.05 + Math.abs(f - 0.5) * 0.24 + r() * 0.14), long = (foot - top) * (0.14 + r() * 0.46) * (f < 0.5 ? 1.1 : 0.8)
    add.add([[px, y0, 1.1], [px + (r() - 0.5) * 2.4 + (f - 0.5) * w * 0.08, y0 + long * 0.5, 0.9], [px + (r() - 0.5) * 2 + (f - 0.5) * w * 0.16, y0 + long, 0.8]], { w: (0.7 + r() * 1.3) * fine, dens: 2 + r() * 1.9, dry: [0.05, 0.5 + r() * 0.25], shape: 'tip', taper: 0.35, halo: 0.3, ...base })
  }
  contour(add, r, o, 1, 0.78 * fine, base)
}

/** 미점: a soft hill of earth with dots of leaves, and long hemp fibres that follow its slope. */
function softHill(add: Strokes, r: () => number, o: Outline, rock: number, foot: number, pigment: Rgb | null, small: number, trees: boolean): void {
  const H = foot - o.top, deep = (part: number) => (f: number) => H * part * (0.45 + 0.55 * Math.sin(Math.PI * clamp(f, 0.02, 0.98))), base = { rock, clip: 0.9 }, size = 0.45 + small * 0.75
  if (pigment !== null) {
    add.curtain(o.line, deep(0.98), { dens: 1.05, col: pigment, sharp: 0.85, wet: 0.9, rim: 0.3, halo: 0.3, fade: [0.05, 0.05], t: [0.1, 0.4], ...base })
    add.curtain(o.line, deep(0.42), { dens: 0.6, col: pigment, sharp: 1.2, wet: 0.9, rim: 0.3, fade: [0.05, 0.05], t: [0.2, 0.5], ...base })
  }
  add.curtain(o.line, deep(0.55), { dens: 0.5, col: FAR_INK, sharp: 1.7, rim: 0.35, halo: 0.3, fade: [0.05, 0.05], t: [0, 0.3], ...base })
  for (let i = 0, n = Math.round(o.w / 8); i < n; i++) {
    const x = lerp(o.x0 + 4, o.x1 - 4, r()), k = (x - o.peak) / (o.w / 2), y0 = o.at(x) + 3 + r() * r() * H * 0.55, long = (14 + r() * 40) * size * (0.6 + H / 220)
    add.add([[x, y0, 1], [x + k * long * 0.62 + (r() - 0.5) * 3, y0 + long * 0.48, 0.9], [x + k * long * 1.05, y0 + long, 0.7]], { w: 0.5 + r() * size, shape: 'tip', dens: 1 + r() * 1.5, dry: [0.1, 0.6], halo: 0.15, fade: [0, 0.3], t: [0.4, 0.7], ...base })
  }
  contour(add, r, o, 0.85, 0.35 + 0.4 * small, base)
  // Clusters of level dabs, thick on the ridge.
  let x = o.peak, left = 0, off = 0
  for (let i = 0; i < o.w / 3; i++) {
    if (left-- <= 0) { x = lerp(o.x0 + o.w * 0.06, o.x1 - o.w * 0.06, r()); left = 4 + Math.floor(r() * 12); off = r() * r() * H * 0.42 }
    x += (r() - 0.5) * 13 * size
    const y = o.at(x) - 1 + off + (r() - 0.4) * 9 * size, l = (2.6 + r() * 4.4) * size, tone = r()
    add.add([[x - l * 0.5, y + (r() - 0.5)], [x + l * 0.5, y + (r() - 0.5)]], { w: (1.1 + r() * 1.5) * size, dens: tone < 0.35 ? 0.9 : tone < 0.72 ? 2 : 3.8, wet: 0.8, halo: 0.55, rim: 0.3, t: [0.6 + r() * 0.2, 0.9], rock })
  }
  if (trees) for (let k = 0, n = 2 + r() * 2; k < n; k++) pine(add, r, o, o.peak + (r() - 0.6) * o.w * 0.34, (12 + r() * 13) * (0.6 + small * 0.5), rock)
}

/** A pine as Jeong Seon wrote it: a stem, and level strokes across it. */
function pine(add: Strokes, r: () => number, o: Outline, x: number, h: number, rock: number): void {
  const y = o.at(x) + 1.5, bend = (r() - 0.5) * h * 0.3, base = { rock, t: [0.75, 0.95] as const }
  add.add([[x, y, 1.1], [x + bend * 0.4, y - h * 0.45, 0.9], [x + bend, y - h * 0.96, 0.7]], { w: h * 0.03 + 0.45, dens: 2.8, dry: [0, 0.45], ...base })
  for (let i = 0, n = 5 + Math.round(r() * 3); i < n; i++) {
    const f = i / (n - 1), yy = y - h * lerp(0.4, 1.02, f), half = h * lerp(0.36, 0.12, f) * (0.7 + r() * 0.55), px = x + bend * lerp(0.35, 1, f) + (r() - 0.5) * h * 0.16
    add.add([[px - half, yy + r() * 2.5, 0.9], [px, yy - h * 0.03, 1.15], [px + half, yy + r() * 2.5, 0.8]], { w: h * 0.04 + 0.6, dens: 1.9 + r() * 1.6, wet: 0.8, halo: 0.7, dry: [0, 0.5], ...base })
  }
}

/** Hills so far away that only a breath of cool ink is left of them. They cross the whole sheet. */
export function paintFarRidge(width: number, foot: number, tall: number): Art & { readonly rocks: Rocks } {
  const add = new Strokes(), shapes: { readonly line: readonly Pair[]; readonly foot: number; readonly rock: number }[] = []
  for (const [i, [seed, y, rise]] of ([['far', 0.34, 0.3], ['near', 0.2, 0.2]] as const).entries()) {
    const r = randomOf(seed), points: Point[] = []
    for (let x = -40, k = 0; x < width + 160; x += 90 + r() * 70, k++) points.push([x, foot - tall * (y + rise * (0.5 + 0.5 * Math.sin(k * 0.9 + i * 2)) * (0.6 + r() * 0.5))])
    const line = outlineOf(points.map(([x, py]): Pair => [x, py]), 0.6, r).line
    shapes.push({ line, foot, rock: i + 1 })
    add.curtain(line, () => tall * 0.2, { dens: 0.26 - i * 0.04, col: FAR_INK, bristle: 5, sharp: 1.5, rim: 0, halo: 0.3, rock: i + 1, clip: 0.9 })
  }
  return { add, rocks: { shapes, mist: [foot - tall * 0.25, foot] } }
}
