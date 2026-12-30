/** Read the selected output's server contract. A gate or switch forwards
 * its inputs, so its fields follow the current draft, including unsaved edits. */
import {
  parseFilterExpr, parseInJack, parseOutJack, parseSwitchBranches,
  type LocalOutput, type ParsedOutJack, type PatchbayCable, type PatchbaySnapshot,
  type PatchbayUtility, type SignalFields,
} from './patchbay-model'

type Inventory = Pick<PatchbaySnapshot, 'outJacks' | 'localSignals'>

function localOutput({ owner, port }: ParsedOutJack): LocalOutput | null {
  if (owner.kind === 'panel' && port.kind === 'all') return 'PANEL_ALL'
  switch (port.kind) {
    case 'panel_settled': return 'PANEL_SETTLED'
    case 'panel_degraded': return 'PANEL_DEGRADED'
    case 'walk_answered': return 'WALK_ANSWERED'
    case 'walk_blocked': return 'WALK_BLOCKED'
    case 'walk_failed': return 'WALK_FAILED'
    default: return null
  }
}

// A filter on the way into a utility can rule out one of its inputs.
// A blocked input supplies no fields. An unknown one cannot justify a choice.
function through(fields: SignalFields, filter: string): SignalFields | null {
  const { kind, value } = parseFilterExpr(filter)
  if (kind === 'any') return fields
  if (kind === 'custom' || !fields.filters.includes(kind)) return null
  if (kind === 'verdict_approved' || kind === 'verdict_rejected') {
    const opposite = kind === 'verdict_approved' ? 'verdict_rejected' : 'verdict_approved'
    return { ...fields, filters: fields.filters.filter(f => f !== opposite) }
  }
  if (kind === 'tool') {
    if (fields.tools && !fields.tools.includes(value)) return null
    return { ...fields, tools: [value] }
  }
  // A task can link several goals. A match on one does not remove the rest.
  if (kind === 'goal' && fields.goals && !fields.goals.includes(value)) return null
  return fields
}

function combine(inputs: readonly SignalFields[]): SignalFields | null {
  if (!inputs.length) return null
  const choices = (filter: 'tool' | 'goal', field: 'tools' | 'goals') => {
    const carrying = inputs.filter(input => input.filters.includes(filter))
    if (carrying.some(input => !input[field])) return undefined
    return [...new Set(carrying.flatMap(input => input[field] ?? []))]
  }
  return {
    canNameActor: inputs.some(input => input.canNameActor),
    filters: [...new Set(inputs.flatMap(input => input.filters))],
    tools: choices('tool', 'tools'),
    goals: choices('goal', 'goals'),
  }
}

export function signalReader(inventory: Inventory | null) {
  const offered = new Map(inventory?.outJacks.map(entry => [entry.jack, entry.signalFields]))
  return (jack: string, cables: readonly PatchbayCable[] = [], utilities: readonly PatchbayUtility[] = []): SignalFields | null => {
    const path = new Set<string>()
    const resolved = new Map<string, SignalFields | null>()
    const visit = (address: string): SignalFields | null => {
      if (path.has(address)) return null
      if (resolved.has(address)) return resolved.get(address) ?? null
      const source = parseOutJack(address)
      if (!source) return null
      const { owner, port } = source
      if (owner.kind !== 'utility') {
        const local = localOutput(source)
        if (local) return inventory?.localSignals?.get(local) ?? null
        const fields = offered.get(address)
        if (!fields) return null
        if (owner.kind === 'tool') return { ...fields, tools: [owner.name] }
        if (owner.kind === 'goal') return { ...fields, goals: [owner.id] }
        return fields
      }
      const utility = utilities.find(u => u.id === owner.id)
      const branch = utility?.kind === 'SWITCH' && port.kind === 'switch_branch'
        ? parseSwitchBranches(utility).find(b => b.name === port.branch)?.filter
        : utility?.kind === 'GATE' && port.kind === 'utility_fire' ? 'any' : null
      if (!branch) return null
      path.add(address)
      const inputs: SignalFields[] = []
      for (const cable of cables) {
        const inlet = parseInJack(cable.toJack)
        if (inlet?.target.kind !== 'utility' || inlet.target.id !== owner.id || inlet.port.kind !== 'utility_trigger') continue
        const upstream = visit(cable.fromJack)
        if (!upstream) {
          path.delete(address)
          return null
        }
        const incoming = through(upstream, cable.whenFilter)
        const passing = incoming && through(incoming, branch)
        if (passing) inputs.push(passing)
      }
      path.delete(address)
      const result = combine(inputs)
      resolved.set(address, result)
      return result
    }
    return visit(jack)
  }
}

export type ReadSignal = ReturnType<typeof signalReader>
