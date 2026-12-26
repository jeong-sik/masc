/**
 * Which of the `FLOW_TINTS` colours a flow has.
 *
 * A flow takes the first free colour when it is first seen and keeps it, whatever comes, goes or grows busier
 * beside it. The colours are kept in this browser: they say how this reader tells flows apart, not what a flow is.
 */

import { persistentSignal } from '../../../lib/persisted-ui-signal'
import { FLOW_TINTS } from '../../../flow-views/scene'

/** Flow id → colour. A map, not an object: a flow id is any slug, and `constructor` is one. */
export type FlowTints = ReadonlyMap<string, number>

/**
 * The colours once exactly these flows are there. A flow that is gone gives its colour back. A new one takes the
 * first colour that the fewest flows have, which is a free one while there is any. The same map when nothing changes.
 */
export function tintFlows(kept: FlowTints, flowIds: readonly string[]): FlowTints {
  const here = new Set(flowIds)
  if (here.size === kept.size && flowIds.every((id) => kept.has(id))) return kept
  const tints = new Map([...kept].filter(([id]) => here.has(id)))
  const flowsOf = Array.from({ length: FLOW_TINTS }, () => 0)
  const take = (id: string, tint: number) => {
    tints.set(id, tint)
    flowsOf[tint] = (flowsOf[tint] ?? 0) + 1
  }
  for (const [id, tint] of [...tints]) take(id, tint)
  for (const id of here) {
    if (!tints.has(id)) take(id, flowsOf.indexOf(Math.min(...flowsOf)))
  }
  return tints
}

/** An entry that names no colour is dropped, so its flow gets one as if it were new. */
export function parseFlowTints(raw: string): FlowTints {
  const value: unknown = JSON.parse(raw)
  const tints = new Map<string, number>()
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return tints
  for (const [id, tint] of Object.entries(value)) {
    if (typeof tint === 'number' && Number.isInteger(tint) && tint >= 0 && tint < FLOW_TINTS) tints.set(id, tint)
  }
  return tints
}

export const keptFlowTints = persistentSignal<FlowTints>({
  key: 'dashboard:lanes-flow-tints',
  defaultValue: new Map(),
  serialize: (tints) => JSON.stringify(Object.fromEntries(tints)),
  deserialize: parseFlowTints,
})
