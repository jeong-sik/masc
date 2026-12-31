/** How a wrapping cloth is pieced: long cuts, seldom straight, through whatever is left. No two pieces are alike.
 *
 * Where something lies on the cloth, its piece is dark. The bright silks are where nothing lies, so that the open room of
 * the page is what has the colour. */
import { randomOf } from '../kit/seeds'
import type { Point } from '../kit/rail'
import type { Box } from '../look'

export interface Piece { readonly points: readonly Point[]; readonly dye: string; readonly open: boolean }

const DARK = ['#1c1520', '#201826', '#1a1826', '#231822'] as const
const SILK = ['#d6a244', '#b82f45', '#8db3a3', '#e2d5bb', '#243c7a', '#c43f7a', '#17121b', '#d9a441', '#9a9c58', '#6a2b52', '#dfa9b3', '#2f6f73'] as const
/** Nothing is cut smaller than this, and nothing larger is left in one piece. */
const LEAST = 9000, OPEN_MOST = 60000, DARK_MOST = 210000
const TRIES = 60

const areaOf = (points: readonly Point[]) => Math.abs(points.reduce((sum, a, i) => {
  const b = points[(i + 1) % points.length] ?? a
  return sum + a.x * b.y - b.x * a.y
}, 0)) / 2

interface Line { readonly a: Point; readonly b: Point }
const sideOf = ({ a, b }: Line, p: Point) => (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)

/** The part of a piece on one side of a cut. */
function half(points: readonly Point[], line: Line, side: 1 | -1): Point[] {
  const kept: Point[] = []
  for (const [i, p] of points.entries()) {
    const q = points[(i + 1) % points.length] ?? p, at = sideOf(line, p) * side, to = sideOf(line, q) * side
    if (at >= 0) kept.push(p)
    if (at * to < 0) { const t = at / (at - to); kept.push({ x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t }) }
  }
  return kept
}

/** Some of the box is on this side of the cut. */
const reaches = ({ x, y, width, height }: Box, line: Line, side: 1 | -1) =>
  [{ x, y }, { x: x + width, y }, { x, y: y + height }, { x: x + width, y: y + height }].some(p => sideOf(line, p) * side > 0)

/** How narrow the piece is, roughly: its area over its length. */
function narrow(points: readonly Point[]) {
  const xs = points.map(p => p.x), ys = points.map(p => p.y)
  return areaOf(points) / Math.max(1, Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys))
}

export function piecesOf(cloth: Box, things: readonly Box[]): Piece[] {
  const rnd = randomOf('jogakbo'), pieces: Piece[] = []
  let last = ''
  const cut = (points: readonly Point[], on: readonly Box[]) => {
    const area = areaOf(points), most = on.length ? DARK_MOST : OPEN_MOST
    const xs = points.map(p => p.x), ys = points.map(p => p.y)
    const left = Math.min(...xs), right = Math.max(...xs), top = Math.min(...ys), bottom = Math.max(...ys)
    let best: { score: number; parts: readonly [Point[], Point[]]; line: Line } | null = null
    if (area > LEAST * 2) for (let i = 0; i < TRIES; i++) {
      const upright = rnd() < (right - left) / (right - left + bottom - top), at = 0.12 + 0.76 * rnd(), slant = (rnd() - 0.5) * 0.12
      const line = upright
        ? { a: { x: left + (right - left) * at - (bottom - top) * slant, y: top }, b: { x: left + (right - left) * at + (bottom - top) * slant, y: bottom } }
        : { a: { x: left, y: top + (bottom - top) * at - (right - left) * slant * 0.6 }, b: { x: right, y: top + (bottom - top) * at + (right - left) * slant * 0.6 } }
      const parts = [half(points, line, 1), half(points, line, -1)] as const, [one, two] = parts
      const a = areaOf(one), b = areaOf(two)
      if (Math.min(a, b) < LEAST || Math.min(narrow(one), narrow(two)) < 46) continue
      // The best cut sets free the most open cloth. Else it is the most even one.
      const free = (on.some(box => reaches(box, line, 1)) ? 0 : a) + (on.some(box => reaches(box, line, -1)) ? 0 : b)
      const score = (on.length ? free : 0) + 0.25 * Math.min(a, b)
      if (!best || score > best.score) best = { score, parts, line }
    }
    const frees = best !== null && on.length > 0 && best.score > LEAST
    if (best && (area > most || frees)) {
      const { parts, line } = best
      cut(parts[0], on.filter(box => reaches(box, line, 1)))
      cut(parts[1], on.filter(box => reaches(box, line, -1)))
      return
    }
    const dyes = (on.length ? DARK : SILK).filter(dye => dye !== last)
    last = dyes[Math.floor(rnd() * dyes.length)] ?? DARK[0]
    pieces.push({ points, dye: last, open: on.length === 0 })
  }
  const { x, y, width, height } = cloth
  cut([{ x, y }, { x: x + width, y }, { x: x + width, y: y + height }, { x, y: y + height }], things)
  return pieces
}
