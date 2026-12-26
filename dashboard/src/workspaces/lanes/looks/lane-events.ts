/** The events a line can start from: those of a flow, those of a sender, and the order they are offered in. */

import { moduleAddrKey, outJack, type ParsedModuleAddr } from '../../../lib/patchbay-address'
import {
  cableDelivery, carriesConnector, humanModuleTitle, isConnectorOutPort, parseInJack, parseOutJack, parseSwitchBranchNames,
  type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import { jackRingsFor } from '../patchbay-rack-status'
import { eventLabel } from './event-name'
import { groupOptions, type MoveQuestion } from './lane-moves'

type Option = MoveQuestion['options'][number]

export const groupNames = (patches: PatchbaySnapshot) => new Map(patches.groups.map((group) => [group.id, group.name || group.id]))

export function moduleTitle(patches: PatchbaySnapshot, flow: PatchbayPatch | null, module: ParsedModuleAddr): string {
  if (module.kind === 'addon') {
    const addon = patches.availableAddons.find((a) => a.runId === module.runId && a.installationId === module.installationId)
    if (addon?.title) return addon.title
  }
  return humanModuleTitle(module, groupNames(patches), new Map(flow?.utilities.map((utility) => [utility.id, utility])))
}

/** An event that only ever reaches one Keeper: a line of it to another is refused, or saved and never used. */
export function boundEvent(jack: string): string | null {
  const out = parseOutJack(jack)
  if (out === null) return null
  if (isConnectorOutPort(out.port) || out.port.kind === 'owner_mention') return '채널 글은 원래 Keeper에게만 갑니다'
  if (out.port.kind === 'tool_input') return '도구 호출은 다른 Keeper에게 가지 않습니다'
  return out.owner.kind === 'schedule' ? '예약은 정해진 Keeper에게만 갑니다' : null
}

/** Each event once. One that is bound to its Keeper stays only where the sender has no other. */
function movable(jacks: readonly string[]): readonly string[] {
  const all = [...new Set(jacks)]
  const free = all.filter((jack) => boundEvent(jack) === null)
  return free.length > 0 ? free : all
}

/** Where the event of a cable goes on inside the flow. The cable's own event when it ends outside a gate or a walk. */
function goesOnFrom(flow: PatchbayPatch, cable: PatchbayCable): readonly string[] {
  const target = parseInJack(cable.toJack)?.target
  if (target?.kind === 'walk') return [outJack(moduleAddrKey(target), 'answered')]
  const utility = target?.kind === 'utility' ? flow.utilities.find(({ id }) => id === target.id) : undefined
  if (target === undefined || utility === undefined) return [cable.fromJack]
  switch (utility.kind) {
    case 'GATE': return [outJack(moduleAddrKey(target), 'fire')]
    case 'SWITCH': return parseSwitchBranchNames(utility).map((branch) => outJack(moduleAddrKey(target), `branch:${branch}`))
    default: return [cable.fromJack]
  }
}

/** The events a flow brings its Keepers. One that only feeds a gate or a walk counts where it comes out again. */
export function flowEvents(flow: PatchbayPatch, outJacks: PatchbaySnapshot['outJacks']): readonly string[] {
  const rings = jackRingsFor(outJacks, flow.cables)
  const delivering = flow.cables.filter((cable) => cableDelivery(cable)?.kind === 'keeper' || carriesConnector(cable))
  const produced = (delivering.length > 0 ? delivering : flow.cables).filter(cable => rings.get(cable.fromJack) !== false)
  // A gate stands in the flow without a receiver too, and a line from the event before it would go around it.
  return movable(produced.flatMap((cable) => (delivering.length > 0 ? [cable.fromJack] : goesOnFrom(flow, cable))))
}

export interface Sender {
  readonly events: readonly string[]
  /** The flows with a line from it. */
  readonly flows: readonly PatchbayPatch[]
}

function readSenders(patches: PatchbaySnapshot): ReadonlyMap<string, Sender> {
  const read = new Map<string, { readonly used: Set<string>; readonly offered: Set<string>; readonly flows: Set<PatchbayPatch> }>()
  const senderOf = (jack: string) => {
    const out = parseOutJack(jack)
    if (out === null) return null
    const key = moduleAddrKey(out.owner)
    const sender = read.get(key) ?? { used: new Set(), offered: new Set(), flows: new Set() }
    read.set(key, sender)
    return sender
  }
  for (const flow of patches.patches) {
    const rings = jackRingsFor(patches.outJacks, flow.cables)
    for (const cable of flow.cables) {
      const sender = senderOf(cable.fromJack)
      sender?.flows.add(flow)
      if (rings.get(cable.fromJack) !== false) sender?.used.add(cable.fromJack)
    }
  }
  for (const { jack, produced } of patches.outJacks) if (produced) senderOf(jack)?.offered.add(jack)
  return new Map([...read].map(([key, { used, offered, flows }]) => {
    const all = movable([...used, ...offered])
    // "Every event" is one more choice only where a flow uses it, or where the sender names no event.
    const named = all.filter((jack) => used.has(jack) || parseOutJack(jack)?.port.kind !== 'all')
    return [key, { events: named.length > 0 ? named : all, flows: [...flows] }]
  }))
}

const readFrom = new WeakMap<PatchbaySnapshot, ReadonlyMap<string, Sender>>()

/** The senders of a workspace. Every Keeper is asked about the same ones while a hand holds a line, so they are read once. */
export function sendersOf(patches: PatchbaySnapshot): ReadonlyMap<string, Sender> {
  const known = readFrom.get(patches) ?? readSenders(patches)
  readFrom.set(patches, known)
  return known
}

/** What cables delivered in the last day. Null when the server did not say it for one of them. */
export function deliveredOver(cables: readonly PatchbayCable[]): number | null {
  let sum = 0
  for (const { recentDeliveries } of cables) {
    if (recentDeliveries == null) return null
    for (const slot of recentDeliveries) sum += slot.deliveredCount
  }
  return sum
}

export interface Offer {
  readonly id: string
  readonly jack: string
  /** The cables that carry it now. */
  readonly cables: readonly PatchbayCable[]
  readonly detail: string | null
}

/** Unknown counts follow all observations, including an observed zero. */
export function mostDeliveredFirst(a: number | null, b: number | null): number {
  if (a === null) return b === null ? 0 : 1
  return b === null ? -1 : b - a
}

/** Existing outputs first, then daily volume and time of delivery. Keep
 * each sender's options together, even if another sender has its title. */
export function offerBySender(patches: PatchbaySnapshot, flow: PatchbayPatch | null, offers: readonly Offer[]): readonly Option[] {
  const rows = offers.map((offer) => {
    const owner = parseOutJack(offer.jack)?.owner
    return {
      ...offer, owner, sender: owner === undefined ? '' : moduleAddrKey(owner), carried: offer.cables.length > 0,
      delivered: deliveredOver(offer.cables), last: Math.max(0, ...offer.cables.map((cable) => cable.lastFiredAt ?? 0)),
    }
  }).sort((a, b) => Number(b.carried) - Number(a.carried) || mostDeliveredFirst(a.delivered, b.delivered) || b.last - a.last)
  const senders = new Map<string, NonNullable<Option['group']>>()
  const options = rows.map(({ sender, owner, id, jack, detail }): Option => {
    const option = { id, label: eventLabel(jack), detail }
    if (!owner) return option
    const group = senders.get(sender) ?? { key: sender, title: moduleTitle(patches, flow, owner) }
    senders.set(sender, group)
    return { ...option, group }
  })
  return groupOptions(options).flatMap(group => group.options)
}

/** The events that can be chosen, each with what it brought in the last day. */
export function offerEvents(
  patches: PatchbaySnapshot, flow: PatchbayPatch | null, flows: readonly PatchbayPatch[], jacks: readonly string[],
): readonly Option[] {
  return offerBySender(patches, flow, jacks.map((jack) => {
    const cables = flows.flatMap((one) => one.cables.filter((cable) => cable.fromJack === jack))
    const delivered = deliveredOver(cables)
    return { id: jack, jack, cables, detail: delivered === null || delivered === 0 ? null : `하루 ${delivered.toLocaleString('ko-KR')}건` }
  }))
}
