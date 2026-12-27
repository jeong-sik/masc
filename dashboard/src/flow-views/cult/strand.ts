/** The wax a hand pulls out of a moon: it lags behind the hand, sags, thins, and snaps onto a candle that takes it. */

import type { Pull } from '../kit/hand'
import type { Plan } from './plan'
import { curve, sampled, type Run } from './runs'
import { inkRun, paintRun, waxFor } from './wax'
import { INK } from '../kit/candles/tints'

type Context = CanvasRenderingContext2D

const TAU = Math.PI * 2

export interface Strand { readonly step: (plan: Plan, pull: Pull, dt: number, still: boolean) => boolean; readonly paint: (g: Context, plan: Plan, pull: Pull, tint: number) => void; readonly end: () => void }

export function strandOf(): Strand {
  let tip: { x: number; y: number } | null = null, belly = { x: 0, y: 0, vx: 0, vy: 0 }

  /** Where it comes out: of its moon, or, for a sender without one, where the hand took hold. */
  const rootOf = (plan: Plan, pull: Pull) => {
    const id = pull.grip.kind === 'flow' ? pull.grip.id : pull.grip.kind === 'end' ? pull.grip.flow : null
    return plan.moons.find((m) => m.flow.id === id) ?? { x: pull.x, y: pull.y, r: 0 }
  }
  const goalOf = (plan: Plan, pull: Pull) => {
    const soul = pull.over === null || !pull.takes.has(pull.over) ? undefined : plan.souls.find((s) => s.name === pull.over)
    return soul === undefined ? { x: pull.x, y: pull.y } : { x: soul.seat.x, y: soul.top + 4 }
  }
  return {
    step(plan, pull, dt, still) {
      const root = rootOf(plan, pull), goal = goalOf(plan, pull)
      if (tip === null) { tip = { x: root.x, y: root.y }; belly = { ...tip, vx: 0, vy: 0 } }
      const near = still ? 1 : 1 - Math.exp(-dt * 26)
      tip.x += (goal.x - tip.x) * near
      tip.y += (goal.y - tip.y) * near
      const far = Math.hypot(tip.x - root.x, tip.y - root.y), rest = { x: (root.x + tip.x) / 2, y: (root.y + tip.y) / 2 + Math.max(96, 140 - far * 0.1) }
      if (still) { belly = { ...rest, vx: 0, vy: 0 }; return false }
      const h = Math.min(dt, 0.033)
      belly.vx = (belly.vx + (rest.x - belly.x) * 190 * h) * Math.exp(-h * 9)
      belly.vy = (belly.vy + (rest.y - belly.y) * 190 * h) * Math.exp(-h * 9)
      belly.x += belly.vx * h
      belly.y += belly.vy * h
      return Math.hypot(goal.x - tip.x, goal.y - tip.y) > 0.4 || Math.hypot(belly.vx, belly.vy) > 3 || Math.hypot(rest.x - belly.x, rest.y - belly.y) > 0.6
    },
    paint(g, plan, pull, tint) {
      if (tip === null) return
      const root = rootOf(plan, pull), far = Math.hypot(tip.x - root.x, tip.y - root.y) || 1, w = Math.max(14, 32 - far * 0.022), landed = pull.over !== null && pull.takes.has(pull.over)
      const start = [root.x + (belly.x - root.x) / far * root.r * 0.8, root.y + root.r * 0.55] as const, end = [tip.x, tip.y] as const, pulled = [belly.x, belly.y] as const
      const points = sampled(curve(start, [start[0] + (pulled[0] - start[0]) * 0.8, start[1] + (pulled[1] - start[1]) * 0.8], [end[0] + (pulled[0] - end[0]) * 0.8, end[1] + (pulled[1] - end[1]) * 0.8], end))
      const run: Run = { id: 'hand', flow: '', tint, on: true, end: '', keeper: '', w, wet: true, far: true, points, long: points.at(-1)?.l ?? 0, seed: 0.4, root: root.r * 0.9 + 20, side: 1, dry: false, torn: null }, wax = waxFor(tint, true, 1)
      const knob = landed ? 15 : 11
      inkRun(g, run)
      g.fillStyle = INK
      g.beginPath(); g.arc(tip.x, tip.y, knob + 4, 0, TAU); g.fill()
      paintRun(g, run, 1)
      g.fillStyle = wax.main
      g.beginPath(); g.arc(tip.x, tip.y, knob, 0, TAU); g.fill()
      g.fillStyle = wax.light
      g.beginPath(); g.arc(tip.x - knob * 0.25, tip.y - knob * 0.28, knob * 0.5, 0, TAU); g.fill()
    },
    end() { tip = null },
  }
}
