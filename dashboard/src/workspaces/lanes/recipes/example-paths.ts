/** A sample can follow the editor's direct cables and its two-arm verdict
 * Switch. Only the input scope and Gate can be judged here, never delivery. */
import { moduleAddrKey, outJack } from '../../../lib/patchbay-address'
import { gateLeaves } from '../../../patchbay/patchbay-gate'
import {
  evaluateGateState, parseFilterExpr, parseInJack, parseOutJack, type PatchbayCable, type PatchbayGateState,
} from '../../../patchbay/patchbay-model'
import { sampleBranch, type Ports } from './ports'
import type { Composition } from './wiring'

export type ExampleState = PatchbayGateState | 'outside' | 'links-unread'
export type Availability = 'unknown' | 'busy' | 'current'

export function examplePaths(composition: Composition, ports: Ports, from: string) {
  const source = parseOutJack(from)!
  const heard = new Set([from])
  const branch = sampleBranch(from, ports)
  if (branch && ports.verdictSource) heard.add(ports.verdictSource)
  if (source.port.kind === 'verdict_stopped') heard.add(outJack(moduleAddrKey(source.owner), 'verdict_rejected'))
  // Patchbay_producer.task_voice always emits a workspace Task event.
  // A named actor also rings their own jack and their groups' jacks. A
  // workspace-only example supplies no actor, so never infer the reverse.
  const { owner, port } = source
  if ((owner.kind === 'group' || owner.kind === 'keeper') && (port.kind === 'task_submitted' || port.kind === 'task_created')) {
    heard.add(outJack('domain:tasks', port.kind))
    if (owner.kind === 'keeper') {
      for (const group of ports.groups) {
        if (group.members.some(member => member.name === owner.name)) {
          heard.add(outJack(moduleAddrKey({ kind: 'group', id: group.id }), port.kind))
        }
      }
    }
  }
  const input = composition.patch.cables.filter(c => heard.has(c.fromJack))
  const parent = new Map<string, PatchbayCable>()
  for (const line of [...input]) {
    const split = composition.verdictSplit
    if (!branch || !split || line.id !== split.input.id) continue
    const next = parseInJack(line.toJack)?.target
    if (next?.kind !== 'utility' || next.id !== split.id) continue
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
    // Patchbay_loop_laws.Cable.route: a known mismatch skips the Gate.
    // With unread links (null), a known shut Gate still decides the path.
    const check = (cable: PatchbayCable, id: string | null): ExampleState => {
      const filter = parseFilterExpr(cable.whenFilter)
      if (filter.kind === 'goal' && id !== null && filter.value !== id) return 'outside'
      if (filter.kind !== 'goal' && filter.kind !== 'any') return 'dynamic'
      const gate = evaluateGateState(cable.gate, { groups, goalPhases: phases, approvalClear: 'dynamic' })
      return filter.kind === 'goal' && id === null && gate !== 'closed' ? 'links-unread' : gate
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
