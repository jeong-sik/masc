/**
 * The dry painting: every thing on it once, in the order in which they lie over each other.
 *
 * A thing is painted when it is new or has changed, one after another and only as much as one frame has room for. What
 * nothing changed in stays as it is. Only the part of the sheet where something happened is put together again.
 */

import type { Rgb } from '../kit/colour'
import type { Target } from '../kit/gpu'
import { Strokes, type Point } from './brush'
import type { Area, Art, Easel, Mesh, Painted } from './easel'
import { COPY_FS, SCROLL_FS, SEAL_FS, SHAPE_VS, SQUARE_VS, TEAR_FS, VEIL_FS } from './live-shaders'
import { stoneOf, type Stone } from './seal'

interface Common {
  readonly key: string
  /** Painted again when this changes. */
  readonly look: string
  readonly area: Area
  /** Bare paper laid under it first: triangles, with how thick it is at each corner. */
  readonly veil?: readonly number[]
}
export type Item = Common & (
  | { readonly kind: 'picture'; readonly paint: () => Art; readonly fine?: number; readonly takes?: number }
  | { readonly kind: 'water'; readonly points: readonly Point[]; readonly width: number; readonly pigment: Rgb; readonly dry: number; /** So far apart only drops of it fell. 0 where it runs. */ readonly drops: number }
  | { readonly kind: 'scroll'; readonly roll: number }
  | { readonly kind: 'seal'; readonly stone: Stone; readonly ink: Rgb }
  /** The paper is torn across `turn`, so far to each side of the middle. */
  | { readonly kind: 'tear'; readonly turn: number; readonly long: number }
  /** Nothing but its veil: a wisp of mist, so that words can be read over water. */
  | { readonly kind: 'mist' }
)

interface Placed { item: Item; reach: Area; made: Painted | Mesh | null; veil: { readonly array: WebGLVertexArrayObject; readonly buffer: WebGLBuffer; readonly count: number } | null; paintedAs: string; shownAt: number; weight: number; goal: number; leaving: boolean }

/** Painting stops for this frame after so long. */
const ROOM_MS = 18
const ROOM_AGAIN_MS = 45
const WRITES_MS = 900
const FADES_MS = 220

const join = (a: Area | null, b: Area): Area => {
  if (a === null) return b
  const x = Math.min(a.x, b.x), y = Math.min(a.y, b.y)
  return { x, y, w: Math.max(a.x + a.w, b.x + b.w) - x, h: Math.max(a.y + a.h, b.y + b.h) - y }
}
/** Where it can change the sheet: a scroll throws a shadow, and a veil may be wider than what lies on it. */
function reachOf({ kind, area, veil }: Item): Area {
  const { x, y, w, h } = area
  if (kind === 'scroll') return { x: x - 30, y: y - 30, w: w + 70, h: h + 90 }
  let [x0, y0, x1, y1] = [x, y, x + w, y + h]
  if (veil !== undefined) for (let i = 0; i < veil.length; i += 3) {
    const vx = veil[i] ?? x, vy = veil[i + 1] ?? y
    x0 = Math.min(x0, vx); x1 = Math.max(x1, vx); y0 = Math.min(y0, vy); y1 = Math.max(y1, vy)
  }
  return { x: x0, y: y0, w: x1 - x0, h: y1 - y0 }
}
/** Two pixels are allowed for the rounding of what is wiped. */
const meet = (a: Area, b: Area) => a.x < b.x + b.w + 2 && b.x < a.x + a.w + 2 && a.y < b.y + b.h + 2 && b.y < a.y + a.h + 2

export type Board = ReturnType<typeof boardOn>

export function boardOn(easel: Easel) {
  const { gl, gpu, use, blend } = easel
  const { show } = easel, copy = easel.program(SQUARE_VS, COPY_FS), veilP = easel.program(SHAPE_VS, VEIL_FS), scrollP = easel.program(SQUARE_VS, SCROLL_FS), sealP = easel.program(SQUARE_VS, SEAL_FS), tearP = easel.program(SQUARE_VS, TEAR_FS)
  const cuts = new Map<Stone, WebGLTexture>()
  let sheet: Target | null = null, size = { w: 1, h: 1, dpr: 1 }, dirty: Area | null = null, last = 0
  let placed = new Map<string, Placed>(), order: readonly Placed[] = [], gone: Placed[] = []

  const touch = (area: Area) => { dirty = join(dirty, { x: area.x - 1, y: area.y - 1, w: area.w + 2, h: area.h + 2 }) }
  const free = (p: Placed) => {
    if (p.made !== null) { if ('free' in p.made) p.made.free(); else easel.drop(p.made) }
    p.made = null
    if (p.veil !== null) { gl.deleteVertexArray(p.veil.array); gl.deleteBuffer(p.veil.buffer) }
    p.veil = null
  }

  function veilOf(corners: readonly number[]): Placed['veil'] {
    const array = gl.createVertexArray(), buffer = gl.createBuffer()
    gl.bindVertexArray(array)
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer)
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(corners), gl.STATIC_DRAW)
    gl.enableVertexAttribArray(0)
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0)
    return { array, buffer, count: corners.length / 3 }
  }

  function make(p: Placed, now: number): void {
    const { item } = p, old = p.made
    if (old !== null) gone.push({ ...p, veil: null, leaving: true, goal: 0 })
    let made: Placed['made'] = null
    if (item.kind === 'picture') made = easel.paint(item.area, item.paint(), item.fine)
    else if (item.kind === 'water') made = easel.mesh(new Strokes().add(item.points, { w: item.width / 2, kind: 'stream', dens: 1, wet: 0.8, dry: [0, item.dry], head: 0.6, tail: 0.8, bristle: 0.7, rim: 0, grain: 0.5, seed: item.key.length * 7.7 }))
    if (p.veil !== null) { gl.deleteVertexArray(p.veil.array); gl.deleteBuffer(p.veil.buffer) }
    p.veil = item.veil === undefined ? null : veilOf(item.veil)
    p.made = made
    p.paintedAs = item.look
    p.shownAt = now
    if (old === null) p.weight = p.goal
    touch(p.reach)
  }

  const stage = () => [0, 0, size.w, size.h] as const
  /** How far a thing is written, 0 to 1. */
  const written = (p: Placed, now: number) => Math.min(1, (now - p.shownAt) / (p.item.kind === 'picture' ? p.item.takes ?? WRITES_MS : WRITES_MS))

  function lay(p: Placed, now: number): void {
    const { item, made } = p, common = { uView: stage(), uStage: [size.w, size.h], uNoise: easel.noise, uSheet: easel.sheet?.texture ?? easel.nothing, uPaper: easel.paper?.texture ?? easel.nothing }, part = written(p, now)
    const { x, y, w, h } = item.area
    if (p.veil !== null) {
      blend('over')
      use(veilP, common)
      gl.bindVertexArray(p.veil.array)
      gl.drawArrays(gl.TRIANGLES, 0, p.veil.count)
    }
    if (item.kind === 'scroll') {
      const open = part * part * (3 - 2 * part), long = h * open
      blend('over')
      use(scrollP, { ...common, uBox: [x - 30, y - 30, w + 70, long + 90], uRect: [x, y, w, long], uRoll: item.roll })
      gpu.quad()
      return
    }
    if (item.kind === 'tear') {
      blend('over')
      use(tearP, { ...common, uBox: [x, y, w, h], uTurn: item.turn, uLong: item.long * Math.min(1, part * 2.5), uSeed: item.key.length * 3.7 + x % 7, uOn: p.weight })
      gpu.quad()
      return
    }
    blend('glaze')
    if (item.kind === 'seal') {
      use(sealP, { ...common, uCut: cutOf(item.stone), uInk: item.ink, uBox: [x, y, w, h], uOn: Math.min(1, part * 3) * Math.max(0.35, p.weight) })
      gpu.quad()
    } else if (made !== null && 'draw' in made) {
      if (item.kind !== 'water') return
      use(easel.stroke, { ...common, uPar: made.parameters, uMode: 3, uDrops: item.drops, uRocks: 0, uPx: 1 / size.dpr, uOn: p.weight, uTint: item.pigment, uRun: [part >= 1 ? 1e5 : part * item.points.length * 260, -1000], uFront: easel.nothing, uMist: [0, 1] })
      made.draw()
    } else if (made !== null) {
      use(show, { ...common, uT: made.texture, uBox: [x, y, w, h], uNow: p.leaving ? 1 : part, uOn: p.weight })
      gpu.quad()
    }
  }

  function cutOf(which: Stone): WebGLTexture {
    const known = cuts.get(which)
    if (known !== undefined) return known
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true)
    const stone = gpu.picture(stoneOf(which))
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false)
    gl.generateMipmap(gl.TEXTURE_2D)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR)
    cuts.set(which, stone)
    return stone
  }

  const scissor = (area: Area) => {
    const k = size.dpr, x = Math.floor(area.x * k), y = Math.floor((size.h - area.y - area.h) * k)
    gl.scissor(x, y, Math.ceil(area.w * k) + 1, Math.ceil(area.h * k) + 1)
  }

  return {
    resize(w: number, h: number, dpr: number) {
      gpu.drop(sheet)
      sheet = gpu.target(Math.round(w * dpr), Math.round(h * dpr), false)
      size = { w, h, dpr }
      dirty = { x: 0, y: 0, w, h }
    },
    /** Paints everything anew the next time: the sheet is another one. */
    forget() { for (const p of placed.values()) p.paintedAs = '' },
    set(items: readonly Item[], now: number) {
      const next = new Map<string, Placed>()
      for (const item of items) {
        const was = placed.get(item.key)
        if (was === undefined) { next.set(item.key, { item, reach: reachOf(item), made: null, veil: null, paintedAs: '', shownAt: now, weight: 1, goal: 1, leaving: false }); continue }
        const { x, y } = was.item.area, reach = reachOf(item)
        if (was.paintedAs === item.look && (x !== item.area.x || y !== item.area.y)) { touch(was.reach); touch(reach) }
        // What is painted anew also changes where it was.
        else if (was.paintedAs !== item.look) touch(was.reach)
        was.item = item
        was.reach = reach
        next.set(item.key, was)
      }
      for (const [key, p] of placed) if (!next.has(key)) { touch(p.reach); if (p.made === null) free(p); else gone.push({ ...p, leaving: true, goal: 0 }) }
      placed = next
      order = [...next.values()]
    },
    /** Thins each thing with water, or not. */
    weigh(of: (key: string) => number, sudden: boolean) {
      for (const p of order) {
        const goal = of(p.item.key)
        if (p.goal === goal) continue
        p.goal = goal
        if (sudden && p.weight !== goal) { p.weight = goal; touch(p.reach) }
      }
    },
    /** Paints for a while, and lets what is wet run on. True while there is more to do. */
    step(now: number, still: boolean, hurry: boolean): boolean {
      const from = performance.now(), room = hurry ? ROOM_AGAIN_MS : ROOM_MS, step = Math.min(100, Math.max(0, now - last)) / FADES_MS
      last = now
      let waits = false, moves = false
      if (easel.paper !== null) for (const p of order) {
        if (p.paintedAs === p.item.look) continue
        if (performance.now() - from > room) { waits = true; break }
        make(p, hurry ? -WRITES_MS * 4 : now)
      }
      for (const p of [...order, ...gone]) {
        if (p.paintedAs === '' && !p.leaving) continue
        if (p.weight !== p.goal) {
          p.weight = still ? p.goal : p.weight + Math.sign(p.goal - p.weight) * Math.min(step, Math.abs(p.goal - p.weight))
          touch(p.reach)
          moves ||= p.weight !== p.goal
        }
        if (still && written(p, now) < 1) { p.shownAt = -1e6; touch(p.reach) }
        const ago = now - p.shownAt
        if (ago < WRITES_MS * 2 + 100 && !p.leaving) { touch(p.reach); moves ||= written(p, now) < 1 }
      }
      for (const p of gone) if (p.weight <= 0) free(p)
      gone = gone.filter((p) => p.made !== null || p.veil !== null)
      return waits || (moves && !still)
    },
    /** Puts together what changed, and says where that was. */
    compose(now: number): Area | null {
      if (dirty === null || sheet === null || easel.sheet === null) return null
      const area = dirty
      dirty = null
      gpu.into(sheet)
      gl.enable(gl.SCISSOR_TEST)
      scissor(area)
      blend('none')
      use(copy, { uT: easel.sheet.texture, uView: stage(), uBox: stage(), uStage: [size.w, size.h] })
      gpu.quad()
      for (const p of gone) if (meet(p.reach, area)) lay(p, now)
      for (const p of order) if (p.paintedAs !== '' && meet(p.reach, area)) lay(p, now)
      gl.disable(gl.SCISSOR_TEST)
      return area
    },
    /** Brings a part of the sheet onto the screen. */
    copyTo(area: Area) {
      if (sheet === null) return
      gpu.into(null)
      gl.enable(gl.SCISSOR_TEST)
      scissor(area)
      blend('none')
      use(copy, { uT: sheet.texture, uView: stage(), uBox: stage(), uStage: [size.w, size.h] })
      gpu.quad()
      gl.disable(gl.SCISSOR_TEST)
    },
    /** The water of a flow, for a delivery on its way. */
    water(key: string): { readonly item: Item & { readonly kind: 'water' }; readonly mesh: Mesh } | null {
      const p = placed.get(`w ${key}`)
      return p !== undefined && p.item.kind === 'water' && p.made !== null && 'draw' in p.made ? { item: p.item, mesh: p.made } : null
    },
    weightOf: (key: string) => placed.get(key)?.weight ?? 1,
    touch,
  }
}
