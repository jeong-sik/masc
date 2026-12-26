/**
 * The brush. A stroke is a line with pressure. It becomes a strip of triangles that carries, for every pixel, how far
 * along the stroke it lies, how far across, and how wide the brush is there. The shader makes the ink of it.
 */

import type { Rgb } from '../kit/colour'

/** x, y and, where it is not 1, the pressure. */
export type Point = readonly [x: number, y: number, press?: number]
type Pair = readonly [number, number]

export interface Ink {
  /** Half the width of the brush at pressure 1. */
  readonly w: number
  /** What it takes away from white light. */
  readonly col?: Rgb
  readonly dens?: number
  readonly wet?: number
  /** How dry the brush is where it sets down and where it leaves. */
  readonly dry?: Pair
  /** All the ink in one side of the brush, -1 to 1, and how sharply. */
  readonly side?: number
  readonly sharp?: number
  readonly grain?: number
  /** How much of it the water carries into the paper. */
  readonly halo?: number
  readonly bristle?: number
  /** Over which part of its length it comes in and thins out. */
  readonly fade?: Pair
  /** Darker where it dries at the edge. */
  readonly rim?: number
  readonly kind?: 'line' | 'wash' | 'stream'
  readonly shape?: 'brush' | 'flat' | 'leaf' | 'tip'
  readonly taper?: number
  readonly head?: number
  readonly tail?: number
  readonly seed?: number
  /** When it is painted, in parts of the whole. */
  readonly t?: Pair
  /** The rock it belongs to: rocks in front keep their paper. */
  readonly rock?: number
  readonly clip?: number
}

export interface Drop extends Omit<Ink, 'w' | 'kind' | 'shape'> {
  /** Not a drop but a breath of colour without an edge. */
  readonly soft?: boolean
  readonly reach?: number
  readonly turn?: number
  readonly sx?: number
  readonly sy?: number
}

export const lerp = (a: number, b: number, t: number): number => a + (b - a) * t
export const clamp = (x: number, low = 0, high = 1): number => Math.min(high, Math.max(low, x))

/** Pine soot with a little warmth, and the cool ink of far things. */
export const SOOT: Rgb = [1, 1.02, 1.08]
export const FAR_INK: Rgb = [1.16, 1, 0.84]

const KIND = { line: 0, wash: 1, stream: 2 } as const
export const TEXELS = 6
const ROW = 128

export interface Line { readonly points: readonly (readonly [number, number, number])[]; readonly along: readonly number[]; readonly length: number }

/** A smooth line through the points, in small steps. */
export function smoothLine(points: readonly Point[], step = 4): Line {
  const at = (i: number): readonly [number, number, number] => { const p = points[clamp(i, 0, points.length - 1)] ?? [0, 0]; return [p[0], p[1], p[2] ?? 1] }
  const fine: (readonly [number, number, number])[] = []
  for (let i = 0; i < points.length - 1; i++) {
    const a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
    const n = Math.max(points.length === 2 ? 2 : 3, Math.ceil(Math.hypot(c[0] - b[0], c[1] - b[1]) / Math.max(1, step * 0.5)))
    for (let k = 0; k < n; k++) {
      const t = k / n, t2 = t * t, t3 = t2 * t
      const mix = (j: 0 | 1 | 2) => 0.5 * (2 * b[j] + (c[j] - a[j]) * t + (2 * a[j] - 5 * b[j] + 4 * c[j] - d[j]) * t2 + (3 * b[j] - a[j] - 3 * c[j] + d[j]) * t3)
      fine.push([mix(0), mix(1), mix(2)])
    }
  }
  fine.push(at(points.length - 1))
  const along = [0]
  let length = 0
  for (let i = 1; i < fine.length; i++) { const p = fine[i - 1] ?? at(0), q = fine[i] ?? p; along.push(length += Math.hypot(q[0] - p[0], q[1] - p[1])) }
  return { points: fine, along, length }
}

/** The same line without its sharp turns: a wide brush cannot take them. The ends stay where they are. */
export function eased({ points }: Line, reach: number): readonly Point[] {
  const n = Math.max(1, Math.round(reach / 6)), eased_ = points.map(([x, y, press], i): Point => {
    const m = Math.min(n, i, points.length - 1 - i)
    if (m === 0) return [x, y, press]
    let sx = 0, sy = 0, sum = 0
    for (let j = -m; j <= m; j++) { const p = points[i + j], w = 1 - Math.abs(j) / (m + 1); if (p !== undefined) { sx += p[0] * w; sy += p[1] * w; sum += w } }
    return [sx / sum, sy / sum, press]
  })
  return eased_.filter((_, i) => i % 3 === 0 || i === eased_.length - 1)
}

/** Strokes that are painted together. */
export class Strokes {
  private corners = new Float32Array(1 << 13)
  private order = new Uint32Array(1 << 12)
  private used = 0
  private indices = 0
  private readonly given: number[] = []
  private count = 0

  get empty(): boolean { return this.indices === 0 }
  get vertices(): Float32Array { return this.corners.subarray(0, this.used * 6) }
  get triangles(): Uint32Array { return this.order.subarray(0, this.indices) }
  /** What the shader knows of each stroke: `TEXELS` of four numbers, in rows of `width`. */
  get parameters(): { readonly data: Float32Array; readonly width: number; readonly height: number } {
    const height = Math.max(1, Math.ceil(this.count / ROW)), data = new Float32Array(ROW * TEXELS * height * 4)
    data.set(this.given)
    return { data, width: ROW * TEXELS, height }
  }

  private room(vertices: number, indices: number): void {
    const need = (this.used + vertices) * 6
    if (need > this.corners.length) { const more = new Float32Array(Math.max(this.corners.length * 2, need)); more.set(this.corners); this.corners = more }
    if (this.indices + indices > this.order.length) { const more = new Uint32Array(Math.max(this.order.length * 2, this.indices + indices)); more.set(this.order); this.order = more }
  }

  private corner(x: number, y: number, s: number, d: number, half: number, id: number): void {
    this.corners.set([x, y, s, d, half, id], this.used++ * 6)
  }

  private slice(from: number): void {
    this.order.set([from, from + 1, from + 2, from + 1, from + 3, from + 2], this.indices)
    this.indices += 6
  }

  private stroke(length: number, o: Omit<Ink, 'w'>, kind: number, head = 0, tail = 0): number {
    const c = o.col ?? SOOT, [t0, t1] = o.t ?? [0, 1], [dry0, dry1] = o.dry ?? [0, 0.3], [in_, out] = o.fade ?? [0, 0]
    this.given.push(
      length, o.seed ?? (this.count * 7.3137) % 97, o.dens ?? 2.6, o.wet ?? 0.5,
      dry0, dry1, o.side ?? 0, o.sharp ?? 1.4,
      c[0], c[1], c[2], o.grain ?? 0.35,
      t0, t1, o.halo ?? 0, o.bristle ?? 0.55,
      in_, out, o.rim ?? 0.25, kind,
      head, tail, o.rock ?? 0, o.clip ?? 0)
    return this.count++
  }

  add(points: readonly Point[], o: Ink): this {
    const step = clamp(o.w * 0.3, 1.2, 7), line = smoothLine(points, step), { length, along } = line
    if (length < 0.5) return this
    const shape = o.shape ?? 'brush', flat = shape === 'flat' || shape === 'leaf', first = line.points[0], end = line.points.at(-1)
    if (first === undefined || end === undefined) return this
    const n = Math.max(3, Math.ceil(length / step) + 1), wet = o.wet ?? 0.5
    const id = this.stroke(length, o, KIND[o.kind ?? 'line'],
      flat ? 0 : Math.min(length * 0.45, o.w * first[2] * (o.head ?? 0.9)), shape === 'brush' ? Math.min(length * 0.45, o.w * end[2] * (o.tail ?? 0.7)) : 0)
    const margin = 2.5 + Math.min(10, o.w * 0.22) * wet + ((o.halo ?? 0) > 0 ? 2 : 0) + (o.kind === 'stream' ? 4 : 0)
    const at: (readonly [number, number, number, number])[] = []
    let j = 0
    for (let k = 0; k <= n; k++) {
      const s = length * k / n
      while (j < along.length - 2 && (along[j + 1] ?? length) < s) j++
      const from = along[j] ?? 0, f = clamp((s - from) / Math.max(1e-6, (along[j + 1] ?? length) - from)), a = line.points[j] ?? first, b = line.points[j + 1] ?? end
      let half = o.w * lerp(a[2], b[2], f)
      if (shape === 'tip') half *= Math.max(0, 1 - s / length) ** (o.taper ?? 0.7)
      if (shape === 'leaf') half *= Math.sin(Math.PI * clamp(s / length, 0.001, 0.999)) ** (o.taper ?? 0.7)
      at.push([lerp(a[0], b[0], f), lerp(a[1], b[1], f), Math.max(0, half), s])
    }
    this.room(at.length * 2, at.length * 6)
    for (const [k, [x, y, half, s]] of at.entries()) {
      const p = at[Math.max(0, k - 1)] ?? first, q = at[Math.min(at.length - 1, k + 1)] ?? end, long = Math.hypot(q[0] - p[0], q[1] - p[1]) || 1
      const tx = (q[0] - p[0]) / long, ty = (q[1] - p[1]) / long
      // The first and the last slice reach past the end, so that a wet end has room.
      const over = k === 0 ? -margin : k === at.length - 1 ? margin : 0, cx = x + tx * over, cy = y + ty * over, reach = half + margin
      if (k < at.length - 1) this.slice(this.used)
      this.corner(cx - ty * reach, cy + tx * reach, s + over, reach, half, id)
      this.corner(cx + ty * reach, cy - tx * reach, s + over, -reach, half, id)
    }
    return this
  }

  /** A wash that hangs from a line like a curtain and thins out below. `depth` is asked along it, from 0 to 1. */
  curtain(line: readonly Pair[], depth: (at: number) => number, o: Omit<Ink, 'w'>): this {
    const step = Math.max(1, Math.floor(line.length / 60)), points = line.filter((_, i) => i % step === 0 || i === line.length - 1)
    let length = 0
    const id = this.count
    this.room(points.length * 2, points.length * 6)
    for (const [k, [x, y]] of points.entries()) {
      const before = points[k - 1]
      if (before !== undefined) length += Math.hypot(x - before[0], y - before[1])
      const deep = depth(k / Math.max(1, points.length - 1)), half = deep / 2
      if (k < points.length - 1) this.slice(this.used)
      this.corner(x, y - 7, length, -half - 7, half, id)
      this.corner(x, y + deep, length, half, half, id)
    }
    this.stroke(length, { side: -1, wet: 1, ...o }, KIND.wash)
    return this
  }

  drop(x: number, y: number, r: number, o: Drop): this {
    const reach = r * (o.reach ?? 1.9) + 2, c = Math.cos(o.turn ?? 0), s = Math.sin(o.turn ?? 0), sx = o.sx ?? 1, sy = o.sy ?? 1
    const id = this.stroke(r, o, o.soft === true ? 5 : 4)
    this.room(4, 6)
    this.slice(this.used)
    for (const [gx, gy] of [[-reach, -reach], [reach, -reach], [-reach, reach], [reach, reach]] as const) {
      this.corner(x + gx * c * sx - gy * s * sy, y + gx * s * sx + gy * c * sy, gx, gy, r, id)
    }
    return this
  }
}
