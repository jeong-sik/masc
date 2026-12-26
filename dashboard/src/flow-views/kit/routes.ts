/** Locations for drawing connections. Keep the scene's first ordering while
 * observations change. An endpoint is a module, not necessarily a person. */
import { directKeeper, sourcesOf, type FlowScene, type SceneEnd, type SceneFlow, type SceneKeeper, type SceneReceiver } from '../scene'

export interface Stop {
  readonly receiver: SceneReceiver
  /** One portrait, on the first line to this individual Keeper. A group,
   * even one with just one member, always has its own stop instead. */
  readonly keeper: SceneKeeper | null
  /** The line with the portrait, if this is a transfer. */
  readonly transfer: number | null
}

export interface Route {
  readonly flow: SceneFlow
  readonly number: number
  readonly stops: readonly Stop[]
  readonly sources: readonly SceneEnd[]
}

export interface Routes {
  readonly lines: readonly Route[]
  /** No personal address on a line. They may still receive a broadcast. */
  readonly others: readonly SceneKeeper[]
  /** All real addresses that reach a person, including groups. */
  readonly incoming: ReadonlyMap<string, ReadonlySet<number>>
}

export function routesOf(scene: FlowScene, previous: Routes | null): Routes {
  const flows = new Map(scene.flows?.map(f => [f.id, f]))
  const people = new Map(scene.keepers.map(k => [k.name, k]))
  const order = new Set(previous?.lines.map(line => line.flow.id).filter(id => flows.has(id)))
  for (const id of flows.keys()) order.add(id)
  const homes = new Map<string, number>(), incoming = new Map<string, Set<number>>()
  const lines: Route[] = []
  for (const id of order) {
    const flow = flows.get(id)
    if (!flow) continue
    const number = lines.length + 1
    const sources = sourcesOf(flow)
    const stops = flow.receivers.map(receiver => {
      const { end } = receiver
      for (const name of end.keepers) {
        let numbers = incoming.get(name)
        if (!numbers) { numbers = new Set(); incoming.set(name, numbers) }
        numbers.add(number)
      }
      const name = directKeeper(end)
      const transfer = name === undefined ? null : homes.get(name) ?? null
      const keeper = name !== undefined && transfer === null ? people.get(name) ?? null : null
      if (keeper) homes.set(keeper.name, number)
      return { receiver, keeper, transfer }
    })
    lines.push({ flow, number, sources, stops })
  }
  const others = scene.keepers.filter(k => !homes.has(k.name))
  return { lines, others, incoming }
}

/** Each address is shown once, even if many events leave it. */
export function sourceName(line: Route) {
  const first = line.sources[0]
  return first === undefined ? line.flow.holdsRules ? '승인 규칙' : '선 없음'
    : first.title + (line.sources.length > 1 ? ` 외 ${line.sources.length - 1}곳` : '')
}
