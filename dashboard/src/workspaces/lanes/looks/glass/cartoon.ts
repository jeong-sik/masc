/** The glazier's cartoon: how the window is cut into pieces of glass, and where the lead runs. */

import { oklch, type Oklch } from '../kit/colour'
import { randomOf } from '../kit/seeds'
import { sheet, type Sheet } from '../kit/sheets'
import { tintOf } from './tints'
import { EDGE_GLASS, glowOf, type Glow, type Pane, type WindowPlan } from './window'

/** Room around the window for the edge of its lead. */
export const MARGIN = 6
const JEWEL = 15

type Point = readonly [x: number, y: number]
interface Piece {
  readonly outline: readonly Point[]
  readonly colour: Oklch
  /** Direction of the pull, thickness, and which part of the sheet it was cut from. */
  readonly cut: readonly [number, number, number]
}

const box = (x0: number, y0: number, x1: number, y1: number): readonly Point[] => [[x0, y0], [x1, y0], [x1, y1], [x0, y1]]

function paneRows(pane: Pane, plan: WindowPlan): { readonly y0: number; readonly y1: number; readonly above: number[] } {
  const { y, h, number } = pane
  const half = Math.max(number.size * 0.5, pane.word.lines.length * pane.word.size * 0.57) + 6
  if (h <= 74) return { y0: y, y1: y + h, above: [] }
  const y0 = Math.max(y, pane.cy - half), above: number[] = []
  const top = y === 0 ? plan.rose.y - plan.rose.r * 0.62 : y
  if (y === 0) above.push(-4)
  const rows = Math.max(1, Math.round((y0 - top) / 62))
  for (let i = 0; i < rows; i++) above.push(top + (y0 - top) * i / rows)
  return { y0, y1: Math.min(y + h, pane.cy + half), above }
}

/** What stands behind the glass makes its colour: the evening sky, mist, night, or a shutter. */
const BEHIND: Readonly<Record<Glow, (colour: Oklch) => Oklch>> = {
  lit: (colour) => colour,
  unknown: ([l, c, h]) => [l * 0.5 + 0.2, c * 0.22, h],
  quiet: ([l, c, h]) => [l * 0.62, c * 0.5, h],
  off: ([l, , h]) => [0.13 + l * 0.08, 0.012, h],
}

/** The large piece of a pane in small diamonds: glass that somebody else had cut. */
function diamonds(x0: number, y0: number, x1: number, y1: number, add: (outline: readonly Point[], l: number) => void, r: () => number): void {
  const lines = Math.max(2, Math.round((y1 - y0) / 17)), h = (y1 - y0) / lines, count = Math.round((x1 - x0) / (h * 1.5)), w = (x1 - x0) / count
  add(box(x0, y0, x1, y1), 0)
  for (let line = 0; line <= lines; line++) for (let i = 0; i <= count; i++) {
    const x = x0 + (i + (line % 2) / 2) * w, y = y0 + line * h, cut = (at: Point): Point => [Math.min(x1, Math.max(x0, at[0])), Math.min(y1, Math.max(y0, at[1]))]
    if (x < x1 + 1) add([cut([x, y - h]), cut([x + w / 2, y]), cut([x, y + h]), cut([x - w / 2, y])], (r() - 0.5) * 0.13)
  }
}

function piecesOf(plan: WindowPlan): Piece[] {
  const out: Piece[] = [], left = JEWEL, right = plan.w - EDGE_GLASS
  for (const pane of plan.panes) {
    const r = randomOf(pane.flow.id), [light, chroma, hue] = tintOf(pane.flow.tint).glass
    const add = (outline: readonly Point[], l: number, c: number, h: number) => { out.push({ outline, colour: BEHIND[pane.glow]([light + l, chroma * c, hue + h]), cut: [r(), r(), r()] }) }
    const strip = (a: number, b: number, count: number) => {
      let x = left, skew = 0
      for (let i = 1; i <= count; i++) {
        const next = i === count ? right : left + (right - left) * (i + (r() - 0.5) * 0.55) / count, lean = i === count ? 0 : (r() - 0.5) * 40
        add([[x + skew, a], [next + lean, a], [next, b], [x, b]], -0.08 + r() * 0.3, 0.95, (r() - 0.5) * 44)
        x = next
        skew = lean
      }
    }
    const { y0, y1, above } = paneRows(pane, plan), across = plan.w / 300
    above.forEach((a, i) => strip(a, above[i + 1] ?? y0, Math.max(3, Math.round((pane.y === 0 ? 4 + i % 2 : 5 + (i * 2) % 3) * across))))
    if (y1 < pane.y + pane.h - 1) strip(y1, pane.y + pane.h, Math.round(5 * across))
    // Two lines of words reach down to where the lead leans in.
    const lean = (8 + r() * 9) * (pane.word.lines.length === 1 ? 1 : 0.6)
    if (pane.flow.owner === 'other') diamonds(left, y0, right, y1, (outline, l) => { add(outline, l, 1, 0) }, r)
    else {
      add([[left, y0], [pane.cut + lean, y0], [pane.cut - lean, y1], [left, y1]], 0, 1, -8)
      add([[pane.cut + lean, y0], [right, y0], [right, y1], [pane.cut - lean, y1]], -0.04, 1.05, 6)
    }
    const edges = Math.max(1, Math.round(pane.h / 40))
    for (let i = 0; i < edges; i++) add(box(right, pane.y + pane.h * i / edges, plan.w + 2, pane.y + pane.h * (i + 1) / edges), 0.26, 0.95, 4 + r() * 12)
  }
  return [...out, ...footPieces(plan), ...jewels(plan)]
}

function footPieces(plan: WindowPlan): Piece[] {
  const night: Oklch = [0.24, 0.035, 300], { foot } = plan
  if (foot === null) return plan.panes.length === 0 ? lattice(plan) : []
  const r = randomOf('foot'), y = foot.y
  const out: Piece[] = plan.panes.length === 0 ? lattice(plan) : []
  out.push({ outline: box(JEWEL, y, plan.w + 2, y + foot.h), colour: night, cut: [0.5, 0.4, r()] })
  for (const q of foot.quarries) {
    const [l, c, h] = tintOf(q.flow.tint).glass, own = randomOf(q.flow.id), x = q.x + q.w / 2, m = y + q.y + q.h / 2
    out.push({
      outline: [[x, m - q.h / 2 + 1], [x + q.w / 2 - 1, m], [x, m + q.h / 2 - 1], [x - q.w / 2 + 1, m]],
      colour: BEHIND[q.kind === 'off' ? 'off' : q.kind === 'quiet' ? 'quiet' : glowOf(q.flow)]([l + 0.12, c, h]), cut: [own(), own() * 0.6, own()],
    })
  }
  return out
}

/** A window without a flow: plain quarries, and the night behind them. */
function lattice(plan: WindowPlan): Piece[] {
  const out: Piece[] = [], r = randomOf('lattice'), w = (plan.w - JEWEL - EDGE_GLASS) / 5, h = w * 1.35
  for (let row = -1; row * h / 2 < plan.h; row++) for (let column = 0; column <= 5; column++) {
    const x = JEWEL + (column + (row % 2 === 0 ? 0 : 0.5)) * w, y = row * h / 2
    out.push({ outline: [[x, y], [x + w / 2, y + h / 2], [x, y + h], [x - w / 2, y + h / 2]], colour: [0.26 + r() * 0.1, 0.05, 275 + r() * 50], cut: [r(), r(), r()] })
  }
  return out
}

const JEWEL_HUES = [18, 80, 252, 150, 330, 50, 200] as const
const hueAt = (i: number): number => JEWEL_HUES[i % JEWEL_HUES.length] ?? 0

function jewels(plan: WindowPlan): Piece[] {
  const out: Piece[] = [], r = randomOf('jewels'), lit = plan.panes.length > 0
  for (let y = plan.shoulder - 64, i = 0; y < plan.h; i++) {
    const h = 16 + r() * 17
    out.push({ outline: box(-2, y, JEWEL, y + h), colour: lit ? [0.66, 0.2, hueAt(i * 3)] : [0.3, 0.06, hueAt(i * 3)], cut: [r(), r(), r()] })
    y += h
  }
  return out
}

function rosePieces({ rose: { x, y, r: R }, panes }: WindowPlan): Piece[] {
  const out: Piece[] = [], r = randomOf('rose'), petals = 12, glow = panes.length > 0 ? 1 : 0.42
  const petal = (inner: number, outer: number, a0: number, a1: number): Point[] => {
    const middle = (a0 + a1) / 2, mx = x + Math.cos(middle) * outer, my = y + Math.sin(middle) * outer, bow = outer * Math.sin((a1 - a0) / 2)
    const points: Point[] = [[x + Math.cos(a0) * inner, y + Math.sin(a0) * inner]]
    for (let i = 0; i <= 10; i++) { const a = middle - Math.PI / 2 + Math.PI * i / 10; points.push([mx + Math.cos(a) * bow, my + Math.sin(a) * bow]) }
    points.push([x + Math.cos(a1) * inner, y + Math.sin(a1) * inner])
    return points
  }
  for (let i = 0; i < petals; i++) {
    const a = i / petals * 2 * Math.PI - Math.PI / 2, w = Math.PI / petals
    out.push({ outline: petal(R * 0.58, R * 0.9, a - w, a + w), colour: [0.62 * glow, 0.21 * glow, hueAt(i)], cut: [r(), r() * 0.6, r()] })
    out.push({ outline: petal(R * 0.27, R * 0.53, a - w, a + w), colour: [0.72 * glow, 0.18 * glow, hueAt(i + 3)], cut: [r(), r() * 0.4, r()] })
  }
  const eye = Array.from({ length: 28 }, (_, i): Point => [x + Math.cos(i / 14 * Math.PI) * R * 0.24, y + Math.sin(i / 14 * Math.PI) * R * 0.24])
  out.push({ outline: eye, colour: [0.9 * glow, 0.14 * glow, 88], cut: [0.3, 0.1, 0.5] })
  return out
}

function archPath(c: OffscreenCanvasRenderingContext2D, { w, h, shoulder: s }: WindowPlan, grow: number): void {
  const r = (s * s + (w / 2) ** 2) / w, a = Math.acos((r - w / 2) / r)
  c.beginPath()
  c.moveTo(-grow, h + grow)
  c.lineTo(-grow, s)
  c.arc(r, s, r + grow, Math.PI, Math.PI + a)
  c.arc(w - r, s, r + grow, -a, 0)
  c.lineTo(w + grow, h + grow)
  c.closePath()
}

function trace(c: OffscreenCanvasRenderingContext2D, outline: readonly Point[]): void {
  c.beginPath()
  outline.forEach(([x, y], i) => { if (i === 0) c.moveTo(x, y); else c.lineTo(x, y) })
  c.closePath()
}

/** Two boards of lead across what is switched off. */
function bars(l: OffscreenCanvasRenderingContext2D, plan: WindowPlan): void {
  const cross = (x0: number, y0: number, x1: number, y1: number, wide: number) => {
    l.lineWidth = wide
    l.beginPath()
    l.moveTo(x0, y0); l.lineTo(x1, y1)
    l.moveTo(x0, y1); l.lineTo(x1, y0)
    l.stroke()
  }
  for (const pane of plan.panes) if (pane.glow === 'off') cross(plan.w - EDGE_GLASS + 1, pane.y + 1, plan.w - 1, pane.y + pane.h - 1, 5)
  for (const q of plan.foot?.quarries ?? []) if (q.kind === 'off' && plan.foot !== null) cross(q.x + 6, plan.foot.y + q.y + 6, q.x + q.w - 6, plan.foot.y + q.y + q.h - 6, 3)
}

/** Where the newest event was lost the glass is cracked, from the side its light leaves by. */
function cracks(a: OffscreenCanvasRenderingContext2D, plan: WindowPlan): void {
  for (const { flow, y, h, cy } of plan.panes) {
    if (flow.lost === null) continue
    const r = randomOf(`${flow.id} crack`), x0 = plan.w - EDGE_GLASS / 2, y0 = cy + (r() - 0.5) * h * 0.2
    a.save()
    a.beginPath()
    a.rect(0, y, plan.w + 2, h)
    a.clip()
    a.lineJoin = 'round'
    for (let i = 0; i < 9; i++) {
      const angle = i / 9 * 2 * Math.PI + r() * 0.5, far = Math.cos(angle) < 0 ? 26 + r() * 90 : 18
      a.beginPath()
      a.moveTo(x0, y0)
      let x = x0, at = y0
      for (let step = 1; step <= 4; step++) { x += Math.cos(angle) * far / 4 + (r() - 0.5) * 6; at += Math.sin(angle) * far / 4 + (r() - 0.5) * 6; a.lineTo(x, at) }
      a.strokeStyle = 'oklch(0.08 0.02 320)'
      a.lineWidth = 3
      a.stroke()
      a.strokeStyle = 'oklch(0.96 0.03 90)'
      a.lineWidth = 1.1
      a.stroke()
    }
    // The piece that fell out.
    a.beginPath()
    a.moveTo(x0 - 7, y0 - 5); a.lineTo(x0 + 3, y0 - 9); a.lineTo(x0 + 9, y0 + 1); a.lineTo(x0 + 2, y0 + 9); a.lineTo(x0 - 8, y0 + 5)
    a.closePath()
    a.fillStyle = 'black'
    a.fill()
    a.restore()
  }
}

type Context = OffscreenCanvasRenderingContext2D

function drawn(plan: WindowPlan, scale: number, draw: (context: Context) => void): Sheet {
  const made = sheet(plan.w + 2 * MARGIN, plan.h + 2 * MARGIN, scale)
  made.context.translate(MARGIN, MARGIN)
  draw(made.context)
  return made
}

/** The window as three drawings, each made when it is asked for: the colour of each piece, how each was cut, and the lead. */
export function cartoonOf(plan: WindowPlan, scale: number): { readonly colour: () => Sheet; readonly cuts: () => Sheet; readonly lead: () => Sheet } {
  const { rose } = plan, pieces = piecesOf(plan), wheel = rosePieces(plan)
  const cutOf = ({ cut }: Piece) => `rgb(${cut.map((v) => Math.round(v * 255)).join(' ')})`
  const fill = (context: Context, styleOf: (piece: Piece) => string) => {
    for (const piece of pieces) {
      context.fillStyle = context.strokeStyle = styleOf(piece)
      trace(context, piece.outline)
      context.fill()
      context.stroke()
    }
  }
  const fillWheel = (context: Context, styleOf: (piece: Piece) => string) => {
    for (const piece of wheel) { context.fillStyle = styleOf(piece); trace(context, piece.outline); context.fill() }
  }
  const round = (context: Context, by: number) => { context.beginPath(); context.arc(rose.x, rose.y, rose.r * by, 0, 7) }

  return {
    colour: () => drawn(plan, scale, (a) => {
      archPath(a, plan, 0)
      a.clip()
      a.fillRect(-MARGIN, -MARGIN, plan.w + 2 * MARGIN, plan.h + 2 * MARGIN)
      fill(a, ({ colour }) => oklch(colour))
      cracks(a, plan)
      round(a, 1.08)
      a.fillStyle = 'black'
      a.fill()
      fillWheel(a, ({ colour }) => oklch(colour))
    }),
    cuts: () => drawn(plan, scale, (c) => { fill(c, cutOf); fillWheel(c, cutOf) }),
    lead: () => drawn(plan, scale, (l) => {
      // Every line is a little uneven, and thicker where two meet, as solder makes it.
      l.lineJoin = 'round'
      l.save()
      archPath(l, plan, 0)
      l.clip()
      l.lineWidth = 3.6
      for (const { outline } of pieces) {
        trace(l, outline)
        l.stroke()
        for (const [x, y] of outline) { l.beginPath(); l.arc(x, y, 3, 0, 7); l.fill() }
      }
      bars(l, plan)
      l.lineWidth = 6
      for (const y of [...plan.panes.slice(1).map((p) => p.y), ...(plan.foot === null ? [] : [plan.foot.y])]) { l.beginPath(); l.moveTo(0, y - 2.5); l.lineTo(plan.w, y - 2.5); l.stroke() }
      l.save()
      l.globalCompositeOperation = 'destination-out'
      round(l, 1.06)
      l.fill()
      l.restore()
      round(l, 1.06)
      l.stroke()
      l.lineWidth = 2.3
      for (const { outline } of wheel) { trace(l, outline); l.stroke() }
      l.restore()
      archPath(l, plan, 0.5)
      l.lineWidth = 9
      l.stroke()
    }),
  }
}
