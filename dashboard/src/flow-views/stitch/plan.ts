/** Bobbins and hoops on a pieced cloth. Its layout is that of the other winding pictures. */
import type { Layout, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { garlandsIn, strandsIn, type Garland } from '../kit/garland'
import { notices } from '../kit/rail'
import { routesOf, type Routes } from '../kit/routes'
import type { FlowScene } from '../scene'

export interface Quilt extends Layout {
  readonly routes: Routes
  readonly vines: readonly Garland[]
  readonly hem: ReturnType<typeof strandsIn>['regions']
  readonly head: number
}

export function quiltOf(s: FlowScene, view: View, held: Quilt | null = null): Quilt {
  const routes = routesOf(s, held?.routes ?? null)
  const top = notices(s.asks, rect(190, 9, view.width - 203, 66), 335, 9)
  const head = Math.max(84, top.height + 18)
  const front = garlandsIn(routes, rect(18, head + 24, view.width - 36, view.height - head - 40), {
    source: (route, continued) => continued ? { width: 112, above: 62, below: 40 }
      : route.number === 1 ? { width: 214, above: 124, below: 98 } : { width: 156, above: 100, below: 74 },
    place: { width: 138, tall: 146, aside: 0, down: 68, radius: 55 },
    wide: { width: 206, tall: 146, aside: 0, down: 68, radius: 89 },
    lane: 16, between: 40, apart: 18, swing: 24, length: 640,
  }, held?.vines)
  const hem = strandsIn(routes, front.bottom + (front.garlands.length === 0 ? 64 : 30), 12, view.width - 24, 116, 96, 9)
  return { routes, head, vines: front.garlands, hem: hem.regions, height: Math.max(view.height, hem.bottom + 14),
    regions: [...top.regions, ...front.regions, ...hem.regions], terminals: front.terminals }
}
