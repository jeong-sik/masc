/** A province for each source, a fortress at each destination. The roster
 * keeps a separate, reachable place for everyone, including people off-map. */
import type { Layout, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { withDrawers } from '../kit/drawers'
import { panelsIn, type Panel } from '../kit/panels'
import { byWork, hold } from '../kit/places'
import { routesOf, type Routes } from '../kit/routes'
import type { Box } from '../look'
import { isPresent, type FlowScene, type SceneKeeper } from '../scene'

export interface Officer extends Box {
  readonly kind: 'keeper'
  readonly keeper: SceneKeeper
  readonly full: boolean
}

export interface Atlas extends Layout {
  readonly routes: Routes
  readonly provinces: readonly Panel[]
  readonly officers: readonly Officer[]
  readonly roll: Box
  readonly area: Box
  readonly peak: number
}

const PAD = 8, TITLE = 42, LABEL = 30

function muster(s: FlowScene, old: Atlas | null, x: number, y: number, width: number) {
  const byName = new Map(s.keepers.map(k => [k.name, k]))
  const officers: Officer[] = []
  let top = y + LABEL
  for (const full of [true, false]) {
    const across = Math.max(1, Math.floor(width / (full ? 121 : 82)))
    const h = full ? 123 : 66
    const names = s.keepers.filter(k => isPresent(k) === full).sort(byWork).map(k => k.name)
    const prior = old?.officers.filter(o => o.full === full).map(o => o.keeper.name) ?? []
    const seats = hold(prior, names).filter((n): n is string => n !== null)
    for (const [i, name] of seats.entries()) {
      const keeper = byName.get(name)
      if (!keeper) continue
      const col = i % across, row = Math.floor(i / across)
      const left = Math.floor(width * col / across)
      const w = Math.floor(width * (col + 1) / across) - left
      officers.push({ kind: 'keeper', keeper, full, ...rect(x + left, top + row * h, w, h) })
    }
    top += Math.ceil(seats.length / across) * h
  }
  return { officers, bottom: top }
}

export function atlasOf(scene: FlowScene, view: View, previous: Atlas | null = null): Atlas {
  const width = Math.max(280, Math.floor(view.width * 0.326))
  const left = view.width - width - PAD
  const routes = routesOf(scene, previous?.routes ?? null)
  const { content, drawers, height } = withDrawers(view, scene.asks, TITLE, (y, h) => {
    const roster = muster(scene, previous, left, y, width)
    const area = rect(PAD, y, left - PAD * 2, h - PAD)
    const map = panelsIn(routes, area, {
      source: () => 134, minHeight: 190, maxHeight: 291,
      wide: 162, place: 122, lane: 10,
    })
    const bottom = Math.max(roster.bottom, map.bottom, y + h - PAD) + PAD
    return { map, officers: roster.officers, bottom,
      area: { ...area, height: bottom - y - PAD }, roll: rect(left, y, width, bottom - y - PAD) }
  }, 92, 462, PAD)
  const { map, officers, roll, area } = content
  const peak = Math.max(1, ...routes.lines.map(l => l.flow.delivered ?? 0))
  return { routes, officers, roll, area, height, peak, provinces: map.panels,
    regions: [...drawers, ...officers, ...map.regions], terminals: map.terminals }
}
