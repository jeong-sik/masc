import { carriesConnector, judgesToolCalls, type PatchbayCable, type PatchbayCableGeometry } from '../../patchbay/patchbay-model'

/** The diagram's node IDs name slots, not display names. */
export interface DiagramCable {
  readonly from: string
  readonly to: string
  readonly geometry: PatchbayCableGeometry
  readonly cable: PatchbayCable
}

export interface DiagramLink {
  readonly first: DiagramCable
  readonly cableIds: readonly string[]
}

/** Keep direction, gate and filter as part of a route. When only the ports
 *  differ one arrow can show the count in place of any one pair of ports.
 *  Never mix an unconditional path with one that waits for approval. */
export function diagramLinks(cables: readonly DiagramCable[]): readonly DiagramLink[] {
  const links = new Map<string, { first: DiagramCable; cableIds: string[] }>()
  for (const wire of cables) {
    const { from, to, geometry, cable } = wire
    // Both channel directions and a tool call are self-loops on the Keeper. Receiving a
    // message, posting a reviewed answer and running a judged call must stay distinct.
    const path = carriesConnector(cable) || judgesToolCalls(cable) ? [cable.fromJack, cable.toJack, cable.review ?? null, cable.judge ?? null] : null
    const key = JSON.stringify([from, to, geometry, cable.gate, cable.whenFilter, cable.excludeActor,
      cable.members ? [...cable.members].sort() : null, path])
    const link = links.get(key)
    if (link === undefined) links.set(key, { first: wire, cableIds: [cable.id] })
    else link.cableIds.push(cable.id)
  }
  return [...links.values()]
}
