/** The parts of a drawing a reader asked for. A cable is the smallest unit with its own delivery counts. */
import { keeperGroupName } from '../../../lib/keeper-group'
import { moduleAddrKey, outJack, type ParsedModuleAddr } from '../../../lib/patchbay-address'
import { gateLeaves } from '../../../patchbay/patchbay-gate'
import {
  parseFilterExpr, parseSwitchBranches, reaches, type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import type { SceneFlow, SceneKeeper } from '../../../flow-views/scene'
import type { TaskItem } from '../../work/types'
import { receiverOf, senderOf } from './jack-ends'
import type { LookFilters } from './look-filters'

type Person = { readonly name: string; readonly group?: string | null }

/** A null entry means a signal with no Goal also uses this cable. Hiding all named Goals must leave it. */
type SignalGoal = string | null

/** Follow signals forward inside one patch. A Keeper or group can send unrelated events, so only
 * utility outputs without an explicit Goal forward what came in. Visit each utility once per Goal,
 * even when several paths converge or a cable leads back to an earlier gate. */
function utilityRoutes() {
  type Output = { readonly to: ParsedModuleAddr | null; readonly goals: SignalGoal[] }
  const outputs = new Map<string, Output[]>()
  const seen = new Map<string, Set<SignalGoal>>()
  const pending: { at: string; goal: SignalGoal }[] = []
  function receive(to: ParsedModuleAddr | null, goal: SignalGoal) {
    if (to?.kind !== 'utility') return
    const known = seen.get(to.id) ?? new Set<SignalGoal>()
    if (known.has(goal)) return
    known.add(goal)
    seen.set(to.id, known)
    pending.push({ at: to.id, goal })
  }
  function add(source: string | null, to: ParsedModuleAddr | null, goals: SignalGoal[]) {
    if (source !== null) {
      const next = outputs.get(source) ?? []
      next.push({ to, goals })
      outputs.set(source, next)
    } else if (goals.length === 0) receive(to, null)
    for (const goal of goals) receive(to, goal)
  }
  function follow() {
    // New arrivals extend this queue. Collect every output first so file order never affects reach.
    for (const { at, goal } of pending) {
      for (const { to, goals } of outputs.get(at) ?? []) {
        if (!goals.includes(goal)) goals.push(goal)
        receive(to, goal)
      }
    }
  }
  return { add, follow }
}

/** Only assigned, open work can put a Keeper in a Goal's picture without a line. */
export function heldGoal(task: TaskItem) {
  const name = task.assignee?.trim()
  return name && task.goalId !== null && task.status !== 'Done' && task.status !== 'Cancelled'
    ? { name, id: task.goalId } : null
}

/** A specific source or when-filter identifies the traffic. Otherwise a line can serve several Goals,
 * through a condition or either end. A shared Keeper does not extend a Goal to every line in the patch. */
export function cableGoals(snapshot: PatchbaySnapshot, people: readonly Person[]) {
  const byGroup = new Map(snapshot.groups.map(g => [g.id, g.goals]))
  const byName = new Map(people.map(k => [k.name, keeperGroupName(k.group)]))
  const fromGroup = (end: ParsedModuleAddr | null) => {
    const group = end?.kind === 'keeper' ? byName.get(end.name) : end?.kind === 'group' ? end.id : null
    return group == null ? [] : byGroup.get(group) ?? []
  }
  const atGate = (gate: string | null) => gateLeaves(gate).flatMap(g => g.kind === 'goal_phase' ? [g.goalId] : [])
  const links = new Map<PatchbayCable, readonly SignalGoal[]>()
  for (const patch of snapshot.patches) {
    const routes = utilityRoutes()
    const gates = new Map(patch.utilities.map(u => [u.id, atGate(u.gate)]))
    // Only this branch carries the Goal. The input and the other outputs can be shared.
    const branches = new Map<string, string>()
    for (const u of patch.utilities) {
      if (u.kind !== 'SWITCH') continue
      const address = moduleAddrKey({ kind: 'utility', id: u.id })
      for (const branch of parseSwitchBranches(u)) {
        const condition = parseFilterExpr(branch.filter)
        if (condition.kind === 'goal') branches.set(outJack(address, `branch:${branch.name}`), condition.value)
      }
    }
    const related = (end: ParsedModuleAddr | null) => end?.kind === 'utility' ? gates.get(end.id) ?? [] : fromGroup(end)
    for (const cable of patch.cables) {
      const from = senderOf(cable.fromJack), to = receiverOf(cable.toJack)
      const filter = parseFilterExpr(cable.whenFilter)
      const ids = from?.kind === 'goal' ? [from.id] : []
      const branch = branches.get(cable.fromJack)
      if (branch !== undefined) ids.push(branch)
      if (filter.kind === 'goal') ids.push(filter.value)
      const goals: SignalGoal[] = ids.length > 0 ? ids : [...related(from), ...related(to), ...atGate(cable.gate)]
      routes.add(from?.kind === 'utility' && ids.length === 0 ? from.id : null, to, goals)
      links.set(cable, goals)
    }
    routes.follow()
  }
  return links
}

export function selectionOf({ ids, mode }: LookFilters['goals']) {
  const selected = new Set<SignalGoal>(ids)
  return (related: readonly SignalGoal[]) => selected.size === 0 || (mode === 'only'
    ? related.some(id => selected.has(id))
    : related.length === 0 || related.some(id => !selected.has(id)))
}

export function pictureScope(
  filters: LookFilters, snapshot: PatchbaySnapshot | null, people: readonly SceneKeeper[], tasks: readonly TaskItem[],
) {
  const { flows, goals, working } = filters
  const selected = new Set(filters.keepers)
  const groups = new Set(filters.groups)
  const narrow = working || selected.size > 0 || groups.size > 0
  const keepers = !narrow ? people : people.filter(k => (!working || k.activity === 'turning')
    && (selected.size + groups.size === 0 || selected.has(k.name) || (k.group !== null && groups.has(k.group))))
  const names = new Set(keepers.map(k => k.name))
  const groupIds = new Set(keepers.flatMap(k => k.group ?? []))
  // The group itself can receive a signal even when it has no member to take it.
  if (!working) for (const id of groups) groupIds.add(id)
  const touches = (end: ParsedModuleAddr | null) => end?.kind === 'keeper' ? names.has(end.name)
    : end?.kind === 'group' && groupIds.has(end.id)
  // A group cable that names members concerns those members, not everybody who sits in the group.
  const arrives = (cable: PatchbayCable) => {
    const to = receiverOf(cable.toJack)
    return to?.kind !== 'group' ? touches(to)
      : (!working && groups.has(to.id)) || keepers.some(k => k.group === to.id && reaches(cable, k.name))
  }
  const hasGoal = selectionOf(goals)
  const hasFlow = selectionOf(flows)
  const links = goals.ids.length > 0 && snapshot !== null ? cableGoals(snapshot, people) : null

  function cablesFor(patch: PatchbayPatch) {
    if (!hasFlow([patch.id])) return null
    if (!narrow && links === null) return patch.cables
    const cables = patch.cables.filter(c => hasGoal(links?.get(c) ?? [])
      && (!narrow || touches(senderOf(c.fromJack)) || arrives(c)))
    if (cables.length === 0 && (patch.cables.length > 0 || narrow || !hasGoal([]))) return null
    return cables
  }

  // Only a positive focus narrows the roster to a flow's participants. Hiding a flow leaves independent work visible.
  function participants(visible: readonly SceneFlow[] | null) {
    const focusFlow = flows.mode === 'only' && flows.ids.length > 0
    const focusGoal = goals.mode === 'only' && goals.ids.length > 0
    if (!focusFlow && !focusGoal) return keepers
    const reached = new Set(visible?.flatMap(flow => flow.lines.flatMap(line => [...line.from.keepers, ...line.to.keepers])))
    if (focusGoal && !focusFlow) {
      for (const task of tasks) {
        const goal = heldGoal(task)
        if (goal !== null && hasGoal([goal.id])) reached.add(goal.name)
      }
    }
    return keepers.filter(k => reached.has(k.name))
  }
  return { keepers, cablesFor, participants }
}
