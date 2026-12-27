import type { Box } from '../look'
import type { FlowScene, SceneFlow } from '../scene'
import type { Layout, Region, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { notices } from '../kit/rail'

export interface Programme extends Layout {
  readonly screen: Box
  readonly transmissions: Box
  readonly questions: Box
  readonly people: Box
  readonly failures: number | null
}

/** Show flows with a recorded loss first. Preserve the host order in each
 * section, including ties and flows whose delivery count is unknown. */
function transmissions(flows: readonly SceneFlow[] | null) {
  if (flows === null) return { failures: null, rows: [] }
  const lost: SceneFlow[] = [], rest: SceneFlow[] = []
  for (const flow of flows) {
    if (flow.lost !== null) lost.push(flow)
    else rest.push(flow)
  }
  return { failures: lost.length, rows: lost.concat(rest) }
}

/** The two side panels scroll with the stage. Neither determines the
 * position of a Keeper in the centre. */
export function programme(scene: FlowScene, view: View): Programme {
  const { width, height } = view
  const edge = Math.round(width * 0.02)
  const side = Math.round(width * 0.24)
  const middle = width - 2 * side - 4 * edge
  const title = 60
  const screen = rect(side + 2 * edge, 12, middle, Math.min(Math.floor(middle / 3), Math.floor(height * 0.32)))
  const left = rect(edge, 12, side, title)
  const questions = rect(width - side - edge, 12, side, title)
  const people = rect(screen.x, screen.y + screen.height, middle, title)
  const pitch = (y: number, minimum: number) => {
    const room = height - y - 10
    const n = Math.floor(room / minimum)
    return n > 0 ? room / n : minimum
  }
  const letters = notices(scene.asks, rect(questions.x, questions.y + title, side, 106), side, 0)
  const regions: Region[] = [...letters.regions]
  const { rows, failures } = transmissions(scene.flows)
  const row = pitch(left.y + title, 74)
  for (const [i, flow] of rows.entries()) {
    regions.push({ kind: 'flow', flow, ...rect(left.x, left.y + title + i * row, side, row) })
  }
  const n = Math.max(1, Math.floor(middle / 184))
  const w = middle / n, h = pitch(people.y + title, 78)
  for (const [i, keeper] of scene.keepers.entries()) {
    regions.push({ kind: 'keeper', keeper, ...rect(people.x + i % n * w,
      people.y + title + Math.floor(i / n) * h, w, h) })
  }
  const bottom = regions.reduce((y, r) => Math.max(y, r.y + r.height), people.y + title)
  return { regions, height: Math.max(height, bottom + 10), screen, people, questions, transmissions: left, failures }
}
