/**
 * Turns what the dashboard read from the server into the one scene every look draws.
 *
 * Nothing is fetched or kept here. What a Keeper does and what a queue holds is read by the same functions the
 * Keeper list and the rack use, so a look never says something else than they do.
 */

import { askTarget } from '../../../api/keeper-ask-target'
import type { OpenKeeperAsk } from '../../../api/keeper-asks-read'
import { observeRosterContextPct } from '../../keepers/keeper-roster-view'
import { turnDoingBrief } from '../../keepers/turn-doing'
import type { KeeperRosterItem } from '../../keepers/types'
import type { TaskItem } from '../../work/types'
import { indexTasks, keeperTaskText, readKeeper, type TurnView } from '../lanes-model'
import { receiverOf, senderOf, moduleAddrKey, type ParsedModuleAddr } from '../../../lib/patchbay-address'
import {
  cableRecordOf,
  humanModuleTitle,
  reaches,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import { jackRingsFor } from '../patchbay-rack-status'
import { eventLabel } from './event-name'
import { tintFlows } from './flow-tints'
import { filterCount, type LookFilters } from './look-filters'
import { pictureScope, selectionOf } from './look-scope'
import { dayCounts, passageOver, type PassageDay } from './read-passage'
import {
  DAY_SLOTS,
  HALF_HOUR_SEC,
  isGone,
  isSilentEvent,
  type FlowScene,
  type SceneAsk,
  type SceneEnd,
  type SceneFlow,
  type SceneGroup,
  type SceneKeeper,
} from '../../../flow-views/scene'

export interface SceneInput {
  readonly filters?: LookFilters
  /** The roster, each Keeper joined with its running turn and its queue. */
  readonly keepers: readonly KeeperRosterItem[]
  readonly turns: TurnView
  readonly tasks: readonly TaskItem[]
  readonly patches: PatchbaySnapshot | null
  readonly asks: readonly OpenKeeperAsk[] | null
  readonly diskPct: number | null
  readonly tints: ReadonlyMap<string, number>
  readonly laying: FlowScene['laying']
  /** The account that reads. */
  readonly reader: string | null
  /** The time, whether or not anything is read any more. */
  readonly nowSec: number
  /** Unix seconds up to which the roster and the flows are known. Null while they follow the server. */
  readonly keepersUntil: number | null
  /** The turn observation has its own clock, independent of the listing and the flows. */
  readonly turnsUntil: number | null
  readonly flowsUntil: number | null
  /** False when the look's clock runs on past `flowsUntil`, so that a time since then says nothing of a flow. */
  readonly flowAgesHold: boolean
  /** An older question keeps its place even when its current age is unknown. */
  readonly askAgesHold: boolean
}

function dayStart(nowSec: number): number {
  return (Math.floor(nowSec / HALF_HOUR_SEC) - (DAY_SLOTS - 1)) * HALF_HOUR_SEC
}

/** The entries of `next`, each the very one of `before` when it says the same, and `before` itself when all do. */
function keepSame<T>(before: readonly T[], next: readonly T[], idOf: (one: T) => string): readonly T[] {
  const old = new Map(before.map((one) => [idOf(one), one]))
  const kept = next.map((one) => {
    const was = old.get(idOf(one))
    return was !== undefined && JSON.stringify(was) === JSON.stringify(one) ? was : one
  })
  return kept.length === before.length && kept.every((one, i) => one === before[i]) ? before : kept
}

function readKeepers(input: SceneInput, dayStartsAt: number): SceneKeeper[] {
  const tasks = indexTasks(input.tasks)
  const goals = input.filters?.goals
  const selected = goals?.ids.length ? selectionOf(goals) : null
  const shown = (task: TaskItem) => selected === null || selected(task.goalId === null ? [] : [task.goalId])
  return input.keepers.map((listed): SceneKeeper => {
    const assigned = tasks.byAssignee.get(listed.name) ?? []
    const facts = readKeeper(listed, selected === null ? assigned : assigned.filter(shown), input.turns)
    const current = facts.turnTaskId === null ? undefined : tasks.byId.get(facts.turnTaskId)
    const row = facts.roster
    const turn = row.active_turn
    const brief = turn === null ? null : turnDoingBrief(turn.preview ?? null)
    const queue = facts.waiting
    const context = observeRosterContextPct(row)
    const recent = row.recent_turns ?? null
    return {
      name: row.name,
      group: facts.group,
      activity: facts.activity,
      turnStartedAt: facts.activeTurnStartedAtMs === null ? null : facts.activeTurnStartedAtMs / 1000,
      turnUntil: facts.activeTurnStartedAtMs === null ? null : input.turnsUntil,
      doing: facts.activeTurnDoing?.phrase ?? null,
      tool: brief?.kind === 'tool' ? brief.name : null,
      task: current !== undefined && !shown(current) ? null : keeperTaskText(facts, tasks.byId),
      tail: facts.turnTextTail,
      backlog: queue?.pending ?? null,
      queued: queue?.workHeads.map(head => head.what) ?? [],
      scheduled: queue?.scheduled ?? null,
      contextPct: context.kind === 'value' ? context.data : null,
      turns: recent === null ? null : dayCounts(
        { startsAt: dayStartsAt, since: recent.known_since, until: input.keepersUntil },
        recent.slots.map((slot) => ({ startsAt: slot.starts_at, count: slot.ok + slot.rested + slot.failed })),
      ),
    }
  }).sort((a, b) => a.name.localeCompare(b.name))
}

/** The groups of the group files and those a Keeper names. Who sits in one is the roster's to say. */
function readGroups(keepers: readonly SceneKeeper[], patches: PatchbaySnapshot | null): SceneGroup[] {
  const nameById = new Map((patches?.groups ?? []).map((group) => [group.id, group.name]))
  const ids = new Set([...nameById.keys(), ...keepers.flatMap((keeper) => keeper.group ?? [])])
  return [...ids].sort().map((id) => ({
    id,
    name: nameById.get(id) ?? id,
    members: keepers.filter((keeper) => keeper.group === id).map((keeper) => keeper.name),
  }))
}

interface ReadLine {
  readonly id: string
  readonly from: SceneEnd
  readonly to: SceneEnd
  readonly events: Set<string>
  readonly cables: PatchbayCable[]
}

/** The end, with those of a group's members that at least one of the cables reaches. */
function reachedEnd(end: SceneEnd, cables: readonly PatchbayCable[]): SceneEnd {
  return end.kind !== 'group' ? end
    : { ...end, keepers: end.keepers.filter((name) => cables.some((cable) => reaches(cable, name))) }
}

function readFlow(
  patch: PatchbayPatch,
  tint: number,
  reader: string | null,
  read: PassageDay,
  endOf: (addr: ParsedModuleAddr) => SceneEnd,
  producedByJack: ReadonlyMap<string, boolean>,
): SceneFlow {
  const day: PassageDay = patch.enabled ? read : { ...read, isThere: null }
  const owner = patch.access?.owner
  const lines = new Map<string, ReadLine>()
  const receivers = new Map<string, { readonly end: SceneEnd; readonly cables: PatchbayCable[] }>()
  for (const cable of patch.cables) {
    const sender = senderOf(cable.fromJack)
    const receiver = receiverOf(cable.toJack)
    // The flow still counts what such a cable carried. No module is known that its line could join.
    if (sender === null || receiver === null) continue
    const from = endOf(sender)
    const to = endOf(receiver)
    const id = JSON.stringify([patch.id, from.key, to.key])
    const line: ReadLine = lines.get(id) ?? { id, from, to, events: new Set(), cables: [] }
    line.events.add(cable.fromJack)
    line.cables.push(cable)
    lines.set(id, line)
    const reached = receivers.get(to.key) ?? { end: to, cables: [] }
    reached.cables.push(cable)
    receivers.set(to.key, reached)
  }
  return {
    id: patch.id,
    name: patch.name.trim() || patch.id,
    description: patch.description.trim(),
    on: patch.enabled,
    // The server says `mine` only to a reader who may save.
    owner: owner == null ? 'shared' : owner.mine || owner.id === reader ? 'mine' : 'other',
    canChange: patch.access?.editable === true,
    holdsRules: (patch.outsideText?.length ?? 0) > 0,
    tint,
    lines: [...lines.values()].map(({ id, from, to, events, cables }) => ({
      id, from, to: reachedEnd(to, cables),
      events: [...events].map(key => ({ key, title: eventLabel(key), produced: producedByJack.get(key) ?? null })),
      ...passageOver(cables, day),
    })),
    receivers: [...receivers.values()].map(({ end, cables }) => ({
      end: reachedEnd(end, cables), cableIds: cables.map(c => c.id).sort(), ...passageOver(cables, day),
    })),
    ...passageOver(patch.cables, day),
  }
}

/**
 * Order observed counts exactly. Keep ties stable and leave existing unread flows
 * in their slots. An unread flow has no rank and must not block two observed
 * flows on either side from changing places. New unread flows follow the rest.
 */
function orderFlows(before: readonly SceneFlow[], now: readonly SceneFlow[]): readonly SceneFlow[] {
  const place = new Map(before.map((flow, i) => [flow.id, i]))
  const placeOf = (flow: SceneFlow) => place.get(flow.id) ?? (flow.delivered === null ? before.length + 1 : before.length)
  const slots = [...now].sort((a, b) => placeOf(a) - placeOf(b))
  const observed = slots
    .filter((flow): flow is SceneFlow & { delivered: number } => flow.delivered !== null)
    .sort((a, b) => b.delivered - a.delivered)
  let index = 0
  return slots.map(flow => flow.delivered === null ? flow : observed[index++] ?? flow)
}

/** Approval rules, unread records and broken wiring need attention even on a day with no deliveries. */
function quiet(flow: SceneFlow, cables: readonly PatchbayCable[]): boolean {
  return flow.on && flow.delivered === 0 && flow.waiting?.count === 0 && flow.lost === null
    && !flow.holdsRules && flow.lines.length > 0
    && !flow.lines.some(line => isGone(line.from) || isGone(line.to) || line.events.some(isSilentEvent))
    && !cables.some(cable => cableRecordOf(cable).kind === 'unread')
}

function readFlows(
  patches: PatchbaySnapshot,
  input: SceneInput,
  dayStartsAt: number,
  keepers: readonly SceneKeeper[],
  groups: readonly SceneGroup[],
  scope: ReturnType<typeof pictureScope> | null,
): SceneFlow[] {
  const listed = new Set(input.keepers.map(keeper => keeper.name))
  const visible = scope === null ? listed : new Set(keepers.map(keeper => keeper.name))
  const groupById = new Map(groups.map((group) => [group.id, group]))
  const groupNameById = new Map(groups.map((group) => [group.id, group.name]))
  const addonTitle = new Map(patches.availableAddons.map((addon) =>
    [moduleAddrKey({ kind: 'addon', runId: addon.runId, installationId: addon.installationId }), addon.title?.trim() ?? '']))
  const endsOf = (patch: PatchbayPatch) => {
    const utilities = new Map(patch.utilities.map((utility) => [utility.id, utility]))
    return (addr: ParsedModuleAddr): SceneEnd => {
      const key = moduleAddrKey(addr)
      return {
        key,
        // A real Keeper outside this selection is still a named endpoint, never a missing Keeper.
        kind: addr.kind === 'keeper' && listed.has(addr.name) && !visible.has(addr.name) ? 'other'
          : addr.kind === 'keeper' || addr.kind === 'group' ? addr.kind : 'other',
        title: addonTitle.get(key) || humanModuleTitle(addr, groupNameById, utilities),
        keepers: addr.kind === 'keeper' ? [addr.name].filter((name) => visible.has(name))
          : addr.kind === 'group' ? groupById.get(addr.id)?.members ?? []
            : [],
      }
    }
  }
  const tints = tintFlows(input.tints, patches.patches.map((patch) => patch.id))
  const day: PassageDay = {
    startsAt: dayStartsAt, since: patches.passageOldestAt, until: input.flowsUntil, agesHold: input.flowAgesHold,
    isThere: (inJack) => {
      const to = receiverOf(inJack)
      return to?.kind === 'keeper' && listed.has(to.name)
    },
  }
  return patches.patches.flatMap(patch => {
    const cables = scope === null ? patch.cables : scope.cablesFor(patch)
    if (cables === null) return []
    const flow = readFlow(cables === patch.cables ? patch : { ...patch, cables },
      tints.get(patch.id) ?? 0, input.reader, day, endsOf(patch), jackRingsFor(patches.outJacks, patch.cables))
    if (input.filters?.hideQuiet && quiet(flow, cables)) return []
    return [flow]
  })
}

function readAsks(asks: readonly OpenKeeperAsk[], agesHold: boolean): SceneAsk[] {
  const ordered = [...asks].sort((a, b) => (a.askedAt ?? Number.MAX_VALUE) - (b.askedAt ?? Number.MAX_VALUE))
  return ordered.map((ask) => ({
    id: askTarget(ask),
    keeper: ask.keeper,
    askedAt: agesHold ? ask.askedAt : null,
    text: ask.promptSummary ?? ask.context ?? '',
    questionCount: ask.questionCount,
    canAnswer: ask.viewerCanAnswer,
  }))
}

/** `before` is the scene drawn now: it gives the flows their order, and what did not change its identity. */
export function readScene(input: SceneInput, before: FlowScene | null): FlowScene {
  const dayStartsAt = dayStart(input.nowSec)
  const people = readKeepers(input, dayStartsAt)
  const scope = input.filters && filterCount(input.filters) > 0
    ? pictureScope(input.filters, input.patches, people, input.tasks) : null
  const roster = scope?.keepers ?? people
  const teams = readGroups(roster, input.patches)
  const flowsBefore = before?.flows ?? []
  const flows = input.patches === null
    ? null
    : keepSame(flowsBefore, orderFlows(flowsBefore, readFlows(input.patches, input, dayStartsAt, roster, teams, scope)), (flow) => flow.id)
  const keepers = keepSame(before?.keepers ?? [], scope?.participants(flows) ?? roster, keeper => keeper.name)
  const groups = keepSame(before?.groups ?? [], keepers.length === roster.length ? teams : readGroups(keepers, input.patches), group => group.id)
  const asks = input.asks === null ? null : keepSame(before?.asks ?? [], readAsks(input.asks, input.askAgesHold), (ask) => ask.id)
  // The server measures a fraction of a percent. A picture writes the figure as it is given.
  const diskPct = input.diskPct === null ? null : Math.round(input.diskPct)
  return { dayStartsAt, keepers, groups, flows, asks, diskPct, laying: scope === null ? input.laying : [] }
}
