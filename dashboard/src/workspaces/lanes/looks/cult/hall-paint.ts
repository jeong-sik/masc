/** The hall with its wax and its moons, by how brightly each of them is lit. */

import type { Run } from './runs'
import { paintWound } from './marks'
import type { Plan } from './plan'
import type { Stone } from './stone'
import { inkMoon, inkRun, paintMoon, paintRun } from './wax'

type Context = CanvasRenderingContext2D

export interface HallLight { readonly hall: number; readonly flow: (id: string) => number; readonly run: (run: Run) => number; readonly wound: (flow: string, keeper: string) => number }

export function paintHall(g: Context, plan: Plan, stone: Stone, light: HallLight): void {
  const { width, height } = plan, all = () => { g.drawImage(stone.sheet.canvas, 0, 0, width, height) }
  g.globalAlpha = 1
  all()
  if (light.hall < 1) {
    const veil = 0.7 * (1 - light.hall)
    g.fillStyle = `rgb(21 4 18 / ${veil})`
    g.fillRect(0, 0, width, height)
    for (const { flows, path } of stone.arches) {
      const on = Math.max(0, ...flows.map(light.flow))
      if (on < 0.05) continue
      g.save()
      g.clip(path)
      g.globalAlpha = on
      all()
      g.restore()
    }
  }
  g.lineCap = 'round'
  g.lineJoin = 'round'
  // The lit over the dim, and in each of them the largest moon over the others.
  const order = [...plan.moons].sort((a, b) => a.r - b.r)
  for (const lit of [false, true]) for (const moon of order) {
    const on = light.flow(moon.flow.id), runs = plan.runs.filter((r) => r.flow === moon.flow.id && !r.far && (light.run(r) > 0.5) === lit)
    for (const run of runs) inkRun(g, run)
    if ((on > 0.5) === lit) inkMoon(g, moon)
    for (const run of runs) paintRun(g, run, light.run(run))
    if ((on > 0.5) === lit) paintMoon(g, moon, on)
  }
  // What leads far is a thin thread, and only while somebody asks for it.
  for (const run of plan.runs) {
    const on = run.far ? light.run(run) : 0
    if (on < 0.05) continue
    g.globalAlpha = on
    inkRun(g, run)
    paintRun(g, run, 1)
    g.globalAlpha = 1
  }
  for (const wound of plan.wounds) paintWound(g, wound, wound.keeper === null ? light.flow(wound.flow) : light.wound(wound.flow, wound.keeper))
}
