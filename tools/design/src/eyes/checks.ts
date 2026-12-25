// What is wrong with a drawing whatever its style: text that cannot be read,
// does not fit or falls on other text. Taste is not judged here.
import { fromHex, type Rgb, toRgb } from '../colour.ts'
import type { Frame } from './look.ts'
import type { Lettered } from './ink.ts'
import type { Facts, Line, Meeting } from './page.ts'

export type Fault =
  | { readonly kind: 'spill'; readonly side: 'right' | 'bottom'; readonly by: number; readonly at: readonly string[] }
  | { readonly kind: 'clipped'; readonly at: string; readonly text: string }
  | { readonly kind: 'overlap'; readonly at: string; readonly text: string; readonly other: string }
  /** Two lines of one element. `needs` is the line height that would clear them, in em. */
  | { readonly kind: 'tight'; readonly at: string; readonly text: string; readonly other: string; readonly lead: number | null; readonly needs: number; readonly places: number }
  | { readonly kind: 'covered'; readonly at: string; readonly text: string }
  | { readonly kind: 'contrast'; readonly at: string; readonly text: string; readonly ratio: number; readonly least: number; readonly ink: string; readonly under: string }
  | { readonly kind: 'cut'; readonly at: string; readonly text: string; readonly places: number }
  | { readonly kind: 'tiny'; readonly at: string; readonly text: string; readonly size: number; readonly chars: number }
  | { readonly kind: 'edge'; readonly at: string; readonly text: string; readonly gap: number }
  | { readonly kind: 'touch'; readonly at: string; readonly text: string; readonly box: string; readonly places: number }
  | { readonly kind: 'sideways'; readonly at: string; readonly by: number }
  | { readonly kind: 'loose'; readonly at: string; readonly space: number; readonly places: number }
  | { readonly kind: 'control'; readonly at: string; readonly w: number; readonly h: number }
  | { readonly kind: 'picture'; readonly at: string; readonly broken: boolean }
  | { readonly kind: 'lone'; readonly at: string; readonly text: string }

const luminance = ([r, g, b]: Rgb) => {
  const one = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
  return 0.2126 * one(r) + 0.7152 * one(g) + 0.0722 * one(b)
}
const known = new Map<string, number>()
const lightOf = (hex: string) => {
  let l = known.get(hex)
  if (l === undefined) { l = luminance(toRgb(fromHex(hex)!)); known.set(hex, l) }
  return l
}
export const ratio = (one: string, other: string): number => {
  const a = lightOf(one), b = lightOf(other)
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
}

// WCAG 2.2: 1.4.3 for text, with large text at 24px, or 18.66px when bold.
const LARGE = 24, LARGE_BOLD = 18.66, BOLD = 700, TEXT_LEAST = 4.5, LARGE_LEAST = 3
export const contrastNeeded = ({ size, weight }: Pick<Line, 'size' | 'weight'>): number =>
  size >= LARGE || (size >= LARGE_BOLD && weight >= BOLD) ? LARGE_LEAST : TEXT_LEAST
// WCAG 2.2: 2.5.8, the smallest thing to press, unless nothing else is near.
const PRESS = 24
// A space between words is a quarter to a third of an em. Twice that is a hole.
const LOOSE = 0.65
const TOUCHES_BOX = 2.5
// Letters filled with a picture or a gradient have no ink of their own to read.
const FAINTEST = 0.05
const SMALLEST_LATIN = 11, SMALLEST_HANGUL = 12
const TOUCHES_EDGE = 6

const HANGUL = /[\u3130-\u318f\uac00-\ud7a3]/

type Boxed = Facts['boxes'][number]
const beside = (a: { y: number; h: number }, b: { y: number; h: number }) => Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y) > Math.min(a.h, b.h) * 0.6

/** The box whose side the text touches, where that side can be seen. */
function touched(l: Line, boxes: readonly Boxed[]): Boxed | undefined {
  const sides = [l.ink.x, l.ink.x + l.ink.w]
  return boxes.find(b => {
    if (b.inline || b.w < l.h || !beside(l, b)) return false
    const [, right, , left] = b.border
    return ([[b.x, left], [b.x + b.w, right]] as const).some(([x, line]) => {
      if (!sides.some(s => Math.abs(s - x) <= TOUCHES_BOX)) return false
      if (line > 0) return true
      if (b.fill === null || b.fill === b.on) return false
      // Cells of one colour, side by side, show no side between them.
      return !boxes.some(o => o !== b && o.fill === b.fill && beside(o, b) && (Math.abs(o.x - x) < 1.5 || Math.abs(o.x + o.w - x) < 1.5) && (o.x < x - 2 !== b.x < x - 2))
    })
  })
}

/** A pale figure behind the words is part of the ground, not something to read. */
const PALE = 1.7
const behind = (l: Lettered) => l.drawn && ratio(l.shows, l.under) < PALE

export interface Meant { readonly fault: Fault; readonly why: string }
export interface Checked { readonly faults: readonly Fault[]; /** What its author did knowingly, with the reason. */ readonly meant: readonly Meant[] }

/** What is wrong, and what would be if its author had not said why. */
export function check(facts: Facts, lines: readonly Lettered[], meetings: readonly Meeting[], frame: Pick<Frame, 'height' | 'fixed'>): Checked {
  const faults: Fault[] = [], meant: Meant[] = []
  for (const fault of faultsOf(facts, lines, meetings, frame)) {
    const said = typeof fault.at === 'string' ? facts.meant[fault.at] : undefined
    if (said?.kinds.includes(fault.kind)) meant.push({ fault, why: said.why })
    else faults.push(fault)
  }
  return { faults, meant }
}

/** Faults, each kind once per place, the worst first within a kind. */
function faultsOf(facts: Facts, lines: readonly Lettered[], meetings: readonly Meeting[], frame: Pick<Frame, 'height' | 'fixed'>): Fault[] {
  const { blocks } = facts
  const at = (l: Line) => blocks[l.block]!.at
  const found: Fault[] = []
  if (facts.spill > 1) found.push({ kind: 'spill', side: 'right', by: facts.spill, at: facts.spilling })
  if (frame.fixed && facts.height > frame.height + 1) found.push({ kind: 'spill', side: 'bottom', by: facts.height - frame.height, at: [] })

  const once = new Set<string>()
  const first = (kind: string, place: string) => { const key = `${kind} ${place}`; if (once.has(key)) return false; once.add(key); return true }
  for (const l of lines) if (l.clipped && first('clipped', at(l))) found.push({ kind: 'clipped', at: at(l), text: l.text })

  for (const l of lines) if (!l.seen && !l.clipped && !l.drawn && l.strength > FAINTEST && first('covered', at(l))) found.push({ kind: 'covered', at: at(l), text: l.text })

  const tight = new Map<number, Fault & { kind: 'tight' }>()
  for (const { upper, lower, deep } of meetings) {
    const a = lines[upper]!, b = lines[lower]!
    if (behind(a) || behind(b)) continue
    if (a.block !== b.block) { if (first('overlap', at(b))) found.push({ kind: 'overlap', at: at(b), text: b.text, other: a.text }); continue }
    const { lead } = blocks[b.block]!, before = tight.get(b.block)
    const needs = Math.ceil(((b.y - a.y + deep) / b.size) * 100) / 100, places = (before?.places ?? 0) + 1
    tight.set(b.block, before && before.needs >= needs ? { ...before, places } : { kind: 'tight', at: at(b), text: b.text, other: a.text, lead, needs, places })
  }
  found.push(...tight.values())

  const weak = new Map<string, Fault & { kind: 'contrast' }>()
  for (const l of lines) {
    if (!l.seen || l.drawn || l.strength <= FAINTEST) continue
    const have = ratio(l.shows, l.under), least = contrastNeeded(l)
    const key = `${l.shows} ${l.under} ${least}`
    if (have < least - 0.005 && !weak.has(key)) weak.set(key, { kind: 'contrast', at: at(l), text: l.text, ratio: Math.round(have * 100) / 100, least, ink: l.shows, under: l.under })
  }
  found.push(...[...weak.values()].sort((a, b) => a.ratio - b.ratio))

  const cuts = lines.filter(l => l.cut && !l.drawn)
  if (cuts[0]) found.push({ kind: 'cut', at: at(cuts[0]), text: cuts[0].text, places: cuts.length })

  const small = lines.filter(l => l.chars > 1 && !l.drawn && l.size < (HANGUL.test(l.text) ? SMALLEST_HANGUL : SMALLEST_LATIN))
  const tiniest = small.toSorted((a, b) => a.size - b.size)[0]
  if (tiniest) found.push({ kind: 'tiny', at: at(tiniest), text: tiniest.text, size: tiniest.size, chars: small.reduce((n, l) => n + l.chars, 0) })

  for (const l of lines) {
    const gap = Math.min(l.ink.x, facts.width - l.ink.x - l.ink.w)
    // A headline may be set to the edge, or past it, on purpose.
    if (gap >= 0 && gap < TOUCHES_EDGE && l.size < LARGE && l.chars > 3 && first('edge', 'page')) found.push({ kind: 'edge', at: at(l), text: l.text, gap })
  }
  const touching = lines.filter(l => l.chars > 1 && !l.drawn).flatMap(l => { const box = touched(l, facts.boxes); return box ? [{ l, box }] : [] })
  for (const box of new Set(touching.map(t => t.box))) {
    const here = touching.filter(t => t.box === box)
    found.push({ kind: 'touch', at: at(here[0]!.l), text: here[0]!.l.text, box: box.at, places: here.length })
  }
  for (const s of facts.sideways) found.push({ kind: 'sideways', at: s.at, by: s.by })
  const loose = blocks.filter(b => b.loose !== null && b.loose > LOOSE).toSorted((a, b) => b.loose! - a.loose!)
  if (loose[0]) found.push({ kind: 'loose', at: loose[0].at, space: loose[0].loose!, places: loose.length })
  // A circle as wide as the least size, around a small control, has to be free of the others.
  const middle = (c: Facts['controls'][number]) => ({ x: c.x + c.w / 2, y: c.y + c.h / 2 })
  const small24 = (c: Facts['controls'][number]) => c.w < PRESS || c.h < PRESS
  for (const c of facts.controls) {
    if (!small24(c)) continue
    const m = middle(c)
    const crowded = facts.controls.some(o => {
      if (o === c) return false
      const n = middle(o)
      const away = Math.hypot(Math.max(o.x - m.x, 0, m.x - o.x - o.w), Math.max(o.y - m.y, 0, m.y - o.y - o.h))
      return away < PRESS / 2 || (small24(o) && Math.hypot(m.x - n.x, m.y - n.y) < PRESS)
    })
    if (crowded && first('control', c.at)) found.push({ kind: 'control', at: c.at, w: c.w, h: c.h })
  }
  for (const p of facts.pictures) if (p.broken || !p.named) found.push({ kind: 'picture', at: p.at, broken: p.broken })
  for (const b of blocks) {
    const last = b.rows.at(-1)
    if (b.rows.length > 1 && last && b.size >= LARGE && !b.vertical && last.chars <= (b.hangul ? 2 : 3)) {
      const l = lines.findLast(l => blocks[l.block] === b)
      if (l) found.push({ kind: 'lone', at: b.at, text: l.text })
    }
  }
  return found
}
