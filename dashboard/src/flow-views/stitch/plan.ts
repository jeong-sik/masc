import type { Layout, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { panelsIn, restIn, type Panel } from '../kit/panels'
import { notices } from '../kit/rail'
import { routesOf, type Routes } from '../kit/routes'
import type { FlowScene } from '../scene'

export interface Quilt extends Layout {
  readonly routes: Routes
  readonly panels: readonly Panel[]
  readonly hem: ReturnType<typeof restIn>['regions']
  readonly head: number
}

export function quiltOf(s: FlowScene, view: View, held: Quilt | null = null): Quilt {
  const routes = routesOf(s, held?.routes ?? null)
  const top = notices(s.asks, rect(190, 7, view.width - 201, 68), 335, 7)
  const head = Math.max(82, top.height + 14)
  const shelf = (y: number) => restIn(routes, y, 0, view.width, 96, 74)
  const front = panelsIn(routes, rect(0, head, view.width, view.height - head - shelf(0).bottom), {
    source: line => line.number === 1 ? 184 : 124,
    place: 124, wide: 205, lane: 18, minHeight: 198, maxHeight: 302,
  })
  const hem = shelf(front.bottom + (front.panels.length === 0 ? 64 : 0))
  return { routes, head, panels: front.panels, hem: hem.regions, height: Math.max(view.height, hem.bottom),
    regions: [...top.regions, ...front.regions, ...hem.regions], terminals: front.terminals }
}
