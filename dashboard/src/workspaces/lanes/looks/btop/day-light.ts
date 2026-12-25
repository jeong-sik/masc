/** Draws the skyline and the light of the hour that is still running. */

import type { LanesScene } from '../scene'
import { shade } from './colours'
import { DIM, type ShareOf } from './lit'
import type { Plan } from './plan'

type Marks = OffscreenCanvasRenderingContext2D
const DOT_GAP = 1
const BEAM_W = 240

const snap = (v: number) => Math.round(v * 2) / 2

export function drawSkyline(o: Marks, plan: Plan, share: ShareOf): void {
  const { skyline: ground, floor } = plan.head, { skyline } = plan
  if (ground === null || skyline === null) return
  const { x, pitch, columns, dot } = ground, lead = (pitch - columns * dot + DOT_GAP) / 2, size = dot - DOT_GAP
  // A half hour that was counted has a row of unlit dots under it. One that was not has nothing.
  for (const [slot, known] of skyline.known.entries()) if (known) {
    o.fillStyle = 'rgb(64,52,46)'
    for (let c = 0; c < columns; c++) o.fillRect(snap(x + slot * pitch + lead) + c * dot, floor - dot, size, size)
  }
  for (const { flow, tint, slot, column, from, dots, spark } of skyline.runs) {
    const left = snap(x + slot * pitch + lead) + column * dot, lit = Math.round(dots * share(flow, slot)), tall = Math.min(1, dots / 34)
    for (let i = 0; i < dots; i++) {
      const rel = (i + 3) / (dots + 2), t = spark ? 0.64 + 0.05 * Math.min(4, i) : Math.min(1, (0.68 + 0.3 * tall) * Math.min(1, rel) ** 1.25)
      const y = floor - (from + i + 1) * dot
      o.globalAlpha = i < lit ? 0.5 : DIM * 0.5
      o.fillStyle = shade(tint, t * 0.5)
      o.fillRect(left, y, dot, dot)
      o.globalAlpha = i < lit ? 1 : DIM
      o.fillStyle = shade(tint, t)
      o.fillRect(left, y, size, size)
    }
  }
  o.globalAlpha = 1
}

/** The light of now hangs from the clock at the end of the day, and the skyline's own light ends softly under the ground. */
export function finishSky(page: CanvasRenderingContext2D, plan: Plan, bottom: number, now: boolean): void {
  const { floor } = plan.head, end = page.createLinearGradient(0, floor, 0, bottom)
  end.addColorStop(0, 'rgba(0,0,0,0)')
  end.addColorStop(1, '#000')
  page.globalCompositeOperation = 'destination-out'
  page.fillStyle = end
  page.fillRect(0, floor, plan.width, bottom - floor)
  if (now) {
    const x = plan.width - plan.side + 1, top = plan.head.numbers.bottom - 26
    page.globalCompositeOperation = 'lighter'
    for (const [reach, strength] of [[1.4, 0.95], [9, 0.34], [BEAM_W / 2, 0.1]] as const) {
      const wide = page.createLinearGradient(x - reach, 0, x + reach, 0)
      for (let i = 0; i <= 8; i++) { const off = Math.abs(i / 4 - 1); wide.addColorStop(i / 8, `rgba(255,${Math.round(238 - off * 60)},${Math.round(208 - off * 120)},${(strength * (1 - off) ** 2).toFixed(3)})`) }
      page.fillStyle = wide
      // Brighter towards the ground, where the new deliveries land.
      for (let y = top; y < floor; y += 4) { page.globalAlpha = Math.min(1, (y - top) / (floor - top) * 1.3); page.fillRect(x - reach, y, reach * 2, 4) }
    }
    page.globalAlpha = 1
  }
  page.globalCompositeOperation = 'source-over'
}

export const dayTotal = (scene: LanesScene): number | null => {
  const known = (scene.flows ?? []).flatMap((f) => f.delivered ?? [])
  return known.length === 0 ? null : known.reduce((a, b) => a + b, 0)
}
