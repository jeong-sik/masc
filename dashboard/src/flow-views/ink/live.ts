/** What moves on the dry painting: flames, their smoke, a delivery on its way down the water, and the line in a hand. */

import type { Pull } from '../kit/hand'
import type { Lighting } from '../kit/lighting'
import { hashOf } from '../kit/seeds'
import { Strokes, type Point } from './brush'
import type { Board } from './board'
import { FLAME, shapeOf } from './candle'
import type { Area, Easel, Mesh } from './easel'
import { pigmentOf } from './inks'
import { FLAME_FS, SMOKE_FS, SQUARE_VS } from './live-shaders'
import { smokeOf } from './marks'
import type { Plan } from './plan'
import type { Stand } from './shore'

/** New work on its way: which water it runs down, and since when. */
export interface Wave { readonly key: string; readonly at: number }
/** Pixels a second. */
const SPEED = 330
/** How long a candle takes to flare up when something reaches it. */
const FLARE_MS = 500

interface Fire { readonly stand: Stand; readonly area: Area; readonly smoke: Area | null; readonly size: number }

export function liveOn(easel: Easel, board: Board) {
  const { gl, gpu, use, blend } = easel, flameP = easel.program(SQUARE_VS, FLAME_FS), smokeP = easel.program(SQUARE_VS, SMOKE_FS)
  let line: { readonly mesh: Mesh; readonly area: Area } | null = null, before: readonly Area[] = []
  const flared = new Map<string, number>()

  const firesOf = (plan: Plan, unix: number, now: number): Fire[] => [...plan.stands.values()].flatMap((stand) => {
    const { keeper, lot } = stand
    if (keeper.activity !== 'turning') return []
    const looks = plan.candle(keeper.name), { h } = shapeOf(looks, keeper.activity), { u, x } = lot, flare = Math.max(0, 1 - (now - (flared.get(keeper.name) ?? -FLARE_MS)) / FLARE_MS), size = 22 * (looks?.flameSize ?? 1) * u * (1 + 0.3 * flare), y = lot.foot - (h + 2) * u
    const long = smokeOf(stand, unix, plan.candle), wide = Math.min(72, 30 * u + 14)
    return [{ stand, size, area: { x: x - size * 1.2, y: y - size * 1.58, w: size * 2.4, h: size * 1.9 }, smoke: lot.row === 'boat' ? null : { x: x - wide / 2, y: y - size * 0.8 - long, w: wide, h: long } }]
  })

  return {
    flare(keeper: string, now: number) { flared.set(keeper, now) },
    /** The line in the hand is painted again each time the hand moves. */
    hold(plan: Plan, pull: Pull | null, tint: number) {
      if (line !== null) { line.mesh.free(); line = null }
      if (pull === null) return
      const { grip, x, y } = pull, flow = grip.kind === 'end' ? grip.flow : grip.kind === 'flow' ? grip.id : null
      const peak = plan.peaks.find((p) => p.flow.id === flow), stone = plan.stones.find((s) => s.flow.id === flow), from: Point = peak !== undefined ? [peak.x, plan.room.foot - Math.min(peak.h * 0.3, 40), 0.3] : [stone === undefined ? x : stone.x + 10, stone === undefined ? y : stone.y - 4, 0.4]
      const sag = Math.min(80, Math.hypot(x - from[0], y - from[1]) * 0.18), points: Point[] = [from, [from[0] + (x - from[0]) * 0.18, from[1] + (y - from[1]) * 0.42 + sag * 0.5, 0.8], [from[0] + (x - from[0]) * 0.66, from[1] + (y - from[1]) * 0.8 + sag * 0.4, 1], [x, y, 1.15]]
      const xs = points.map((p) => p[0]), ys = points.map((p) => p[1]), pad = 90
      line = {
        mesh: easel.mesh(new Strokes().add(points, { w: 7, kind: 'stream', dens: 1.1, wet: 1, dry: [0, 0.5], head: 0.6, tail: 0.9, bristle: 0.7, rim: 0, grain: 0.5, seed: tint + 3 })),
        area: { x: Math.min(...xs) - pad, y: Math.min(...ys) - pad, w: Math.max(...xs) - Math.min(...xs) + pad * 2, h: Math.max(...ys) - Math.min(...ys) + pad * 2 },
      }
    },
    /** Draws everything that moves over the part of the painting it lies on. Answers which waves have not landed yet. */
    draw(plan: Plan, l: Lighting, waves: readonly Wave[], changed: Area | null, now: number, unix: number, tint: number): readonly Wave[] {
      const { w, h } = plan.room, stage = [0, 0, w, h], common = { uView: stage, uStage: [w, h], uNoise: easel.noise, uPaper: easel.paper?.texture ?? easel.nothing }, t = 40 + now / 1000
      const fires = firesOf(plan, unix, now), running = waves.flatMap((wave) => {
        const stream = plan.streams.find((s) => s.key === wave.key), water = board.water(wave.key), s = (now - wave.at) / 1000 * SPEED
        if (stream === undefined || water === null) return []
        if (s > stream.line.length) { flared.set(stream.to, now); return [] }
        const i = Math.max(0, stream.line.along.findIndex((a) => a >= s)), p = stream.line.points[i] ?? [0, 0], reach = 60 + stream.width * 3
        return [{ wave, water, s, area: { x: p[0] - reach, y: p[1] - reach, w: reach * 2, h: reach * 2 } }]
      })
      const areas = [...fires.flatMap((f) => f.smoke === null ? [f.area] : [f.area, f.smoke]), ...running.map((r) => r.area), ...(line === null ? [] : [line.area])]
      for (const area of [...(changed === null ? [] : [changed]), ...before, ...areas]) board.copyTo(area)
      before = areas

      gpu.into(null)
      blend('glaze')
      for (const { water, s } of running) {
        if (s < 0) continue
        use(easel.stroke, { ...common, uPar: water.mesh.parameters, uMode: 3, uDrops: 0, uRocks: 0, uPx: 0.5, uOn: 1, uTint: water.item.pigment, uRun: [1e5, s], uFront: easel.nothing, uMist: [0, 1] })
        water.mesh.draw()
      }
      if (line !== null) {
        use(easel.stroke, { ...common, uPar: line.mesh.parameters, uMode: 3, uDrops: 0, uRocks: 0, uPx: 0.5, uOn: 1, uTint: pigmentOf(tint), uRun: [1e5, -1000], uFront: easel.nothing, uMist: [0, 1] })
        line.mesh.draw()
      }
      for (const { stand, area, smoke, size } of fires) {
        const looks = plan.candle(stand.keeper.name), seed = hashOf(stand.keeper.name) % 97 / 13, on = l.near === stand.keeper.name ? 1.3 : board.weightOf(`k ${stand.keeper.name}`)
        if (smoke !== null) { use(smokeP, { ...common, uBox: [smoke.x, smoke.y, smoke.w, smoke.h], uT: t, uSeed: seed, uOn: on }); gpu.quad() }
        use(flameP, { ...common, uBox: [area.x, area.y, area.w, area.h], uT: t, uSeed: seed, uOn: on, uCol: FLAME[looks?.flame ?? 'ember'], uTwo: looks?.twinFlame ?? false, uSize: size, uLean: (looks?.flameLean ?? 0) * 3 })
        gpu.quad()
      }
      gl.disable(gl.BLEND)
      return running.map((r) => r.wave)
    },
    /** Whether anything here goes on by itself. */
    burns: (plan: Plan) => [...plan.stands.values()].some((s) => s.keeper.activity === 'turning'),
  }
}
