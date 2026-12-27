/** One line from an event to a Keeper: why it cannot be laid, and what is said about one that is. */

import { inJack, moduleAddrKey, outJack, type ParsedModuleAddr } from '../../../lib/patchbay-address'
import { parseEffectFilter, sameEffectFilter } from '../../../patchbay/patchbay-effect-filter'
import { hasGate, sameGate } from '../../../patchbay/patchbay-gate'
import {
  canConnectJacks, humanFilterLabel, humanGateLabel, parseInJack, parseOutJack, patchRequiresOperatorAuthority,
  rejectReasonCode, WAKE_OPTIONS, type JackRejectReason, type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import { boundEvent, groupNames } from './lane-events'

export interface LaneFacts {
  readonly patches: PatchbaySnapshot | null
  readonly isAdmin: boolean
  readonly canWrite: boolean
  /** The account of the person a Keeper belongs to. A Keeper of the workspace is not in it. */
  readonly keeperOwners: ReadonlyMap<string, string>
  /** The names of all Keepers there are. */
  readonly keepers: ReadonlySet<string>
  /** The account of the reader. Null when it is not known. */
  readonly reader: string | null
  /** Ids a new flow may not take, besides those of the flows that were read. */
  readonly takenIds: Iterable<string>
}

export type LineRefusal =
  | { readonly kind: 'port'; readonly reason: JackRejectReason }
  | { readonly kind: 'detail'; readonly words: string }

export const ALREADY: LineRefusal = { kind: 'port', reason: 'duplicate_cable' }
const detail = (words: string): LineRefusal => ({ kind: 'detail', words })

export function refusalWords(why: LineRefusal): string {
  return why.kind === 'port' ? rejectReasonCode(why.reason) : why.words
}

export function keeperInbox(keeper: string): string {
  return inJack(moduleAddrKey({ kind: 'keeper', name: keeper }), 'inbox')
}

/** The server has already evaluated the stored document for this reader. */
export function flowRefusal(flow: PatchbayPatch): LineRefusal | null {
  if (flow.access?.editable === true) return null
  if (flow.access?.owner?.mine === false) return detail('다른 사람의 흐름입니다')
  if (flow.operatorAuthority) return detail('관리자만 바꿀 수 있습니다')
  return detail('지금은 바꿀 수 없습니다')
}

/**
 * Why the server would withhold every delivery of this flow from the Keeper (`Patchbay_loop_laws.Recipients.admission`).
 * An operator's flow reaches every Keeper, a person's flow the Keepers of the workspace and their own, a shared one
 * only those of the workspace.
 */
function withheldFrom(facts: LaneFacts, flow: PatchbayPatch, keeper: string): string | null {
  const owner = facts.keeperOwners.get(keeper)
  if (owner === undefined || patchRequiresOperatorAuthority(flow)) return null
  // Before the first save a person creates their own flow, an operator a shared one.
  const account = flow.revision === undefined && !facts.isAdmin ? facts.reader : flow.access?.owner?.id
  if (account == null) return '이 흐름은 개인 Keeper에게 가지 않습니다'
  return account === owner ? null : '다른 사람의 Keeper입니다'
}

/** Nobody causes the events of these senders, so a line that passes over who caused one passes over nobody. */
const CAUSED_BY_NOBODY: ReadonlySet<ParsedModuleAddr['kind']> = new Set(['addon', 'fusion', 'walk', 'schedule'])

/**
 * The line of a flow that brings the Keeper every event of `jack`, whatever else happens. The server puts one event
 * into one queue once (`Patchbay_engine.merge_wake_effects`), so one more line would carry nothing. Of the ways into
 * a group only "everybody" is sure to reach each member: the others pick some of them anew for each event.
 */
function bringing(
  facts: LaneFacts, patches: PatchbaySnapshot, flow: PatchbayPatch, cables: readonly PatchbayCable[], jack: string, keeper: string,
): PatchbayCable | undefined {
  if (withheldFrom(facts, flow, keeper) !== null) return undefined
  const sender = parseOutJack(jack)?.owner
  const every = sender === undefined ? null : outJack(moduleAddrKey(sender), 'all')
  return cables.find((cable) => {
    if (cable.fromJack !== jack && cable.fromJack !== every) return false
    if (hasGate(cable.gate) || parseEffectFilter(cable.whenFilter).kind !== 'every') return false
    if (cable.excludeActor && (sender === undefined || !CAUSED_BY_NOBODY.has(sender.kind))) return false
    const to = parseInJack(cable.toJack)
    if (to?.target.kind === 'keeper') return to.port.kind === 'keeper_inbox' && to.target.name === keeper
    if (to?.target.kind !== 'group' || to.port.kind !== 'group_broadcast') return false
    const { id } = to.target
    return patches.groups.some((group) => group.id === id && group.members.some((member) => member.name === keeper))
  })
}

/** Why `jack` cannot lead to the Keeper in this flow, with `others` as the lines that stay. */
export function lineRefusal(
  facts: LaneFacts,
  patches: PatchbaySnapshot,
  flow: PatchbayPatch,
  others: readonly PatchbayCable[],
  jack: string,
  keeper: string,
): LineRefusal | null {
  if (!facts.keepers.has(keeper)) return detail('없는 Keeper입니다')
  const never = boundEvent(jack) ?? withheldFrom(facts, flow, keeper)
  if (never !== null) return detail(never)
  const peers = flow.enabled ? patches.patches.filter((peer) => peer.enabled && peer.id !== flow.id) : []
  const check = canConnectJacks(jack, keeperInbox(keeper), flow.utilities, others, {
    isAdmin: facts.isAdmin, owned: flow.access?.owner != null, peerEnabledPatches: peers,
  })
  if (!check.ok) return { kind: 'port', reason: check.reason }
  const beside = bringing(facts, patches, flow, others, jack, keeper)
  if (beside !== undefined) {
    const target = parseInJack(beside.toJack)?.target
    return detail(target?.kind === 'group' ? `${groupNames(patches).get(target.id) ?? target.id} 그룹으로 이미 받습니다` : '이미 모든 이벤트를 받습니다')
  }
  const carried = peers.some((peer) => bringing(facts, patches, peer, peer.cables, jack, keeper) !== undefined)
  return carried ? detail('다른 흐름이 이미 전합니다') : null
}

export function wakeLabel(cable: PatchbayCable): string {
  return WAKE_OPTIONS.find((option) => option.mode === cable.wake)?.label ?? cable.wake
}

/** The settings copied to a new Keeper cable, including who may receive it. */
export type DeliverySettings = Pick<PatchbayCable, 'wake' | 'excludeActor' | 'whenFilter' | 'gate'>

export function sameDelivery(a: DeliverySettings, b: DeliverySettings): boolean {
  return a.wake === b.wake && a.excludeActor === b.excludeActor
    && sameGate(a.gate, b.gate) && sameEffectFilter(a.whenFilter, b.whenFilter)
}

export function conditionLabel(patches: PatchbaySnapshot, cable: PatchbayCable): string | null {
  const parts = [
    ...(cable.excludeActor ? ['작성자 본인 제외'] : []),
    ...(parseEffectFilter(cable.whenFilter).kind === 'every' ? [] : [humanFilterLabel(cable.whenFilter)]),
    ...(hasGate(cable.gate) ? [humanGateLabel(cable.gate, groupNames(patches))] : []),
  ]
  return parts.length > 0 ? parts.join(' · ') : null
}
