/**
 * Turns what the dashboard read from the server into the one scene every look draws.
 *
 * Nothing is fetched or kept here. What a Keeper does and what a queue holds is read by the same functions the
 * Keeper list and the rack use, so a look never says something else than they do.
 */

import type { OpenKeeperAsk } from '../../../api/keeper-asks-read'
import { observeRosterContextPct } from '../../keepers/keeper-roster-view'
import { isWaitingUnavailable, waitingBreakdown } from '../../keepers/turn-context'
import { turnDoingBrief } from '../../keepers/turn-doing'
import type { KeeperRosterItem, KeeperWaitingSummary } from '../../keepers/types'
import type { TaskItem } from '../../work/types'
import { indexTasks, keeperActivity, keeperTaskText, readKeeper, type TurnView } from '../lanes-model'
import { moduleAddrKey, type ParsedModuleAddr } from '../../../lib/patchbay-address'
import {
  humanModuleTitle,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import { eventLabel } from './event-name'
import { tintFlows } from './flow-tints'
import { receiverOf, senderOf } from './jack-ends'
import { dayCounts, passageOver, type PassageDay } from './read-passage'
import {
  DAY_SLOTS,
  HALF_HOUR_SEC,
  type FlowScene,
  type SceneAsk,
  type SceneEnd,
  type SceneFlow,
  type SceneGroup,
  type SceneKeeper,
} from '../../../flow-views/scene'

export interface SceneInput {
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
  readonly flowsUntil: number | null
  /** False when the look's clock runs on past `flowsUntil`, so that a time since then says nothing of a flow. */
  readonly flowAgesHold: boolean
}

/** A flow moves ahead of its neighbour once it has this many times the neighbour's deliveries. */
const PASSES_AT = 1.2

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

/** Rows of the queue that are no work: they wait for their time, or say why something was not read or may not run. */
const NO_WORK: ReadonlySet<string> = new Set(['schedule_waiting', 'read_error', 'observation_unavailable', 'runtime_quota_spent'])

const workHeads = ({ heads }: KeeperWaitingSummary) =>
  [...new Set(heads.filter(({ source }) => !NO_WORK.has(source)).map(({ what }) => what.trim()))].filter((what) => what !== '')

function readKeepers(input: SceneInput, dayStartsAt: number): SceneKeeper[] {
  const tasks = indexTasks(input.tasks)
  return input.keepers.map((listed): SceneKeeper => {
    // A turn or a queue from a read that is out of date is not known now.
    const row = input.turns === 'live' ? listed : { ...listed, active_turn: null, waiting_summary: null }
    const facts = readKeeper(row, tasks.byAssignee.get(row.name) ?? [])
    const turn = row.active_turn
    const brief = turn === null ? null : turnDoingBrief(turn.preview ?? null)
    const waiting = row.waiting_summary ?? null
    const queue = waiting === null || isWaitingUnavailable(waiting) ? null : waitingBreakdown(waiting)
    const context = observeRosterContextPct(row)
    const recent = row.recent_turns ?? null
    return {
      name: row.name,
      group: facts.group,
      activity: keeperActivity(facts, input.turns),
      turnStartedAt: facts.activeTurnStartedAtMs === null ? null : facts.activeTurnStartedAtMs / 1000,
      doing: facts.activeTurnDoing?.phrase ?? null,
      tool: brief?.kind === 'tool' ? brief.name : null,
      task: keeperTaskText(facts, tasks.byId),
      tail: facts.turnTextTail,
      backlog: queue?.pending ?? null,
      queued: waiting === null || isWaitingUnavailable(waiting) ? [] : workHeads(waiting),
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
  /** Each event, and whether anybody sends it. */
  readonly events: Map<string, boolean>
  readonly cables: PatchbayCable[]
}

function readFlow(
  patch: PatchbayPatch,
  tint: number,
  reader: string | null,
  read: PassageDay,
  endOf: (addr: ParsedModuleAddr) => SceneEnd,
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
    const id = `${patch.id}|${from.key}>${to.key}`
    const line: ReadLine = lines.get(id) ?? { id, from, to, events: new Map(), cables: [] }
    const event = eventLabel(cable.fromJack)
    line.events.set(event, line.events.get(event) === true || cable.fromJackProduced !== false)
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
      id, from, to,
      carries: [...events.keys()],
      silent: [...events].flatMap(([event, sent]) => (sent ? [] : [event])),
      ...passageOver(cables, day),
    })),
    receivers: [...receivers.values()].map(({ end, cables }) => ({ end, ...passageOver(cables, day) })),
    ...passageOver(patch.cables, day),
  }
}

/**
 * Busiest first, starting from the order the flows had. A flow whose deliveries are not known stays where it is,
 * and one that is new goes in front of the first that delivered less.
 */
function orderFlows(before: readonly SceneFlow[], now: readonly SceneFlow[]): readonly SceneFlow[] {
  const place = new Map(before.map((flow, i) => [flow.id, i]))
  const placeOf = (flow: SceneFlow) => place.get(flow.id) ?? before.length
  const order = now.filter((flow) => place.has(flow.id)).sort((a, b) => placeOf(a) - placeOf(b))
  for (let end = 1; end < order.length; end += 1) {
    for (let at = end; at > 0; at -= 1) {
      const ahead = order[at - 1]
      const flow = order[at]
      if (ahead?.delivered == null || flow?.delivered == null) break
      if (flow.delivered <= ahead.delivered || flow.delivered < ahead.delivered * PASSES_AT) break
      order[at - 1] = flow
      order[at] = ahead
    }
  }
  const added = now.filter((flow) => !place.has(flow.id)).sort((a, b) => (b.delivered ?? 0) - (a.delivered ?? 0))
  for (const flow of added) {
    const at = order.findIndex((other) => (other.delivered ?? 0) < (flow.delivered ?? 0))
    order.splice(at === -1 ? order.length : at, 0, flow)
  }
  return order
}

function readFlows(
  patches: PatchbaySnapshot,
  input: SceneInput,
  dayStartsAt: number,
  keepers: readonly SceneKeeper[],
  groups: readonly SceneGroup[],
): SceneFlow[] {
  const listed = new Set(keepers.map((keeper) => keeper.name))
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
        kind: addr.kind === 'keeper' || addr.kind === 'group' ? addr.kind : 'other',
        title: addonTitle.get(key) || humanModuleTitle(addr, groupNameById, utilities),
        keepers: addr.kind === 'keeper' ? [addr.name].filter((name) => listed.has(name))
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
  return patches.patches.map((patch) => readFlow(patch, tints.get(patch.id) ?? 0, input.reader, day, endsOf(patch)))
}

function readAsks(asks: readonly OpenKeeperAsk[]): SceneAsk[] {
  return asks.map((ask) => ({
    id: ask.askId,
    keeper: ask.keeper,
    askedAt: ask.askedAt,
    text: ask.promptSummary ?? ask.context ?? '',
    questionCount: ask.questionCount,
    canAnswer: ask.viewerCanAnswer,
  })).sort((a, b) => (a.askedAt ?? Number.MAX_VALUE) - (b.askedAt ?? Number.MAX_VALUE))
}

/** `before` is the scene drawn now: it gives the flows their order, and what did not change its identity. */
export function readScene(input: SceneInput, before: FlowScene | null): FlowScene {
  const dayStartsAt = dayStart(input.nowSec)
  const keepers = keepSame(before?.keepers ?? [], readKeepers(input, dayStartsAt), (keeper) => keeper.name)
  const groups = keepSame(before?.groups ?? [], readGroups(keepers, input.patches), (group) => group.id)
  const flowsBefore = before?.flows ?? []
  const flows = input.patches === null
    ? null
    : keepSame(flowsBefore, orderFlows(flowsBefore, readFlows(input.patches, input, dayStartsAt, keepers, groups)), (flow) => flow.id)
  const asks = input.asks === null ? null : keepSame(before?.asks ?? [], readAsks(input.asks), (ask) => ask.id)
  return { dayStartsAt, keepers, groups, flows, asks, diskPct: input.diskPct, laying: input.laying }
}
