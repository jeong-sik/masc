/** Which Goals a cable shows in the rack and the flow views. Delivery is decided by the server. */
import { moduleAddrKey, outJack, receiverOf, senderOf, type ParsedModuleAddr } from '../lib/patchbay-address'
import { gateLeaves } from './patchbay-gate'
import {
  groupFileUnread, parseFilterExpr, parseSwitchBranches, type PatchbayCable, type PatchbayGoalGroups,
  type PatchbayPatch, type PatchbaySnapshot,
} from './patchbay-model'

/** Keep an undecided cable visible without assigning it to any named Goal. */
export const unreadGroupGoals = Symbol('unread group goals')
type FilterGoal = string | typeof unreadGroupGoals

/** A null entry means an input without a Goal also uses this cable. Hiding all named Goals must leave it. */
export type SignalGoal = FilterGoal | null

type GoalSelection = readonly FilterGoal[] | undefined
type End = ParsedModuleAddr | null

/** An explicit filter, including one with an empty selection, overrides both endpoints' affiliations. */
function selection(from: End, branch: GoalSelection, filter: GoalSelection): GoalSelection {
  if (from?.kind === 'goal') {
    // A measurement has one Goal. A group filter cannot broaden this source.
    const possible = filter === undefined || filter.includes(from.id) || filter.includes(unreadGroupGoals)
    return possible ? [from.id] : []
  }
  if (branch !== undefined && filter !== undefined) {
    // A Task can refer to several Goals and satisfy both conditions.
    return branch.length === 0 || filter.length === 0 ? [] : [...branch, ...filter]
  }
  return branch ?? filter
}

function atGate(gate: string | null) {
  return gateLeaves(gate).flatMap(g => g.kind === 'goal_phase' ? [g.goalId] : [])
}

/** Follow a signal through utilities in its own patch. A Keeper or a domain can send many
 * independent events. A cable touching one never gives its Goals to the other cables there. */
function followPatch(
  patch: PatchbayPatch,
  targets: (raw: string) => GoalSelection,
  affiliations: (end: End) => readonly string[],
  links: Map<PatchbayCable, ReadonlySet<SignalGoal>>,
) {
  const branches = new Map<string, readonly FilterGoal[]>()
  const gates = new Map<string, readonly string[]>()
  for (const utility of patch.utilities) {
    if (utility.kind === 'GATE') gates.set(utility.id, atGate(utility.gate))
    if (utility.kind !== 'SWITCH') continue
    const address = moduleAddrKey({ kind: 'utility', id: utility.id })
    for (const branch of parseSwitchBranches(utility)) {
      const goals = targets(branch.filter)
      if (goals !== undefined) branches.set(outJack(address, `branch:${branch.name}`), goals)
    }
  }
  const related = (end: End) => end?.kind === 'utility' ? gates.get(end.id) ?? [] : affiliations(end)

  type Output = { to: End; goals: Set<SignalGoal> }
  const outputs = new Map<string, Output[]>()
  const seen = new Map<string, Set<SignalGoal>>()
  const pending: { at: string; goal: SignalGoal }[] = []
  function receive(to: End, goal: SignalGoal) {
    if (to?.kind !== 'utility') return
    const known = seen.get(to.id) ?? new Set<SignalGoal>()
    if (known.has(goal)) return
    known.add(goal)
    seen.set(to.id, known)
    pending.push({ at: to.id, goal })
  }

  for (const cable of patch.cables) {
    const from = senderOf(cable.fromJack), to = receiverOf(cable.toJack)
    const ids = selection(from, branches.get(cable.fromJack), targets(cable.whenFilter))
    const goals = new Set<SignalGoal>(ids ?? [...related(from), ...related(to), ...atGate(cable.gate)])
    links.set(cable, goals)
    if (from?.kind === 'utility' && ids === undefined) {
      const next = outputs.get(from.id) ?? []
      next.push({ to, goals })
      outputs.set(from.id, next)
    } else if (ids === undefined && goals.size === 0) {
      // Only an unrestricted input can bring a signal without a Goal.
      receive(to, null)
    }
    for (const goal of goals) receive(to, goal)
  }

  // Collect every outgoing cable first. A later input can reach an earlier branch.
  // Each (utility, Goal) pair enters the queue once, even on converging paths.
  for (const { at, goal } of pending) {
    for (const output of outputs.get(at) ?? []) {
      output.goals.add(goal)
      receive(output.to, goal)
    }
  }
}

/** The scene supplies its observed roster. The rack supplies the members in the draft or preview. */
export function goalsByCable(
  { groups, patches, refusedGroups }: PatchbayGoalGroups & Pick<PatchbaySnapshot, 'patches'>,
  keeperGroups: ReadonlyMap<string, string | null>,
): ReadonlyMap<PatchbayCable, ReadonlySet<SignalGoal>> {
  const byGroup = new Map(groups.map(group => [group.id, group.goals]))
  const targets = (raw: string): GoalSelection => {
    const filter = parseFilterExpr(raw)
    if (filter.kind === 'goal') return [filter.value]
    if (filter.kind !== 'group_goals') return undefined
    if (groupFileUnread(refusedGroups, filter.value)) return [unreadGroupGoals]
    return byGroup.get(filter.value) ?? []
  }
  const affiliations = (end: End) => {
    const id = end?.kind === 'keeper' ? keeperGroups.get(end.name) : end?.kind === 'group' ? end.id : null
    return id == null ? [] : byGroup.get(id) ?? []
  }
  const links = new Map<PatchbayCable, ReadonlySet<SignalGoal>>()
  for (const patch of patches) followPatch(patch, targets, affiliations, links)
  return links
}

/** Highlight endpoints only after deciding which cables match. A highlighted endpoint is never
 * itself evidence that another cable carries this Goal. */
export function filterPatchByGoal(
  patch: PatchbayPatch | null,
  { groups, refusedGroups }: PatchbayGoalGroups,
  goalId: string | null,
): {
  readonly activeModuleKeys: ReadonlySet<string> | null
  readonly visibleCables: readonly PatchbayCable[]
} {
  if (goalId === null) {
    return {
      activeModuleKeys: null,
      visibleCables: patch?.cables ?? [],
    }
  }

  const keeperGroups = new Map<string, string>()
  const moduleKeys = new Set<string>()
  for (const group of groups) {
    const active = group.goals.includes(goalId)
    if (active) moduleKeys.add(moduleAddrKey({ kind: 'group', id: group.id }))
    for (const member of group.members) {
      keeperGroups.set(member.name, group.id)
      if (active) moduleKeys.add(moduleAddrKey({ kind: 'keeper', name: member.name }))
    }
  }
  const links = goalsByCable({ groups, refusedGroups, patches: patch ? [patch] : [] }, keeperGroups)
  const visibleCables: PatchbayCable[] = []
  for (const cable of patch?.cables ?? []) {
    const ids = links.get(cable)
    if (ids?.has(goalId)) {
      visibleCables.push(cable)
      const from = senderOf(cable.fromJack), to = receiverOf(cable.toJack)
      if (from) moduleKeys.add(moduleAddrKey(from))
      if (to) moduleKeys.add(moduleAddrKey(to))
    } else if (ids?.has(unreadGroupGoals)) {
      visibleCables.push(cable)
    }
  }
  return { activeModuleKeys: moduleKeys, visibleCables }
}
