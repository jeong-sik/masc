/** The whole painting as places: what stands where, what is under a point, and what box a thing has. */

import type { Grip, Ground } from '../kit/hand'
import { amount, type Measure } from '../kit/words'
import type { Box, StageSize, Thing } from '../look'
import type { LanesScene, SceneAsk, SceneFlow } from '../scene'
import { shapeOf, type Candle } from './candle'
import type { Area } from './easel'
import { FONT } from './faces'
import { numberWidth } from './figures'
import { bodiesOf, marksOf, waterUnder, type Mark } from './marks'
import { nameOn, type NameOn } from './names'
import { HAND, peakAt, ridgeOf, stands, type HeldPeaks, type Peak, type Room } from './ridge'
import { scrollsOf, type Scroll } from './scrolls'
import { heavyNumber, shoreOf, springsOf, standsOf, type HeldShore, type Stand } from './shore'
import { leftOf, onStream, streamsOf, type Left, type Stone, type Stream } from './streams'
import { OFF, titlesOf, type HeldTitles, type Title } from './titles'

export interface Held { readonly foot: number; readonly peaks: HeldPeaks | null; readonly shore: HeldShore; readonly titles: HeldTitles }
export interface Plan {
  readonly room: Room
  readonly peaks: readonly Peak[]
  readonly titles: readonly Title[]
  readonly shore: HeldShore
  readonly stands: ReadonlyMap<string, Stand>
  readonly streams: readonly Stream[]
  readonly left: readonly Left[]
  readonly marks: readonly Mark[]
  readonly names: ReadonlyMap<string, NameOn>
  readonly stones: readonly Stone[]
  readonly scrolls: readonly Scroll[]
  /** Flows that are switched off. */
  readonly off: ReadonlySet<string>
  readonly head: { readonly works: string; readonly all: string; readonly area: Area; readonly size: number }
  /** Nobody asks anything, so the sky is empty there. */
  readonly moon: boolean
  readonly empty: boolean
  readonly candle: (keeper: string) => Candle | null
}

const roomOf = ({ width: w, height: h }: Pick<StageSize, 'width' | 'height'>, scene: LanesScene): Room => {
  const k = Math.max(0.6, Math.min(w / 1670, h / 950)), awake = scene.keepers.filter((one) => one.activity === 'turning' || (one.backlog ?? 0) > 0).length
  // With many at work the mountains leave them more of the sheet.
  return { w, h, k, foot: Math.round(h * (0.425 - 0.07 * Math.min(1, Math.max(0, awake - 26) / 26))) }
}

export function planOf(scene: LanesScene, size: Pick<StageSize, 'width' | 'height'>, unix: number, held: Held | null, candle: (keeper: string) => Candle | null, textHeight: (ask: SceneAsk, width: number) => number, measure: Measure): { readonly plan: Plan; readonly held: Held } {
  const fresh = roomOf(size, scene), room = held === null ? fresh : { ...fresh, foot: held.foot }, flows = scene.flows ?? []
  // Somebody who is down is known to be down even when nobody's turns could be read.
  const { k } = room, blind = scene.keepers.some((one) => one.activity === 'unobserved') && scene.keepers.every((one) => one.activity === 'unobserved' || one.activity === 'down')
  const works = blind ? '?' : amount(scene.keepers.filter((one) => one.activity === 'turning').length), all = `/${amount(scene.keepers.length)}`, high = 62 * Math.max(k, 0.8)
  const head = { works, all, size: high, area: { x: 28 * k + 6, y: 22 * k, w: numberWidth(works.padStart(2, '0'), high) + numberWidth(all, high * 0.64) + 8, h: high + 40 * Math.max(k, 0.8) } }
  // On a day on which nothing ran there would be no mountains at all, so then all of them stand there as bare stone.
  // A line that is being laid runs from a mountain, whatever the flow has brought.
  const running = flows.filter((f) => stands(f) || scene.laying.some(({ flow }) => flow === f.id)), ridge = ridgeOf(running.length > 0 ? running : flows, room, held?.peaks ?? null, head.area.x + head.area.w)
  const shore = shoreOf(scene.keepers, springsOf(flows, ridge.peaks), room, unix, held?.shore ?? null), standing = new Map(standsOf(shore, scene.keepers).map((s) => [s.keeper.name, s]))
  const scrolls = scrollsOf(scene.asks ?? [], room, textHeight)

  const busy: Area[] = [{ ...head.area, w: head.area.w + 26 }, ...scrolls.map(({ area }) => ({ x: area.x - 12, y: 0, w: area.w + 30, h: area.y + area.h + 26 }))]
  const { titles, held: heldTitles } = titlesOf(ridge.peaks, room, busy, held?.titles ?? null, measure)

  const heavy = [...standing.values()].filter((s) => s.lot.heavy).map(({ lot }): Area => ({ x: lot.x + 24 * lot.u, y: lot.foot - heavyNumber(lot.u), w: heavyNumber(lot.u) * 1.55, h: heavyNumber(lot.u) + 34 }))
  const names = new Map([...standing].flatMap(([name, { lot }]) => lot.row === 'boat' ? [] : [[name, nameOn(name, lot, measure)] as const]))
  const stones = running.length > 0 ? stonesOf(flows.filter((f) => !running.includes(f)), room, measure) : [], bodies = [...heavy, ...bodiesOf({ stands: standing, candle, names }, null)]
  const streams = streamsOf(ridge.peaks, standing, shore.shape, room, candle, stones, scene.laying, (x, y) => bodies.some((b) => within(b, x, y, 12))), left = leftOf(streams)
  const plan: Plan = {
    room, names, peaks: ridge.peaks, titles, shore, stands: standing, scrolls, head, candle, stones, streams, left, off: new Set(flows.flatMap((f) => f.on ? [] : [f.id])), empty: scene.keepers.length === 0, moon: scene.asks !== null && scene.asks.length === 0,
    marks: marksOf({ left, stands: standing, room, streams }, [...heavy, ...bodiesOf({ stands: standing, candle, names }, unix)], waterUnder(streams), unix, measure),
  }
  return { plan, held: { foot: room.foot, peaks: ridge.held, shore, titles: heldTitles } }
}

/** Flows that brought nothing in the day lie on the shore as stones, with a name while there is room for names. */
function stonesOf(flows: readonly SceneFlow[], room: Room, measure: Measure): readonly Stone[] {
  const y = room.h - 14, wide = room.w * 0.72, stones: Stone[] = [], named = flows.map((f) => ({ flow: f, name: f.on ? f.name : `${f.name}${OFF}` })), widths = named.map(({ name }) => measure(name, FONT.pen(13)) + 40)
  const names = widths.reduce((a, b) => a + b, 0) <= wide, pitch = Math.min(26, wide / Math.max(1, flows.length))
  let x = 20
  for (const [i, { flow, name }] of named.entries()) {
    const w = names ? widths[i] ?? 0 : pitch
    stones.push({ flow, x, y, w: w - 4, name: names ? name : '' })
    x += w
  }
  return stones
}

export const candleBox = ({ lot, keeper }: Stand, candle: Candle | null): Area => {
  const { a, h } = shapeOf(candle, keeper.activity), half = Math.max((a + 3) * lot.u, lot.row === 'boat' ? lot.w / 2 - 1 : 12), tall = Math.max(18, (h + 10) * lot.u)
  const number = lot.heavy && (keeper.backlog ?? 0) > 0 ? heavyNumber(lot.u) * 1.45 + 16 : 0
  return { x: lot.x - half, y: lot.foot - tall, w: half * 2 + number, h: tall }
}
const within = (a: Area, x: number, y: number, more = 0) => x >= a.x - more && x < a.x + a.w + more && y >= a.y - more && y < a.y + a.h + more

function keeperAt(plan: Plan, x: number, y: number): string | null {
  let best: string | null = null, near = Infinity
  for (const [name, stand] of plan.stands) {
    const box = candleBox(stand, plan.candle(name)), label = stand.lot.row === 'boat' ? 0 : 26, flame = stand.keeper.activity === 'turning' ? 24 * stand.lot.u : 0
    if (!within({ ...box, y: box.y - flame, h: box.h + label + flame }, x, y, stand.lot.row === 'boat' ? 0 : 3)) continue
    // Those in front stand over those behind.
    const off = Math.abs(stand.lot.x - x) - stand.lot.foot * 10
    if (off < near) { near = off; best = name }
  }
  return best
}

function flowAt(plan: Plan, x: number, y: number): string | null {
  const title = plan.titles.find((t) => within(t.area, x, y, 3)), stone = plan.stones.find((s) => within({ x: s.x - 2, y: s.y - 13, w: s.w + 4, h: 27 }, x, y))
  return title?.peak.flow.id ?? stone?.flow.id ?? peakAt(plan.peaks, plan.room.foot, x, y)?.flow.id ?? null
}

const streamAt = (plan: Plan, x: number, y: number) => plan.streams.flatMap((stream) => { const on = onStream(stream, x, y); return on === null ? [] : [{ stream, ...on }] }).sort((a, b) => a.off - b.off)[0]

export function thingAt(plan: Plan, x: number, y: number): Thing | null {
  const scroll = plan.scrolls.find((s) => within(s.area, x, y, 4))
  if (scroll !== undefined) return { kind: 'ask', id: scroll.ask.id }
  const keeper = keeperAt(plan, x, y)
  if (keeper !== null) return { kind: 'keeper', id: keeper }
  const flow = flowAt(plan, x, y) ?? streamAt(plan, x, y)?.stream.flow
  return flow === undefined ? null : { kind: 'flow', id: flow }
}

export function groundOf(plan: Plan, scene: LanesScene): Ground {
  const fixed = new Set(scene.flows?.flatMap((f) => f.canChange ? [] : [f.id]))
  return {
    thingAt: (x, y) => thingAt(plan, x, y),
    gripAt(x, y): Grip | null {
      if (plan.scrolls.some((s) => within(s.area, x, y, 4)) || keeperAt(plan, x, y) !== null) return null
      const flow = flowAt(plan, x, y)
      if (flow !== null) return fixed.has(flow) ? null : { kind: 'flow', id: flow }
      const on = streamAt(plan, x, y)
      if (on === undefined || on.stream.end === '' || fixed.has(on.stream.flow)) return null
      return on.at > 0.5 ? { kind: 'end', flow: on.stream.flow, end: on.stream.end } : { kind: 'flow', id: on.stream.flow }
    },
    keeperAt: (x, y) => keeperAt(plan, x, y),
    keepers: scene.keepers.map((k) => k.name),
  }
}

const boxed = ({ x, y, w, h }: Area): Box => ({ x, y, width: w, height: h })

export function boxOf(plan: Plan, thing: Thing): Box | null {
  if (thing.kind === 'ask') { const scroll = plan.scrolls.find((s) => s.ask.id === thing.id); return scroll === undefined ? null : boxed({ ...scroll.area, y: 0, h: scroll.area.h + scroll.area.y + 8 }) }
  if (thing.kind === 'keeper') { const stand = plan.stands.get(thing.id); return stand === undefined ? null : boxed(candleBox(stand, plan.candle(thing.id))) }
  const peak = plan.peaks.find((p) => p.flow.id === thing.id), stone = plan.stones.find((s) => s.flow.id === thing.id)
  if (stone !== undefined) return { x: stone.x, y: stone.y - 13, width: Math.max(HAND, stone.w), height: 27 }
  if (peak === undefined) return null
  const w = Math.max(HAND, peak.w * 0.6), h = Math.max(HAND, peak.h)
  return { x: peak.x - w / 2, y: plan.room.foot - h, width: w, height: h }
}
