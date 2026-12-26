import type { Layout, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { withDrawers } from '../kit/drawers'
import { panelsIn, restIn, type Panel } from '../kit/panels'
import { routesOf, type Routes } from '../kit/routes'
import type { FlowScene, SceneKeeper } from '../scene'

export interface Inlay extends Layout {
  readonly routes: Routes
  readonly panels: readonly Panel[]
  readonly edge: ReturnType<typeof restIn>['regions']
  readonly start: number
  readonly peak: number
}

/** A turning Keeper alone wears the crown. Unknown starting time leaves the
 * base flame, with no extra height attributed to time. */
export function crown(k: SceneKeeper, unix: number, room: number) {
  if (k.activity !== 'turning') return 0
  const seconds = k.turnStartedAt === null ? 0 : Math.max(0, unix - k.turnStartedAt)
  return room * (0.38 + 0.62 * seconds / (seconds + 900))
}

export function inlayOf(scene: FlowScene, view: View, held: Inlay | null = null): Inlay {
  const routes = routesOf(scene, held?.routes ?? null)
  const edgeAt = (y: number) => restIn(routes, y, 10, view.width - 20, 75, 60)
  const { content, drawers, height } = withDrawers(view, scene.asks, 44, (start, h) => {
    const space = rect(10, start, view.width - 20, h - edgeAt(0).bottom)
    const front = panelsIn(routes, space, {
      source: line => line.number === 1 ? 210 : 133, place: 111, wide: 174, lane: 16,
      minHeight: 177, maxHeight: 326,
    })
    const edge = edgeAt(front.bottom + (front.panels.length === 0 ? 66 : 0))
    return { front, edge: edge.regions, bottom: edge.bottom, start }
  }, 77, 392, 9)
  const { front, start, edge } = content
  const peak = Math.max(1, ...routes.lines.map(l => l.flow.delivered ?? 0))
  return { routes, height, panels: front.panels, peak, edge, start,
    regions: [...front.regions, ...edge, ...drawers], terminals: front.terminals }
}
