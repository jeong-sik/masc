/** The plan, as it is lit now, in the numbers the shaders read. */

import { linear } from '../kit/colour'
import { flowOf, type Pull } from '../kit/hand'
import type { Lighting } from '../kit/lighting'
import { hashOf, randomOf } from '../kit/seeds'
import type { SceneKeeper } from '../scene'
import { edgeAt, endOf, type Beam, type BeamState } from './beams'
import { MARGIN } from './cartoon'
import { meltedWax, SEAL, sealWax, WAX_PAD, type Drop } from './etch'
import type { Lit, Picture } from './light'
import type { Plan } from './plan'
import { rowParts, standAlone } from './rows'
import { tintOf } from './tints'
import type { WaxShelf } from './wax-shelf'

const DIM = { beam: 0.06, hint: 0.12, glass: 0.4, wax: 0.3, letter: 0.55, flame: 0.45 } as const

/** Lines a hand laid and the server has not answered yet. */
export function unfinished(plan: Plan, laying: readonly { readonly flow: string; readonly keeper: string }[], tints: ReadonlyMap<string, number>): Beam[] {
  return laying.flatMap(({ flow, keeper }) => {
    if (plan.light.beams.some((b) => b.flow === flow && b.keepers.length === 1 && b.keepers[0] === keeper)) return []
    const beam = beamTo(plan, flow, tints.get(flow), endAt(plan, keeper))
    return beam === null ? [] : [{ ...beam, key: `${flow}>laying>${keeper}`, keepers: [keeper], state: 'laying', strength: 1 }]
  })
}

/** Where light for this Keeper ends: at its row, else at its face beside the window or under the rows, else at its flame. */
export function endAt(plan: Plan, keeper: string): { readonly x: number; readonly y: number; readonly h: number } | null {
  const row = plan.rows.find((r) => r.keeper === keeper || r.choir.includes(keeper))
  if (row !== undefined) return { x: endOf(row), y: row.cy, h: row.second ? 3 : 8 }
  const sleeper = plan.light.sleepers.find((s) => s.receiver.end.keepers.includes(keeper))
  if (sleeper !== undefined) return { x: sleeper.x + 2, y: sleeper.y, h: 6 }
  const asleep = plan.crowd?.faces.find((f) => f.keeper === keeper)
  if (asleep !== undefined) return { x: asleep.x, y: asleep.y, h: 5 }
  const flame = plan.strip.flames.find((f) => f.keeper === keeper)
  return flame === undefined ? null : { x: flame.x, y: flame.y + 4, h: 3 }
}

function beamTo(plan: Plan, flow: string, tint: number | undefined, to: { readonly x: number; readonly y: number; readonly h: number } | null): Beam | null {
  const { window: w } = plan, pane = w.panes.find((p) => p.flow.id === flow), quarry = w.foot?.quarries.find((q) => q.flow.id === flow)
  if (tint === undefined || to === null || (pane === undefined && quarry === undefined)) return null
  const y0 = w.y + (pane?.cy ?? (w.foot?.y ?? 0) + (quarry?.y ?? 0) + (quarry?.h ?? 0) / 2), h0 = pane === undefined ? 4 : Math.min(22, pane.h * 0.4), x0 = edgeAt(w, y0)
  const x1 = Math.max(x0 + 12, to.x)
  return { key: `${flow}>hand`, flow, tint, keepers: [], end: null, x0, y0, h0, bend: x0, level: x1, x1, y1: to.y, h1: to.h, day: 0, strength: 1, dusk: 1, hint: false, thread: false, state: 'whole' }
}

export function pulledBeam(plan: Plan, pull: Pull, tint: number | undefined): Beam | null {
  const flow = flowOf(pull.grip), end = pull.over === null || !pull.takes.has(pull.over) ? null : endAt(plan, pull.over)
  return flow === null ? null : beamTo(plan, flow, tint, end ?? { x: pull.x, y: pull.y, h: 5 })
}

const lightOf = (b: Beam, shine: Lighting): number => b.hint && shine.whole ? DIM.hint : shine.line(b.flow, b.keepers) ? 1 : b.hint ? 0 : DIM.beam

const STATE = { whole: 0, mist: 1, broken: 2, laying: 3 } as const satisfies Record<BeamState, number>

const seedOf = (key: string) => hashOf(key) % 997 / 997

function courseOf(b: Beam): readonly number[] {
  const [r, g, blue] = linear(tintOf(b.tint).light)
  return [b.y0, b.h0, b.y1, b.h1, b.x0, b.bend, b.level, b.x1, r * b.strength, g * b.strength, blue * b.strength]
}

export interface WaxPlace {
  readonly key: string
  readonly make: () => Drop
  readonly x: number
  readonly y: number
  readonly litBy: (shine: Lighting) => number
}

/** The wax of the rows and the seals of the letters. */
export function waxOn(plan: Plan, keepers: ReadonlyMap<string, SceneKeeper>, scale: number): readonly WaxPlace[] {
  const alone = standAlone(plan.rows), { full } = plan.wax
  const bars = plan.rows.flatMap((row): WaxPlace[] => {
    const keeper = row.keeper === null ? undefined : keepers.get(row.keeper)
    if (keeper === undefined) return []
    const { wax } = rowParts(row, alone, keeper.backlog, plan.wax), long = Math.round(wax.length)
    return long === 0 ? [] : [{
      key: `${keeper.name} ${long} ${full} ${row.large}`, make: () => meltedWax(keeper.name, long, full, row.large, scale), x: wax.x - WAX_PAD, y: wax.y - WAX_PAD,
      litBy: (shine) => shine.keeper(keeper.name) ? 1 : DIM.wax,
    }]
  })
  const seals = plan.strip.letters.flatMap(({ ask, open, x, y, w }): WaxPlace[] => !open ? [] : [{
    key: `seal ${ask.id} ${ask.canAnswer}`, make: () => sealWax(ask.id, ask.canAnswer, scale), x: x + w - SEAL - 8, y: y - 1, litBy: (shine) => shine.whole || shine.ask(ask) ? 1 : DIM.letter,
  }])
  return [...bars, ...seals]
}

export function pictureOf(plan: Plan, beams: readonly Beam[], keepers: ReadonlyMap<string, SceneKeeper>, shine: Lighting, shelf: WaxShelf, scale: number): Picture {
  const { window: w } = plan
  const level = (on: boolean, dim: number) => on ? 1 : dim

  const glass: (Lit & { readonly quarry: boolean })[] = w.panes.map((pane, i) => {
    const top = i === 0 ? -MARGIN : pane.y - 2.5, bottom = i === w.panes.length - 1 && w.foot === null ? w.h + MARGIN : pane.y + pane.h + 2.5
    return { x: -MARGIN, y: top, w: w.w + 2 * MARGIN, h: bottom - top, lit: level(shine.flow(pane.flow.id), DIM.glass), quarry: false }
  })
  if (w.foot !== null || w.panes.length === 0) {
    const top = w.panes.length === 0 ? -MARGIN : (w.foot?.y ?? 0) - 2.5
    glass.push({ x: -MARGIN, y: top, w: w.w + 2 * MARGIN, h: w.h + MARGIN - top, lit: level(shine.whole, DIM.glass), quarry: false })
  }
  for (const q of w.foot?.quarries ?? []) {
    const lit = shine.flow(q.flow.id)
    if (!shine.whole) glass.push({ x: q.x - 1, y: (w.foot?.y ?? 0) + q.y - 1, w: q.w + 2, h: q.h + 2, lit: lit ? q.kind === 'over' ? 1.3 : 5 : DIM.glass, quarry: true })
  }

  const wax = waxOn(plan, keepers, scale), baked = shelf.pieces(wax)
  const glows = plan.rows.flatMap((row) => {
    const keeper = row.keeper === null ? undefined : keepers.get(row.keeper)
    return keeper?.activity !== 'turning' ? [] : [row.x + row.face / 2, row.cy, row.large ? 290 : 90, row.large ? 290 : 90, (row.large ? 0.055 : 0.05) * level(shine.keeper(keeper.name), DIM.wax), 0, 0, 0]
  })

  const { flamePitch } = plan.strip, half = Math.min(11, flamePitch.x * 0.8, flamePitch.y * 0.62)
  return {
    window: w, glass,
    wax: wax.flatMap(({ x, y, litBy }, i) => { const piece = baked[i]; return piece === undefined ? [] : [{ x, y, w: piece.w, h: piece.h, part: piece.part, lit: litBy(shine) }] }),
    letters: plan.strip.letters.map((l) => ({ x: l.x, y: l.y, w: l.w, h: l.h, seed: seedOf(l.ask.id), lit: level(shine.whole || shine.ask(l.ask), DIM.letter) })),
    beams: new Float32Array(beams.flatMap((b) => [...courseOf(b), lightOf(b, shine), seedOf(b.key), STATE[b.state], b.thread ? 1 : 0, b.dusk])),
    glows: new Float32Array(glows),
    flames: new Float32Array(plan.strip.flames.flatMap((f) => [f.x, f.y, half, half * 1.5, f.burns === true ? 1 : 0, level(shine.keeper(f.keeper), DIM.flame) * (f.burns === null ? 0.5 : 1), seedOf(f.keeper), 0])),
  }
}

const MOST_GRAINS_A_BEAM = 24
const MOST_GRAINS = 170

/** Something that was just delivered, on its way. */
export interface Spark { readonly key: string; readonly at: number }

/** Dust hangs where light is, more of it where more went through. A spark is one delivery. */
export function dustOf(beams: readonly Beam[], shine: Lighting, before: ReadonlyMap<string, number>, sparks: readonly Spark[]): Float32Array {
  const out: number[] = [], grains = (b: Beam) => b.hint || b.day === null || b.day === 0 ? 0 : Math.max(1, Math.min(MOST_GRAINS_A_BEAM, Math.sqrt(b.day) * (b.x1 - b.x0) / 1000 * Math.min(1, b.strength)))
  const thin = Math.min(1, MOST_GRAINS / Math.max(1, beams.reduce((sum, b) => sum + grains(b), 0)))
  for (const beam of beams) {
    const course = courseOf(beam), lit = lightOf(beam, shine), was = before.get(beam.key) ?? 0, r = randomOf(beam.key)
    const long = beam.x1 - beam.x0 > 200
    const count = Math.round(grains(beam) * thin)
    for (let i = 0; i < count; i++) out.push(...course, lit, was, r(), 7 + r() * 13, (long ? 13 : 9) + r() * (long ? 15 : 9), r() * 2 - 1, 0, 0, 0)
    for (const spark of sparks) if (spark.key === beam.key) out.push(...course, Math.max(lit, 0.3) * 1.6, was * 1.6, spark.at, -420, 34, 0, 0, 0, 0)
  }
  return new Float32Array(out)
}

export const litNow = (beams: readonly Beam[], shine: Lighting): ReadonlyMap<string, number> => new Map(beams.map((b) => [b.key, lightOf(b, shine)]))
