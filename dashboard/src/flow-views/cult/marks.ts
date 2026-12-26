/** What stands on a flow beside its amount: that it lost its newest event, belongs to somebody else, or is switched off. */

import type { SceneFlow } from '../scene'
import { HORNED } from './arches'
import type { Moon } from './moons'
import type { Run } from './runs'
import { BLOOD, BONE, INK, sunk } from '../kit/candles/tints'

type Context = CanvasRenderingContext2D

const TAU = Math.PI * 2, IRON = '#b9a8d6', IRON_SHADE = '#7d6aa3', BRASS = '#ffc531', BRASS_SHADE = '#b9771b'

/** A wound: the place where an event broke off. */
export interface Wound { readonly flow: string; readonly keeper: string | null; readonly x: number; readonly y: number; readonly r: number }

/** A flow that lost its newest event is wounded where its wax tears, or on the moon itself while no wax can be seen. */
export function woundsOf(moons: readonly Moon[], runs: readonly Run[]): readonly Wound[] {
  return moons.flatMap((moon): Wound[] => {
    if (moon.flow.lost === null) return []
    const torn = runs.filter((run) => run.flow === moon.flow.id && run.torn !== null && !run.far).flatMap((run) => run.torn === null ? [] : [{ flow: run.flow, keeper: run.keeper, x: run.torn.x, y: run.torn.y, r: 13 }])
    const r = moon.r < 14 ? 5.5 : moon.r < 20 ? 8 : 12
    return torn.length > 0 ? torn : [{ flow: moon.flow.id, keeper: null, x: moon.x + moon.r * 0.74 + r * 0.3, y: moon.y + moon.r * 0.66 + r * 0.2, r }]
  })
}

/** A burst of blood with a stroke and a dot in it. */
export function paintWound(g: Context, { x, y, r }: Wound, light: number): void {
  const burst = (grow: number) => {
    g.beginPath()
    for (let i = 0; i < 18; i++) { const a = i / 18 * TAU - 0.2, far = (i % 2 === 0 ? r * (i % 4 === 0 ? 1.42 : 1.2) : r * 0.86) + grow; g.lineTo(x + far * Math.cos(a), y + far * Math.sin(a)) }
    g.closePath()
    g.fill()
  }
  g.fillStyle = INK
  burst(3.4)
  g.fillStyle = sunk(BLOOD, light)
  burst(0)
  g.fillStyle = sunk(BONE, light)
  g.beginPath(); g.moveTo(x - r * 0.24, y - r * 0.72); g.lineTo(x + r * 0.24, y - r * 0.72); g.lineTo(x + r * 0.1, y + r * 0.18); g.lineTo(x - r * 0.1, y + r * 0.18); g.fill()
  g.beginPath(); g.arc(x, y + r * 0.5, Math.max(1.5, r * 0.17), 0, TAU); g.fill()
}

/** The crack in a moon that lost its newest event. It stays in the rim, away from the number. */
export function paintCrack(g: Context, { x, y, r }: Moon): void {
  const at = (a: number, far: number) => [x + r * far * Math.cos(a), y + r * far * Math.sin(a)] as const, inner = r < HORNED ? 0.42 : 0.72
  g.strokeStyle = INK
  g.lineJoin = 'miter'
  for (const [a, wide] of [[0.72, 0.075], [-2.5, 0.05]] as const) {
    g.lineWidth = Math.max(1.8, r * wide)
    g.beginPath()
    for (const [i, off] of [0, 0.12, -0.08, 0.1, 0].entries()) g.lineTo(...at(a + off, 1.02 - (1.02 - inner) * i / 4))
    g.stroke()
  }
  g.lineJoin = 'round'
}

/** Whether a hand of this person may lead a line out of it. */
export const isLocked = (flow: SceneFlow): boolean => !flow.canChange

/** The moon of somebody else lies in chains. */
export function paintChains(g: Context, { x, y, r }: Moon, light: number): void {
  const long = Math.min(17, Math.max(8, r * 0.24)), ring = r + 1, count = Math.max(8, Math.round(ring * TAU / long / 2) * 2), step = TAU / count, iron = sunk(IRON, light), shade = sunk(IRON_SHADE, light)
  // Beside the number of a small moon a link would read as a nought.
  const clear = (i: number) => r >= HORNED || Math.abs(Math.sin(i * step)) > 0.62
  if (r >= 13) for (const odd of [1, 0]) for (let i = odd; i < count; i += 2) {
    if (!clear(i)) continue
    g.save()
    g.translate(x + ring * Math.cos(i * step), y + ring * Math.sin(i * step))
    g.rotate(i * step + Math.PI / 2)
    // Every second link is seen from its edge.
    for (const [colour, grow] of [[INK, 2.2], [odd === 1 ? shade : iron, 0]] as const) {
      g.fillStyle = colour
      g.strokeStyle = colour
      if (odd === 1) { g.beginPath(); g.ellipse(0, 0, long * 0.62 + grow, long * 0.13 + grow, 0, 0, TAU); g.fill() }
      else { g.lineWidth = long * 0.2 + 2 * grow; g.beginPath(); g.ellipse(0, 0, long * 0.56, long * 0.27, 0, 0, TAU); g.stroke() }
    }
    g.restore()
  }
  const s = Math.min(26, Math.max(10, r * 0.44)), a = r < 13 ? 2.5 : 2.2, cx = x + ring * Math.cos(a), cy = y + ring * Math.sin(a) + s * 0.2
  for (const [colour, grow] of [[INK, 2.4], [iron, 0]] as const) { g.strokeStyle = colour; g.lineWidth = s * 0.17 + 2 * grow; g.beginPath(); g.arc(cx, cy - s * 0.36, s * 0.27, Math.PI, 0); g.lineTo(cx + s * 0.27, cy); g.moveTo(cx - s * 0.27, cy - s * 0.36); g.lineTo(cx - s * 0.27, cy); g.stroke() }
  const body = (grow: number) => { g.beginPath(); g.roundRect(cx - s * 0.5 - grow, cy - s * 0.32 - grow, s + 2 * grow, s * 0.8 + 2 * grow, s * 0.18 + grow); g.fill() }
  g.fillStyle = INK
  body(2.6)
  g.fillStyle = sunk(BRASS, light)
  body(0)
  g.fillStyle = sunk(BRASS_SHADE, light)
  g.fillRect(cx - s * 0.42, cy + s * 0.26, s * 0.84, s * 0.13)
  g.fillStyle = INK
  g.beginPath(); g.arc(cx, cy - s * 0.02, s * 0.13, 0, TAU); g.fill()
  g.fillRect(cx - s * 0.055, cy, s * 0.11, s * 0.24)
}
