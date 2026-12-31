/** Mother-of-pearl as it is cut for a lacquer box: pale silver, with rose and green where the light bends in it.
 *
 * Every piece is sawn from another part of the shell and lies at its own angle, so that two neighbours never shine
 * alike. A stem is a ribbon of short pieces laid end to end. */
import { disk, font } from '../kit/canvas-words'
import type { Point } from '../kit/rail'
import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'

type Pen = CanvasRenderingContext2D
export const lacquer = '#140b0f', ivory = '#fbf1dd', gilt = '#e2b56f', amber = '#e59a3c'
export const fine = font('look-najeon-text, serif', 680)
export const sign = font('look-najeon-text, serif', 900)

/** What a flow's own shell leans to. It stays shell: the hue is in the shimmer, never in the whole piece. */
const leanings = [158, 338, 268, 208, 40, 186, 312, 92]
export const leaning = (tint: number) => leanings[tint % leanings.length] ?? 158
export const mother = (tint: number) => `hsl(${leaning(tint)} 52% 82%)`

const SIDE = 384
/** One large shell: colour bends in wide waves, and fine lines of growth run through it. */
function wholeShell() {
  const { canvas, context: c } = sheet(SIDE, SIDE)
  const pixels = c.createImageData(SIDE, SIDE), turn = 2 * Math.PI / SIDE
  for (let y = 0; y < SIDE; y++) for (let x = 0; x < SIDE; x++) {
    const u = x * turn, v = y * turn
    const bent = Math.sin(2 * u + 1.3 * Math.sin(v)) + 0.8 * Math.sin(3 * v + 1.7 * Math.sin(2 * u)) + 0.5 * Math.sin(5 * u - 2 * v)
    const growth = Math.sin(46 * v + 3 * Math.sin(2 * u) + 2 * bent)
    const film = 0.42 * bent + 0.05 * growth
    const glint = 0.5 + 0.5 * Math.sin(3 * u + 2 * v + 2.2 * bent)
    const at = (y * SIDE + x) * 4
    for (const [k, shift] of [0, 0.36, 0.68].entries()) {
      const colour = 0.5 + 0.5 * Math.cos(2 * Math.PI * (film + shift))
      pixels.data[at + k] = 255 * Math.min(1, 0.53 + 0.19 * glint + 0.21 * colour + 0.035 * growth)
    }
    pixels.data[at + 3] = 255
  }
  c.putImageData(pixels, 0, 0)
  return canvas
}

let shell: OffscreenCanvas | null = null
/** Fills a piece from its own part of the shell, at its own angle. */
export function inlay(c: Pen, piece: Path2D, seed: number, hue: number, size: number) {
  shell ??= wholeShell()
  const pattern = c.createPattern(shell, 'repeat')
  if (!pattern) return
  const own = (n: number) => { const f = Math.sin(seed * 12.9898 + n * 78.233) * 43758.5453; return f - Math.floor(f) }
  pattern.setTransform(new DOMMatrix().rotate(own(1) * 360).scale(size).translate(own(2) * SIDE, own(3) * SIDE))
  c.fillStyle = pattern
  c.fill(piece)
  c.save()
  c.globalCompositeOperation = 'soft-light'
  c.fillStyle = `hsl(${hue} 70% ${40 + own(4) * 45}%)`
  c.fill(piece)
  c.restore()
}

/** The shell of a ribbon `far` pixels along it. Its colour turns slowly: pieces that differ much would read as the
 * rings of a worm. `light` is where the light stands, -1 to 1. */
export function toneOf(far: number, hue: number, light: number) {
  const slow = far / 88 + light * 1.6, green = 0.5 + 0.5 * Math.sin(slow), bright = 0.5 + 0.5 * Math.sin(slow * 1.7 + 1)
  return `hsl(${hue + 46 * Math.sin(slow * 0.8)} ${16 + 30 * green}% ${74 + 14 * bright}%)`
}

const PIECE = 7
/** So many steps lie between two joints. */
const JOINT = 6
/** Points at equal steps along a way. */
export function stepsAlong(way: readonly Point[], step: number): Point[] {
  const first = way[0]
  if (!first) return []
  const steps = [first]
  let left = step
  for (let i = 1; i < way.length; i++) {
    let from = way[i - 1]
    const to = way[i]
    if (!from || !to) continue
    let length = Math.hypot(to.x - from.x, to.y - from.y)
    while (length >= left && length > 0) {
      const t = left / length
      from = { x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t }
      steps.push(from)
      length -= left
      left = step
    }
    left -= length
  }
  return steps
}

export interface Ribbon { readonly hue: number; readonly light: number; readonly seed: number; readonly live: boolean }
/** One smooth band with a hair of lacquer where two strips meet. Where nothing runs, only every other strip is left. */
export function ribbon(c: Pen, way: readonly Point[], wide: (part: number) => number, { hue, light, seed, live }: Ribbon) {
  const steps = stepsAlong(way, PIECE), end = way.at(-1)
  if (end) steps.push(end)
  const edges = steps.map((at, i) => {
    const before = steps[i - 1] ?? at, after = steps[i + 1] ?? at
    const dx = after.x - before.x, dy = after.y - before.y, long = Math.hypot(dx, dy) || 1
    const w = wide(i / Math.max(1, steps.length - 1)) / 2
    return { x: at.x, y: at.y, nx: -dy / long * w, ny: dx / long * w }
  })
  for (let i = 0; i + 1 < edges.length; i++) {
    const a = edges[i], b = edges[i + 1]
    if (!a || !b || (!live && Math.floor(i / 2) % 2)) continue
    c.beginPath()
    c.moveTo(a.x + a.nx, a.y + a.ny)
    c.lineTo(b.x + b.nx, b.y + b.ny)
    c.lineTo(b.x - b.nx, b.y - b.ny)
    c.lineTo(a.x - a.nx, a.y - a.ny)
    c.closePath()
    c.fillStyle = c.strokeStyle = live ? toneOf(seed * 31 + i * PIECE, hue, light) : '#75625f'
    c.lineWidth = 0.6
    c.fill()
    if (live) c.stroke()
  }
  if (!live) return
  c.strokeStyle = '#140b0f8c'
  c.lineWidth = 0.7
  for (let i = JOINT; i < edges.length - 1; i += JOINT) {
    const at = edges[i]
    if (!at) continue
    c.beginPath()
    c.moveTo(at.x + at.nx, at.y + at.ny)
    c.lineTo(at.x - at.nx, at.y - at.ny)
    c.stroke()
  }
}

export function pearl(c: Pen, x: number, y: number, r: number, colour: string) {
  const g = c.createRadialGradient(x - r * 0.4, y - r * 0.5, 0, x, y, r)
  g.addColorStop(0, '#ffffff')
  g.addColorStop(0.45, colour)
  g.addColorStop(1, '#8d7f8e')
  disk(c, x, y, r, g)
}

/** A leaf of the scroll on a short stalk: one broad piece with a soft tip. It points along `turn`. */
export function leaf(c: Pen, x: number, y: number, turn: number, size: number, hue: number, seed: number, bend: 1 | -1) {
  const piece = new Path2D()
  piece.moveTo(0.24, 0)
  piece.bezierCurveTo(0.34, -0.3, 0.66, -0.42, 0.9, -0.3)
  piece.bezierCurveTo(1.02, -0.24, 1.14, -0.2, 1.26, -0.24)
  piece.bezierCurveTo(1.18, -0.02, 1, 0.2, 0.74, 0.24)
  piece.bezierCurveTo(0.54, 0.27, 0.34, 0.18, 0.24, 0)
  piece.closePath()
  c.save()
  c.translate(x, y)
  c.rotate(turn)
  c.scale(size, size * bend)
  c.beginPath()
  c.moveTo(0, 0)
  c.quadraticCurveTo(0.14, 0.03, 0.27, -0.01)
  c.lineWidth = 0.08
  c.strokeStyle = toneOf(seed * 53, hue, 0)
  c.stroke()
  inlay(c, piece, seed, hue, 0.018)
  c.restore()
}

/** Half of a petal's edge: from its foot over a shoulder to its tip. */
type Edge = readonly [number, number, number, number]
interface Petal { readonly foot: number; readonly tip: readonly [number, number]; readonly outer: Edge; readonly inner: Edge }
/** The right half of a peony seen from the side, from the back petals to the front one. Its height is 1. Broad, round
 * and overlapping: thin bent petals would be legs. */
const PETALS: readonly Petal[] = [
  { foot: -0.1, tip: [0.42, -1], outer: [0.56, -0.28, 0.74, -0.66], inner: [-0.08, -0.4, 0.06, -0.76] },
  { foot: -0.08, tip: [0.84, -0.72], outer: [0.62, -0.08, 0.96, -0.36], inner: [0.1, -0.44, 0.4, -0.66] },
  { foot: -0.02, tip: [0.94, -0.3], outer: [0.34, 0.1, 0.78, 0.06], inner: [0.24, -0.4, 0.6, -0.42] },
]
/** In front of them, one cupped petal over the middle. */
const FRONT = 'M0 .03C.22 .02 .44 -.14 .46 -.36C.47 -.5 .36 -.6 .24 -.56C.14 -.66 -.14 -.66 -.24 -.56C-.36 -.6 -.47 -.5 -.46 -.36C-.44 -.14 -.22 .02 0 .03Z'

function side({ foot, tip: [tx, ty], outer, inner }: Petal, mirror: 1 | -1) {
  const piece = new Path2D()
  piece.moveTo(mirror * 0.03, foot)
  piece.bezierCurveTo(mirror * outer[0], outer[1], mirror * outer[2], outer[3], mirror * tx, ty)
  piece.bezierCurveTo(mirror * inner[2], inner[3], mirror * inner[0], inner[1], mirror * 0.03, foot)
  piece.closePath()
  return piece
}

/** A few whole petals with lines engraved along them, and the seed pod between. */
function peony(hue: number) {
  const canvas = document.createElement('canvas'), high = 420
  canvas.width = high * 2
  canvas.height = high * 1.2
  const c = canvas.getContext('2d')
  if (!c) return canvas
  c.translate(high, high * 1.06)
  c.scale(high, high)
  let seed = hue
  for (const petal of PETALS) for (const mirror of [1, -1] as const) {
    const piece = side(petal, mirror)
    c.lineWidth = 0.026
    c.lineJoin = 'round'
    c.strokeStyle = lacquer
    c.stroke(piece)
    inlay(c, piece, seed++, hue, 0.0036)
    c.save()
    c.clip(piece)
    c.lineWidth = 0.007
    c.strokeStyle = '#1c0f1485'
    const { foot, tip, outer, inner } = petal
    for (const t of [0.35, 0.65]) {
      const mix = (i: 0 | 1 | 2 | 3) => inner[i] + (outer[i] - inner[i]) * t
      c.beginPath()
      c.moveTo(mirror * 0.05, foot)
      // Engraved from the foot to two thirds of the petal. Its rim stays whole.
      c.quadraticCurveTo(mirror * mix(0) * 0.9, mix(1), mirror * (mix(2) * 0.7 + tip[0] * 0.1), mix(3) * 0.7 + tip[1] * 0.1)
      c.stroke()
    }
    c.restore()
  }
  const heart = new Path2D('M0 -.3C.26 -.44 .24 -.8 0 -1.02C-.24 -.8 -.26 -.44 0 -.3Z'), front = new Path2D(FRONT)
  for (const [piece, lean] of [[heart, 30], [front, 0]] as const) {
    c.lineWidth = 0.026
    c.strokeStyle = lacquer
    c.stroke(piece)
    inlay(c, piece, seed++, hue + lean, 0.0036)
  }
  c.lineWidth = 0.007
  c.strokeStyle = '#1c0f1470'
  for (const x of [-0.2, 0, 0.2]) {
    c.beginPath()
    c.moveTo(x * 0.3, -0.04)
    c.quadraticCurveTo(x * 1.1, -0.2, x, -0.42 - (x === 0 ? 0.06 : 0))
    c.stroke()
  }
  return canvas
}

/** Draws a peony whose foot is at x,y and that stands `high` pixels, leaning by `lean`. */
export function peonies() {
  const cut = new Map<number, HTMLCanvasElement>()
  return (c: Pen, x: number, y: number, high: number, lean: number, tint: number, light: number) => {
    const hue = leaning(tint)
    let image = cut.get(hue)
    if (!image) { image = peony(hue); cut.set(hue, image) }
    c.save()
    c.translate(x, y)
    c.rotate(lean)
    c.drawImage(image, -high, -high * 1.06, high * 2, high * 1.2)
    c.globalCompositeOperation = 'soft-light'
    const beam = c.createRadialGradient(light * high * 0.4, -high * 0.7, 0, 0, -high * 0.5, high)
    beam.addColorStop(0, '#ffffff70')
    beam.addColorStop(0.6, '#ffffff14')
    beam.addColorStop(1, '#ffffff00')
    c.beginPath()
    c.arc(0, -high * 0.5, high, 0, 2 * Math.PI)
    c.fillStyle = beam
    c.fill()
    c.restore()
  }
}

/** A seed that is the same for a flow each time it is drawn. */
export const seedOf = (key: string) => Math.floor(randomOf(key)() * 1000)
