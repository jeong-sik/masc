/** What a flow is called and what it delivered, written into the sky beside its mountain, where nothing else is. */

import { amount, fitLines, type Measure } from '../kit/words'
import { clamp } from './brush'
import type { Area } from './easel'
import { FONT } from './faces'
import { numberWidth } from './figures'
import type { SceneFlow } from '../scene'
import type { Peak, Room } from './ridge'

export interface Title {
  readonly peak: Peak
  readonly area: Area
  readonly lines: readonly string[]
  /** Size of the name, and height of the number. */
  readonly size: number
  readonly high: number
  /** Written with the wide brush and not only set beside it. */
  readonly inked: boolean
  readonly number: { readonly text: string; readonly x: number; readonly y: number } | null
  /** The seal of a flow that is not the reader's to change. */
  readonly seal: Area | null
}
/** What was found for a mountain, and for which name, size and place it holds. */
export interface HeldTitles { readonly loud: number; readonly at: ReadonlyMap<string, { readonly fits: string; readonly area: Area }> }

const CELL = 8
/** So many of the largest may stand farther from their mountain. */
const FAR_REACHING = 4
const GAP = 7
/** Pines grow so high on the summits. */
const TREES = 17
/** From so many flows on a number is no larger than it has to be. */
const LOUD_UNDER = 12

/** Which parts of the sky are taken. */
class Sky {
  private readonly across: number
  private readonly down: number
  private readonly taken: Uint8Array
  constructor(private readonly room: Room, peaks: readonly Peak[]) {
    this.across = Math.ceil(room.w / CELL)
    this.down = Math.ceil(room.foot / CELL)
    this.taken = new Uint8Array(this.across * this.down)
    for (const p of peaks) {
      const bare = GAP + (p.rock === 'needles' || !p.flow.on ? 0 : TREES)
      for (let i = Math.max(0, Math.floor((p.x - p.w / 2) / CELL)); i < Math.min(this.across, (p.x + p.w / 2) / CELL); i++) {
        for (let j = Math.max(0, Math.floor((p.sky((i + 0.5) * CELL) - bare) / CELL)); j < this.down; j++) this.taken[j * this.across + i] = 1
      }
    }
  }
  take({ x, y, w, h }: Area): void {
    for (let j = Math.max(0, Math.floor(y / CELL)); j < Math.min(this.down, (y + h) / CELL); j++) for (let i = Math.max(0, Math.floor(x / CELL)); i < Math.min(this.across, (x + w) / CELL); i++) this.taken[j * this.across + i] = 1
  }
  free({ x, y, w, h }: Area): boolean {
    if (x < 8 || y < 6 || x + w > this.room.w - 10 || y + h > this.room.foot) return false
    for (let j = Math.floor(y / CELL); j <= Math.min(this.down - 1, Math.floor((y + h) / CELL)); j++) for (let i = Math.floor(x / CELL); i <= Math.floor((x + w) / CELL); i++) if (this.taken[j * this.across + i] === 1) return false
    return true
  }
}

/** Somebody else's, or everybody's and not the reader's to change. */
export const isLocked = (flow: SceneFlow): boolean => flow.owner === 'other' || !flow.canChange
export const OFF = ' 꺼짐'
/** A printed name reaches lower in its line than a brushed one. */
const gapUnder = (inked: boolean) => inked ? 1 : 8
/** Every digit as wide as an 8, so that a title does not move while its number runs. */
const wide = (text: string) => text.replace(/\d/g, '8')

type Titles = { readonly titles: readonly Title[]; readonly held: HeldTitles }

export function titlesOf(peaks: readonly Peak[], room: Room, busy: readonly Area[], held: HeldTitles | null, measure: Measure): Titles {
  if (held !== null) return fill(held.loud, peaks, room, busy, held, measure)
  // With few flows every number is written larger. Of a few sizes that one is taken in which the numbers come out largest
  // together. It stays so when others come, or all of them would jump.
  const loud = clamp((LOUD_UNDER / Math.max(1, peaks.length)) ** 0.68, 1, 3.4)
  let best = fill(loud, peaks, room, busy, null, measure), most = 0
  for (const share of [1, 0.84, 0.7]) {
    const made = share === 1 ? best : fill(loud * share, peaks, room, busy, null, measure), sum = made.titles.reduce((all, t) => all + t.high, 0)
    if (sum > most) { best = made; most = sum }
    // As large as they were meant to be, so nothing is gained by a smaller hand.
    if (made.whole) break
  }
  return best
}

function fill(loud: number, peaks: readonly Peak[], room: Room, busy: readonly Area[], held: HeldTitles | null, measure: Measure): Titles & { /** Every number that is there is as large as it should be. */ readonly whole: boolean } {
  const { k, foot } = room, sky = new Sky(room, peaks), next = new Map<string, { readonly fits: string; readonly area: Area }>(), titles: Title[] = []
  for (const area of busy) sky.take(area)
  const drafts = [...peaks].sort((a, b) => (b.flow.delivered ?? 0) - (a.flow.delivered ?? 0)).map((peak) => {
    const n = peak.flow.delivered, over = Math.max(0, (Math.log10(Math.max(1, n ?? 14)) - 1.2) / 2.2)
    return { peak, text: n === null ? '' : amount(n), high: Math.min(112 * k, Math.max(15, (15 + 79 * Math.min(1.12, over) ** 1.7) * Math.max(k, 0.8)) * loud) }
  })
  /** From as large as it should be down to a small line. */
  const shapes = drafts.map(({ peak, text, high }) => [1, 0.8, 0.62, 0].map((part) => {
    const h = part === 0 ? 15 : Math.max(15, high * part), one = h < 21, inked = h >= 34, size = one ? 16 : clamp(h * 0.55, inked ? 27 : 17, 50), numberW = text === '' ? 0 : numberWidth(wide(text), h), sealH = isLocked(peak.flow) ? Math.round(clamp(h * 0.62, 19, 36)) : 0, face = inked ? FONT.brush : FONT.pen, off = peak.flow.on ? '' : OFF, room_ = (one ? (part === 0 ? 120 : 190) : Math.max(numberW * 1.15, 240 * k)) - (off === '' ? 0 : measure(off, face(size)))
    const fit = fitLines(peak.flow.name, room_, { from: size, to: Math.max(14, size * 0.6) }, one ? 1 : 2, face, measure), words = { size: fit.size, lines: fit.lines.map((line, i) => i === fit.lines.length - 1 ? line + off : line) }
    const nameW = Math.max(...words.lines.map((l) => measure(l, face(words.size)))), nameH = words.lines.length * words.size * 1.08
    const sealW = sealH === 0 ? 0 : sealH + 7, beside = text === '' ? nameW : one ? nameW + 6 + numberW : numberW
    return { peak, text, inked, one, h, words, nameW, beside, sealH, w: one || text === '' ? beside + sealW : Math.max(nameW, beside + sealW), tall: one ? Math.max(nameH, 17) : nameH + (text === '' ? 0 : gapUnder(inked) + h * 1.1) }
  }))
  /** No number is written larger than one that is more. */
  let most = Infinity
  const place = (s: NonNullable<(typeof shapes)[number][number]>, area: Area, fits: string) => {
    { const m = 5 + s.h * 0.1; sky.take({ x: area.x - m, y: area.y - m / 2, w: area.w + m * 2.4, h: area.h + m }) }
    const below = area.y + s.words.lines.length * s.words.size * 1.08
    next.set(s.peak.flow.id, { fits, area })
    titles.push({ peak: s.peak, area, lines: s.words.lines, size: s.words.size, high: s.h, inked: s.inked, number: s.text === '' ? null : { text: s.text, x: s.one ? area.x + s.nameW + 6 : area.x + 2, y: s.one ? area.y + 1 : below + gapUnder(s.inked) }, seal: s.sealH === 0 ? null : { x: area.x + s.beside + 7, y: s.one || s.text === '' ? area.y - 1 : below + gapUnder(s.inked) + (s.h - s.sealH) * 0.7, w: s.sealH, h: s.sealH } })
  }
  const fitsOf = (s: NonNullable<(typeof shapes)[number][number]>) => `${s.words.lines.join('/')} ${Math.round(s.w)} ${Math.round(s.peak.x)} ${Math.round(s.peak.h)}`
  const waiting = shapes.filter((ways) => {
    const id = ways[0]?.peak.flow.id ?? '', was = held?.at.get(id), way = ways.find((s) => fitsOf(s) === was?.fits)
    if (was === undefined || way === undefined || !sky.free(was.area)) return true
    place(way, was.area, was.fits)
    return false
  })
  const nearestOther = (mine: Peak, at: number) => peaks.reduce((off, p) => p === mine ? off : Math.min(off, Math.abs(p.x - at)), Infinity)
  for (const [rank, ways] of waiting.entries()) for (const s of ways) {
    if (s.text !== '' && s.h > most + 0.5) continue
    const { x, w: mw, h: mh } = s.peak, top = foot - mh
    let best: { readonly x: number; readonly y: number } | null = null, least = mw * 0.7 + (rank < FAR_REACHING ? 190 : 90) * k + s.w * 0.3
    const onGrid = (at: number, from: number) => from + Math.max(0, Math.floor((at - from) / CELL)) * CELL, left = onGrid(x - least - s.w, 10), right = Math.min(room.w - s.w - 10, x + least)
    for (let y = onGrid(top - least - s.tall - GAP, 6); y < foot - s.tall; y += CELL) for (let ax = left; ax < right; ax += CELL) {
      // Beside the shoulder of its own mountain, or just over it, and nearer to it than to any other.
      const middle = ax + s.w / 2, off = Math.max(0, ax - x, x - ax - s.w), over = Math.abs(y + s.tall + GAP - top) * 1.2 + Math.abs(middle - x) * 0.5, beside = off + Math.abs(y + s.tall * 0.1 - top) * 1.2 + 30
      const near = Math.min(over, beside) + (middle < x ? 12 : 0)
      if (near >= least) continue
      const cost = near + Math.max(0, Math.abs(middle - x) - nearestOther(s.peak, middle)) * 0.7
      if (cost < least && sky.free({ x: ax, y, w: s.w, h: s.tall })) { best = { x: ax, y }; least = cost }
    }
    if (best !== null) { place(s, { ...best, w: s.w, h: s.tall }, fitsOf(s)); if (s.text !== '') most = Math.min(most, s.h); break }
  }
  return { titles, held: { loud, at: next }, whole: drafts.every((d) => titles.some((t) => t.peak === d.peak && t.high >= d.high * 0.99)) }
}
