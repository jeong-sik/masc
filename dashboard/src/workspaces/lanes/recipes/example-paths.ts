/** A sample can follow the editor's direct cables and its two-arm verdict
 * Switch. Only the input scope and Gate can be judged here, never delivery. */
import { moduleAddrKey, outJack } from '../../../lib/patchbay-address'
import { gateLeaves } from '../../../patchbay/patchbay-gate'
import {
  evaluateGateState, parseFilterExpr, parseInJack, parseOutJack, verdictBranch, type PatchbayCable, type PatchbayGateState,
} from '../../../patchbay/patchbay-model'
import { verifierInput, type Ports } from './ports'
import type { Composition } from './wiring'

export type ExampleState = PatchbayGateState | 'outside'
export type Availability = 'unknown' | 'busy' | 'current'

export function examplePaths(composition: Composition, ports: Ports, from: string) {
  const source = parseOutJack(from)!
  const input = composition.patch.cables.filter(c =>
    c.fromJack === from || (verifierInput(from, ports) && c.fromJack === ports.verdictSource)
    || (source.port.kind === 'verdict_stopped'
      && c.fromJack === outJack(moduleAddrKey(source.owner), 'verdict_rejected')))
  const parent = new Map<string, PatchbayCable>()
  for (const line of [...input]) {
    const next = parseInJack(line.toJack)?.target
    if (next?.kind !== 'utility') continue
    const branch = source.port.kind === 'verdict_approved' ? verdictBranch.approved : verdictBranch.rejected
    const output = outJack(moduleAddrKey(next), `branch:${branch}`)
    for (const cable of composition.patch.cables.filter(c => c.fromJack === output)) {
      parent.set(cable.id, line)
      input.push(cable)
    }
  }
  const gates = input.flatMap(c => gateLeaves(c.gate))
  const watch = [...new Set(gates.flatMap(g => g.kind === 'goal_phase' ? [g.goalId] : []))]
  const idle = gates.some(g => g.kind === 'group_has_idle')
  const linked = input.some(c => parseFilterExpr(c.whenFilter).kind === 'goal')
  const decide = (availability: Availability, phases: ReadonlyMap<string, string>) => {
    const groups = availability === 'unknown' ? [] : availability === 'current' ? ports.groups
      : ports.groups.map(group => ({ ...group, members: group.members.map(m => ({ ...m, status: 'BUSY' as const })) }))
    // An empty id is a known absence. With unread links (null), the engine
    // withholds a scoped cable before asking its Gate.
    const check = (cable: PatchbayCable, id: string | null): ExampleState => {
      const filter = parseFilterExpr(cable.whenFilter)
      if (filter.kind === 'goal' && id === null) return 'dynamic'
      return filter.kind === 'goal' && filter.value !== id ? 'outside'
        : filter.kind !== 'goal' && filter.kind !== 'any' ? 'dynamic'
        : evaluateGateState(cable.gate, { groups, goalPhases: phases, approvalClear: 'dynamic' })
    }
    return (cable: PatchbayCable, id: string | null): ExampleState => {
      // The editor scopes the Switch input and puts recipient conditions on
      // its outputs. Evaluate both ends in order even if that layout changes.
      const entry = parent.get(cable.id)
      const first = entry ? check(entry, id) : 'open'
      return first === 'open' ? check(cable, id) : first
    }
  }
  return { input, parent, linked, idle, watch, decide }
}
