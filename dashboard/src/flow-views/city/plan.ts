/** Islands in a bay at night. Each flow is a road of light from its source, past everyone it reaches. */
import type { Layout, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { garlandsIn, strandsIn, type Garland } from '../kit/garland'
import { notices, type Point } from '../kit/rail'
import { routesOf, type Routes } from '../kit/routes'
import type { Box } from '../look'
import { directKeeper, type FlowScene, type SceneEnd, type SceneKeeper } from '../scene'

/** Only a single personal source can put its face on the depot. */
export function depotFor(sources: readonly SceneEnd[]) {
  const source = sources.length === 1 ? sources[0] : undefined
  if (source?.kind === 'other') return { kind: 'antenna' } as const
  const name = source && directKeeper(source)
  return name === undefined ? { kind: 'building' } as const : { kind: 'portrait', name } as const
}

export interface Resident extends Box { readonly keeper: SceneKeeper; readonly foot: Point }
export interface District extends Layout {
  readonly routes: Routes
  readonly streets: readonly Garland[]
  readonly edge: readonly Resident[]
  readonly peak: number
  readonly sign: number
}

const PAD = 11
/** From the bottom of a place to where its house stands. The words are under it. */
const WORDS = 43
const footOf = ({ x, y, width, height }: Box): Point => ({ x: x + width / 2, y: y + height - WORDS })

export function districtOf(scene: FlowScene, view: View, previous: District | null = null): District {
  const routes = routesOf(scene, previous?.routes ?? null)
  const span = view.width - 2 * PAD
  const asks = notices(scene.asks, rect(PAD, PAD, span - 204, 65), 359, 7)
  const sign = 2 * PAD + Math.max(65, asks.height)
  const bay = rect(PAD, sign + (routes.lines.length ? 14 : 57), span, view.height - sign - PAD)
  const { garlands, regions, terminals, bottom } = garlandsIn(routes, bay, {
    source: (route, continued) => continued ? { width: 104, above: 78, below: WORDS }
      : route.number === 1 ? { width: 210, above: 178, below: WORDS } : { width: 158, above: 134, below: WORDS },
    place: { width: 134, tall: 150, aside: 0, down: 150 - WORDS, radius: 54 },
    wide: { width: 168, tall: 158, aside: 0, down: 158 - WORDS, radius: 70 },
    lane: 12, between: 30, apart: 8, swing: 26, length: 700,
  }, previous?.streets)
  const strands = strandsIn(routes, garlands.length ? bottom + 16 : bay.y, PAD, span, 150, 166, 20)
  const edge = strands.regions.map(place => ({ ...place, foot: footOf(place) }))
  const peak = Math.max(1, ...routes.lines.map(l => l.flow.delivered ?? 0))
  return { routes, streets: garlands, peak, sign, edge, terminals, regions: [...asks.regions, ...regions, ...strands.regions],
    height: Math.max(view.height, strands.bottom + PAD) }
}
