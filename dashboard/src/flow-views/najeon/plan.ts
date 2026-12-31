import type { Layout, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { withDrawers } from '../kit/drawers'
import { garlandsIn, strandsIn, type Garland } from '../kit/garland'
import { routesOf, type Routes } from '../kit/routes'
import { turnSeconds, type FlowScene, type SceneKeeper } from '../scene'

export interface Inlay extends Layout {
  readonly routes: Routes
  readonly sprays: readonly Garland[]
  readonly edge: ReturnType<typeof strandsIn>['regions']
  readonly start: number
  readonly peak: number
}

/** A turning Keeper alone wears the crown. Unknown starting time leaves the
 * base flame, with no extra height attributed to time. */
export function crown(k: SceneKeeper, unix: number, room: number) {
  if (k.activity !== 'turning') return 0
  const seconds = turnSeconds(k, unix) ?? 0
  return room * (0.38 + 0.62 * seconds / (seconds + 900))
}

export function inlayOf(scene: FlowScene, view: View, held: Inlay | null = null): Inlay {
  const routes = routesOf(scene, held?.routes ?? null)
  const edgeAt = (y: number) => strandsIn(routes, y, 22, view.width - 44, 92, 76, 10)
  const { content, drawers, height } = withDrawers(view, scene.asks, 44, (start, h) => {
    const space = rect(22, start + 8, view.width - 44, h - edgeAt(0).bottom)
    const front = garlandsIn(routes, space, {
      source: (line, continued) => continued ? { width: 96, above: 84, below: 20 }
        : line.number === 1 ? { width: 276, above: 206, below: 52 } : { width: 160, above: 138, below: 44 },
      place: { width: 126, tall: 142, aside: 12, down: 62, radius: 38 },
      wide: { width: 186, tall: 154, aside: 34, down: 68, radius: 46 },
      lane: 20, between: 24, apart: 4, swing: 30, length: 560,
    }, held?.sprays)
    const edge = edgeAt(front.bottom + (front.garlands.length === 0 ? 66 : 26))
    return { front, edge: edge.regions, bottom: edge.bottom, start }
  }, 77, 392, 9)
  const { front, start, edge } = content
  const peak = Math.max(1, ...routes.lines.map(l => l.flow.delivered ?? 0))
  return { routes, height, sprays: front.garlands, peak, edge, start,
    regions: [...front.regions, ...edge, ...drawers], terminals: front.terminals }
}
