/** The parts of a drawing a reader asked for. A cable is the smallest unit with its own delivery counts. */
import { keeperGroupName } from '../../../lib/keeper-group'
import { receiverOf, senderOf, type ParsedModuleAddr } from '../../../lib/patchbay-address'
import { goalsByCable, unreadGroupGoals, type SignalGoal } from '../../../patchbay/patchbay-goal-links'
import { reaches, type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot } from '../../../patchbay/patchbay-model'
import type { SceneFlow, SceneKeeper } from '../../../flow-views/scene'
import type { TaskItem } from '../../work/types'
import type { LookFilters } from './look-filters'

type Person = { readonly name: string; readonly group?: string | null }

/** Only assigned, open work can put a Keeper in a Goal's picture without a line. */
export function heldGoal(task: TaskItem) {
  const name = task.assignee?.trim()
  return name && task.goalId !== null && task.status !== 'Done' && task.status !== 'Cancelled'
    ? { name, id: task.goalId } : null
}

export function cableGoals(snapshot: PatchbaySnapshot, people: readonly Person[]) {
  return goalsByCable(snapshot, new Map(people.map(k => [k.name, keeperGroupName(k.group)])))
}

export function selectionOf({ ids, mode }: LookFilters['goals']) {
  const selected = new Set<SignalGoal>(ids)
  return (related: Iterable<SignalGoal>) => {
    if (selected.size === 0) return true
    let empty = true
    for (const id of related) {
      if (id === unreadGroupGoals) return true
      if (mode === 'only' ? selected.has(id) : !selected.has(id)) return true
      empty = false
    }
    return empty && mode === 'hide'
  }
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
