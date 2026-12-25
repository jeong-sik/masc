/** The whole picture as places: what stands where, what is under a point, and what box a thing has. */

import { flowOf, type Grip, type Ground } from '../kit/hand'
import type { Measure } from '../kit/words'
import type { Box, StageSize, Thing } from '../look'
import type { LanesScene } from '../scene'
import { beamAt, edgeAt, routeLight, type Beam, type HeldLight, type Left, type Light, type Sleeper } from './beams'
import { faceStep, facesOf, LINE } from './beside'
import { crowdIn, type Crowd, type HeldCrowd } from './crowd'
import { stripOf, type Strip } from './letters'
import { waxOf } from './rows'
import type { WaxRule } from './scales'
import { rowsOf, seat, type Row, type Seats } from './seats'
import { windowPlan, type HeldPanes, type Rect, type WindowPlan } from './window'

export const TOP = 84
const FOOT = 10
const SIDE = 16

export interface Held { readonly seats: Seats; readonly panes: HeldPanes; readonly light: HeldLight; readonly crowd: HeldCrowd | null }

export interface Plan {
  readonly width: number
  readonly height: number
  readonly window: WindowPlan
  readonly rows: readonly Row[]
  readonly wax: WaxRule
  readonly crowd: Crowd | null
  readonly light: Light
  readonly strip: Strip
}

const clamp = (low: number, value: number, high: number) => Math.min(high, Math.max(low, value))

export function planOf(scene: LanesScene, size: Pick<StageSize, 'width' | 'height'>, unix: number, held: Held | null, vigilWords: number, measure: Measure): { readonly plan: Plan; readonly held: Held } {
  const { width, height } = size
  const flows = scene.flows ?? [], tall = height - TOP - FOOT
  const { plan: window, held: panes } = windowPlan(flows, { x: SIDE, y: TOP, w: clamp(258, width * 0.195, 380), h: tall }, held?.panes ?? null, measure)

  const fed = new Set(flows.flatMap((f) => f.on ? f.receivers.filter((r) => r.end.keepers.length === 1).flatMap((r) => r.end.keepers) : []))
  const seats = seat(scene.keepers, fed, unix, { w: width, h: tall }, held?.seats ?? null)
  const w = seats.columns === 1 ? clamp(420, width * 0.33, 560) : clamp(480, width * 0.37, 640), x = width - SIDE - w
  const rows = rowsOf(seats, { x, y: TOP, w, h: tall })
  // While nobody has a row, the free ones are not kept for anybody.
  const taken = rows.some((r) => r.keeper !== null || r.choir.length > 0), under = taken ? Math.max(...rows.map((r) => r.y + r.h)) + 8 : TOP
  const seated = new Set(rows.flatMap((r) => r.keeper === null ? r.choir : [r.keeper]))
  const sleeping = crowdIn(scene.keepers, seated, { x, y: under, w, h: TOP + tall - under }, held?.crowd ?? null)
  const strip = stripOf(scene, width, vigilWords, measure)
  const asleep = new Map([...strip.flames.map((f) => [f.keeper, { x: f.x, y: f.y + 4 }] as const), ...(sleeping.crowd?.faces ?? []).map((f) => [f.keeper, { x: f.x, y: f.y }] as const)])
  const { light, held: lanes } = routeLight(window, rows, (keeper) => asleep.get(keeper) ?? null, x, held?.light ?? null, measure)
  return {
    plan: { width, height, window, rows, wax: waxOf(rows, new Map(scene.keepers.map((k) => [k.name, k]))), crowd: sleeping.crowd, light, strip },
    held: { seats, panes, light: lanes, crowd: sleeping.held },
  }
}

const within = (r: Rect, x: number, y: number) => x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h

export const CHOIR_FACE = 28
export const CHOIR_STEP = 25
/** The first of a choir show their faces. The others are in its number. */
export const choirFaces = (row: Row): readonly string[] => row.choir.slice(0, Math.max(1, Math.floor((row.w - 64 - CHOIR_FACE) / CHOIR_STEP) + 1))

const standOf = (s: Sleeper): Rect => ({ x: s.x, y: s.y - Math.max(LINE, s.size) / 2, w: s.width, h: Math.max(LINE, s.size) })

/** The Keeper that is drawn here: its row, its face, its name where the name is its own, or its flame. */
export function keeperAt(plan: Plan, x: number, y: number): string | null {
  for (const row of plan.rows) {
    if (row.keeper !== null && within({ ...row, x: row.x - 8, w: row.w + 16 }, x, y)) return row.keeper
    if (row.keeper !== null || Math.abs(y - row.cy) > CHOIR_FACE / 2 || x < row.x) continue
    const face = choirFaces(row)[Math.floor((x - row.x) / CHOIR_STEP)]
    if (face !== undefined) return face
  }
  for (const s of plan.light.sleepers) {
    const { keepers } = s.receiver.end
    if (keepers.length === 0 || !within(standOf(s), x, y)) continue
    if (keepers.length === 1) return keepers[0] ?? null
    // The rest of the line is the name and the number of the group, and those are no Keeper.
    return facesOf(s)[Math.floor((x - s.x) / faceStep(s))] ?? null
  }
  const { crowd, strip } = plan
  const near = <T extends { readonly x: number; readonly y: number }>(list: readonly T[], pitch: { readonly x: number; readonly y: number }) =>
    list.find((f) => Math.abs(f.x - x) <= pitch.x / 2 && Math.abs(f.y - y) <= pitch.y / 2)
  return (crowd === null ? undefined : near(crowd.faces, crowd.pitch))?.keeper ?? near(strip.flames, strip.flamePitch)?.keeper ?? null
}

/** The part of the window that is this flow's. */
function paneAt(plan: Plan, x: number, y: number): string | null {
  const { window: w } = plan
  const inY = y - w.y, inX = x - w.x
  if (inY < 0 || inY >= w.h || inX < 0 || x > edgeAt(w, y) || w.x + w.w - edgeAt(w, y) > inX) return null
  if (w.foot !== null && inY >= w.foot.y) {
    const { foot } = w
    return foot.quarries.find((q) => within({ x: q.x, y: foot.y + q.y - 1.5, w: q.w, h: q.h + 3 }, inX, inY))?.flow.id ?? null
  }
  return w.panes.find((p) => inY >= p.y - 2.5 && inY < p.y + p.h + 2.5)?.flow.id ?? null
}

function beamUnder(beams: readonly Beam[], x: number, y: number): Beam | null {
  let best: Beam | null = null, nearest = 1
  for (const beam of beams) {
    if (x < beam.x0 || x > beam.x1) continue
    const at = beamAt(beam, x), off = Math.abs(at.y - y) / (at.h + 3)
    if (off < nearest) { best = beam; nearest = off }
  }
  return best
}

/** The words in the light that belong to a flow: the name of a group, and how many more there are. */
function wordsAt(plan: Plan, x: number, y: number): string | null {
  const { sleepers, folded } = plan.light
  return sleepers.find((s) => within(standOf(s), x, y))?.flow ?? folded.find((f) => within({ x: f.x - 4, y: f.y - LINE / 2, w: 54, h: LINE }, x, y))?.flow ?? null
}

const LEFT_WIDTH = 100
/** What a flow left before a row. The words stand over the end of its light, and a hand has hold of that end by them. */
const leftAt = (plan: Plan, x: number, y: number): Left | undefined =>
  plan.light.left.find(({ at }) => at !== null && within({ x: at.x - LEFT_WIDTH, y: at.y - LINE * 0.7, w: LEFT_WIDTH, h: LINE * 1.4 }, x, y))

export function thingAt(plan: Plan, x: number, y: number): Thing | null {
  const letter = plan.strip.letters.find((l) => within(l, x, y))
  if (letter !== undefined) return { kind: 'ask', id: letter.ask.id }
  const { more } = plan.strip
  if (more !== null && within(more, x, y)) {
    const id = more.asks[Math.floor((x - more.x) / more.w * more.asks.length)]
    if (id !== undefined) return { kind: 'ask', id }
  }
  const keeper = keeperAt(plan, x, y)
  if (keeper !== null) return { kind: 'keeper', id: keeper }
  const flow = paneAt(plan, x, y) ?? wordsAt(plan, x, y) ?? leftAt(plan, x, y)?.flow ?? beamUnder(plan.light.beams, x, y)?.flow
  return flow === undefined ? null : { kind: 'flow', id: flow }
}

/** So near its receiver a hand has hold of the end of the light, and further back of the flow. */
const END_REACH = 170

/** The end of a line is where it leads to, the rest of it is its flow. */
function gripIn(plan: Plan, x: number, y: number): Grip | null {
  const stand = plan.light.sleepers.find((s) => within(standOf(s), x, y))
  if (stand !== undefined) return { kind: 'end', flow: stand.flow, end: stand.receiver.end.key }
  const pane = paneAt(plan, x, y)
  if (pane !== null) return { kind: 'flow', id: pane }
  const left = leftAt(plan, x, y)
  if (left !== undefined) return { kind: 'end', flow: left.flow, end: left.end }
  const beam = keeperAt(plan, x, y) === null ? beamUnder(plan.light.beams.filter((b) => !b.hint), x, y) : null
  if (beam === null) return null
  return beam.end !== null && x > beam.x1 - Math.min(END_REACH, (beam.x1 - beam.x0) / 2) ? { kind: 'end', flow: beam.flow, end: beam.end } : { kind: 'flow', id: beam.flow }
}

export function groundOf(plan: Plan, scene: LanesScene): Ground {
  const fixed = new Set(scene.flows?.flatMap((f) => f.canChange ? [] : [f.id]))
  return {
    thingAt: (x, y) => thingAt(plan, x, y),
    gripAt(x, y) {
      const grip = gripIn(plan, x, y), flow = grip === null ? null : flowOf(grip)
      return flow === null || fixed.has(flow) ? null : grip
    },
    keeperAt: (x, y) => keeperAt(plan, x, y),
    keepers: scene.keepers.map((k) => k.name),
  }
}

const box = (r: Rect): Box => ({ x: r.x, y: r.y, width: r.w, height: r.h })

export function boxOf(plan: Plan, thing: Thing): Box | null {
  if (thing.kind === 'ask') {
    const letter = plan.strip.letters.find((l) => l.ask.id === thing.id)
    if (letter !== undefined) return box(letter)
    const { more } = plan.strip
    const at = more?.asks.indexOf(thing.id) ?? -1
    if (more === null || at < 0) return null
    // The letters on the pile share its width, so that each can be pointed at.
    const w = more.w / more.asks.length
    return box({ ...more, x: more.x + at * w, w })
  }
  if (thing.kind === 'flow') {
    const { x, y, w, panes, foot } = plan.window
    const pane = panes.find((p) => p.flow.id === thing.id)
    if (pane !== undefined) return { x, y: y + pane.y, width: w, height: pane.h }
    const quarry = foot?.quarries.find((q) => q.flow.id === thing.id)
    return foot === null || quarry === undefined ? null : { x: x + quarry.x, y: y + foot.y + quarry.y, width: quarry.w, height: quarry.h }
  }
  for (const row of plan.rows) {
    if (row.keeper === thing.id) return box(row)
    const at = choirFaces(row).indexOf(thing.id)
    if (at >= 0) return { x: row.x + at * CHOIR_STEP, y: row.cy - CHOIR_FACE / 2, width: CHOIR_STEP, height: CHOIR_FACE }
  }
  const around = ({ x, y }: { readonly x: number; readonly y: number }, w: number, h: number): Box => ({ x: x - w / 2, y: y - h / 2, width: w, height: h })
  const { crowd, strip } = plan, asleep = crowd?.faces.find((f) => f.keeper === thing.id)
  const sleeper = plan.light.sleepers.find((s) => s.receiver.end.keepers.length === 1 && s.receiver.end.keepers[0] === thing.id)
  if (sleeper !== undefined && (asleep === undefined || sleeper.size > LINE)) return box(standOf(sleeper))
  if (crowd !== null && asleep !== undefined) return around(asleep, Math.max(LINE, crowd.size), Math.max(LINE, crowd.size))
  const flame = strip.flames.find((f) => f.keeper === thing.id)
  return flame === undefined ? null : around(flame, strip.flamePitch.x, strip.flamePitch.y)
}
