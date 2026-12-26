/**
 * Who stands beside a pane, and at which height the light for each receiver leaves it.
 *
 * A receiver keeps its place whether it rests or works: when it starts to work its light goes on past the place where
 * it stood, and nobody else moves.
 */

import { isGone, type SceneReceiver, type SceneWaiting } from '../scene'
import type { Pane } from './window'
import { amount, fitName, type FittedName, type Measure } from '../kit/words'
import { FACE } from './fonts'
import { lightWidth } from './scales'

/** Height of a line with a face and a name. It is also the smallest place a hand finds. */
export const LINE = 24
const FACE_SIZE = 24
const LARGEST_FACE = 46
const GAP = 14
/** Width that is kept for the words about those who found no place. */
const FOLDED = 58
/** Beside a crowded pane the lines overlap in light, and never by more than this. */
const WIDEST_LINE = 38
/** Members of a group who show their face. */
const MOST_FACES = 3

/** What stays beside a pane until the pane itself changes. */
export interface HeldStands {
  readonly height: number
  readonly slots: readonly { readonly key: string | null; readonly width: number }[]
}

export interface Lane { readonly receiver: SceneReceiver; readonly y: number }

export interface Stand {
  readonly receiver: SceneReceiver
  readonly x: number
  /** Middle of its line. */
  readonly y: number
  /** Height of its line. */
  readonly step: number
  readonly size: number
  readonly width: number
  readonly name: FittedName
  readonly count: string
  /** What waits there, or that the newest event did not arrive. */
  readonly state: string
}

export interface Beside {
  /** Light for those who have a row. */
  readonly lanes: readonly Lane[]
  readonly stands: readonly Stand[]
  /** Receivers without a place here. */
  readonly folded: readonly SceneReceiver[]
  readonly foldedAt: { readonly x: number; readonly y: number }
  /** How far to the right it reaches. */
  readonly right: number
  readonly held: HeldStands
}

export const facesOf = (stand: Pick<Stand, 'receiver'>): readonly string[] => stand.receiver.end.keepers.slice(0, MOST_FACES)
/** From one face of a group to the next. */
export const faceStep = (stand: Pick<Stand, 'size'>): number => Math.max(LINE, stand.size * 0.8)

export const isTaken = (waiting: SceneWaiting | null): boolean => (waiting?.takenBy?.length ?? 0) > 0

function stateOf({ end, lost, waiting }: SceneReceiver): string {
  if (isGone(end)) return '목록에 없음'
  if (lost !== null) return '못 받음'
  return waiting === null || waiting.count === 0 ? '' : `${amount(waiting.count)}건 ${isTaken(waiting) ? '작업 중' : '대기'}`
}

function standAt(receiver: SceneReceiver, step: number, room: number, measure: Measure): Omit<Stand, 'x' | 'y'> {
  const count = receiver.delivered === null ? '' : amount(receiver.delivered), state = stateOf(receiver)
  const size = Math.max(FACE_SIZE, Math.min(LARGEST_FACE, step * 0.94)), faces = facesOf({ receiver }).length, large = size > 34
  const fixed = size + Math.max(0, faces - 1) * faceStep({ size }) + (count === '' ? 0 : 7 + measure(count, `600 18px ${FACE.number}`)) + (state === '' ? 0 : measure(state, `600 13px ${FACE.korean}`) + 7)
  const name = fitName(receiver.end.title, Math.max(60, Math.min(250, room - fixed - 7)), { from: large ? 18 : 16, to: 13 }, (at) => `600 ${at}px ${FACE.name}`, measure)
  return { receiver, step, size, name, count, state, width: Math.ceil(fixed + 7 + measure(name.head + name.tail, `600 ${name.size}px ${FACE.name}`)) }
}

/** Work that waits comes first, then what was brought. */
const byWeight = (a: SceneReceiver, b: SceneReceiver) =>
  Number(b.lost !== null) - Number(a.lost !== null) || (b.waiting?.count ?? 0) - (a.waiting?.count ?? 0) || (b.delivered ?? 0) - (a.delivered ?? 0)

/** The room for the light of each receiver where it leaves this pane, whoever works and whoever rests. */
export function roomForLight(pane: Pane): number {
  return pane.flow.receivers.length === 1 ? pane.h - 6 : Math.min(WIDEST_LINE, pane.h - 6)
}

/** `works` are the receivers whose light goes on. `x0` and `width` are the room for names beside the window. */
export function standBeside(pane: Pane, top: number, works: ReadonlySet<SceneReceiver>, unit: number, x0: number, width: number, was: HeldStands | undefined, measure: Measure): Beside {
  const all = [...pane.flow.receivers].sort((a, b) => (b.delivered ?? 0) - (a.delivered ?? 0) || (a.end.key < b.end.key ? -1 : 1))
  const old = was !== undefined && Math.abs(was.height - pane.h) < 0.5 ? was : undefined
  const inside = pane.h - 4, start = top + 2
  const half = (r: SceneReceiver) => lightWidth(r.delivered, unit) / 2

  // With room for all, each has a part of the pane as high as its light.
  const least = all.map((r) => Math.max(LINE, 2 * half(r)))
  if (least.reduce((sum, h) => sum + h, 0) <= inside) {
    const spare = (inside - least.reduce((sum, h) => sum + h, 0)) / Math.max(1, all.length)
    const lanes: Lane[] = [], stands: Stand[] = []
    let y = start
    all.forEach((receiver, i) => {
      const h = (least[i] ?? LINE) + spare
      if (works.has(receiver)) lanes.push({ receiver, y: y + h / 2 })
      else stands.push({ ...standAt(receiver, h, width, measure), x: x0, y: y + h / 2 })
      y += h
    })
    return { lanes, stands, folded: [], foldedAt: { x: x0, y: start }, right: Math.max(x0, ...stands.map((s) => x0 + s.width)) + 10, held: { height: pane.h, slots: [] } }
  }

  // Else those who rest stand in columns over the light of those who work, and that leaves the lower part of the pane.
  const working = all.filter((r) => works.has(r)), widest = Math.max(0, ...working.map((r) => 2 * half(r)))
  const lines = Math.max(1, Math.floor((inside - Math.min(widest, inside - LINE)) / LINE)), under = Math.min(start + lines * LINE, top + pane.h - 6)
  const zone = top + pane.h - 2 - under
  const lanes = all.flatMap((receiver, i): Lane[] => {
    const h = Math.min(half(receiver), pane.h / 2 - 2), y = under + zone * (i + 0.5) / all.length
    return works.has(receiver) ? [{ receiver, y: Math.max(top + 2 + h, Math.min(top + pane.h - 2 - h, y)) }] : []
  })
  const resting = all.filter((r) => !works.has(r)).sort(byWeight), byKey = new Map(resting.map((r) => [r.end.key, r]))
  const made = new Map(resting.map((r) => [r.end.key, standAt(r, LINE, resting.length > 1 ? width - FOLDED : width, measure)]))
  const { slots, columns } = columnsOf(resting, made, old?.slots ?? [], lines, width)
  const stands: Stand[] = [], placed = new Set<string>()
  const first = start + Math.min(3, Math.max(0, inside - lines * LINE) / 2)
  let last = { x: x0, y: first + LINE / 2 }
  slots.forEach(({ key }, i) => {
    const stand = key === null ? undefined : made.get(key), x = x0 + (columns[Math.floor(i / lines)] ?? 0), y = first + (i % lines + 0.5) * LINE
    if (stand === undefined || key === null) return
    placed.add(key)
    stands.push({ ...stand, x, y })
    last = { x: x + stand.width + 12, y }
  })
  const folded = resting.filter((r) => !placed.has(r.end.key)), right = Math.max(x0, ...stands.map((s) => s.x + s.width))
  return { lanes, stands, folded, foldedAt: last, right: Math.max(right, folded.length > 0 ? last.x + FOLDED : 0) + 10, held: { height: pane.h, slots: slots.map(({ key, width: w }) => ({ key: key !== null && byKey.has(key) ? key : null, width: w })) } }
}

type Slot = HeldStands['slots'][number]

/** Columns of `lines` places, each as wide as its widest. Who comes takes a free place that is wide enough. */
function columnsOf(resting: readonly SceneReceiver[], made: ReadonlyMap<string, Pick<Stand, 'width'>>, held: readonly Slot[], lines: number, room: number): { readonly slots: readonly Slot[]; readonly columns: readonly number[] } {
  const widthOf = (key: string) => made.get(key)?.width ?? 0
  const lay = (from: readonly Slot[]) => {
    let slots = from.map(({ key, width }) => key !== null && made.has(key) ? { key, width: Math.max(width, widthOf(key)) } : { key: null, width })
    const xs = (of: readonly Slot[]) => {
      const out: number[] = []
      let x = 0
      for (let i = 0; i < of.length; i += lines) { out.push(x); x += Math.max(...of.slice(i, i + lines).map((s) => s.width)) + GAP }
      return { out, end: x - GAP }
    }
    const left: SceneReceiver[] = []
    for (const receiver of resting) {
      const { key } = receiver.end, width = widthOf(key)
      if (slots.some((s) => s.key === key)) continue
      const free = slots.findIndex((s) => s.key === null && s.width >= width)
      const next = free >= 0 ? slots.map((s, i) => i === free ? { key, width: s.width } : s) : [...slots, { key, width }]
      if (xs(next).end <= room - (left.length > 0 || resting.length > next.length ? FOLDED : 0)) slots = next
      else left.push(receiver)
    }
    return { slots, columns: xs(slots).out, left, end: xs(slots).end }
  }
  const kept = lay(held)
  // Everybody is placed anew when somebody with more waiting work than one who stands here would find no place, or nothing fits any more.
  const least = Math.min(Infinity, ...resting.filter((r) => kept.slots.some((s) => s.key === r.end.key)).map((r) => r.waiting?.count ?? 0))
  return held.length > 0 && (kept.end > room || kept.left.some((r) => (r.waiting?.count ?? 0) > least)) ? lay([]) : kept
}
