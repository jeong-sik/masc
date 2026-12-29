/** A view over the draft. Each side has one socket per address, including a shared output or inbox. */
import { moduleAddrKey, type ParsedModuleAddr } from '../../lib/patchbay-address'
import {
  outEventLabel, parseInJack, parseOutJack, portLabelOn, type PatchbayCable, type PatchbayCategoryFilter,
} from '../../patchbay/patchbay-model'
import type { BayPort } from './patchbay-rack-helpers'

export interface WiringCard {
  readonly key: string
  readonly address: ParsedModuleAddr
  readonly ports: readonly BayPort[]
  /** Empty slots above a card keep a one-to-one connection straight. */
  readonly skip: number
}

interface End {
  readonly address: ParsedModuleAddr
  readonly port: BayPort
}

function inCategory(owner: ParsedModuleAddr, category: PatchbayCategoryFilter) {
  switch (category) {
    case 'all': return true
    case 'goals': return owner.kind === 'domain' || owner.kind === 'goal' || owner.kind === 'group'
    case 'groups': return owner.kind === 'group' || owner.kind === 'keeper'
    case 'tools': return owner.kind === 'tool'
    case 'plugins': return owner.kind === 'addon' || owner.kind === 'fusion'
  }
}

/** A category matches a connection at either end. Never leave the other end off the canvas. */
export function connectionsInCategory(cables: readonly PatchbayCable[], category: PatchbayCategoryFilter) {
  if (category === 'all') return cables
  return cables.filter(cable => {
    const out = parseOutJack(cable.fromJack)
    const input = parseInJack(cable.toJack)
    return (out && inCategory(out.owner, category)) || (input && inCategory(input.target, category))
  })
}

function cardBank(ends: Iterable<End>, align?: ReadonlyMap<string, number>): WiringCard[] {
  const cards = new Map<string, { address: ParsedModuleAddr; ports: BayPort[] }>()
  for (const { address, port } of ends) {
    const key = moduleAddrKey(address)
    const card = cards.get(key) ?? { address, ports: new Array<BayPort>() }
    card.ports.push(port)
    cards.set(key, card)
  }
  let row = 0
  return [...cards].map(([key, { address, ports }]) => {
    const hasHeader = ports.length > 1 ? 1 : 0
    const first = row + hasHeader
    const skip = Math.max(0, (align?.get(ports[0]!.jack) ?? first) - first)
    row = first + skip + ports.length
    return { key, address, ports, skip }
  })
}

export function wiringColumns(cables: readonly PatchbayCable[]) {
  const outputs = new Map<string, End>()
  const inputs = new Map<string, End>()
  const destinations = new Map<string, string[]>()
  const unavailable: PatchbayCable[] = []
  for (const cable of cables) {
    const { fromJack, toJack } = cable
    const out = parseOutJack(fromJack)
    const input = parseInJack(toJack)
    if (!out || !input) {
      unavailable.push(cable)
      continue
    }
    outputs.set(fromJack, {
      address: out.owner,
      port: { jack: fromJack, dir: 'out', label: outEventLabel(out), tone: 'blue', wired: true },
    })
    inputs.set(toJack, {
      address: input.target,
      port: { jack: toJack, dir: 'in', label: portLabelOn(input.target.kind, input.portName), tone: 'orange', wired: true },
    })
    const targets = destinations.get(fromJack) ?? new Array<string>()
    targets.push(toJack)
    destinations.set(fromJack, targets)
  }
  const senders = cardBank(outputs.values())
  const order = new Map<string, number>()
  let row = 0
  for (const card of senders) {
    if (card.ports.length > 1) row++
    for (const port of card.ports) {
      for (const jack of destinations.get(port.jack) ?? []) {
        if (!order.has(jack)) order.set(jack, row)
      }
      row++
    }
  }
  const receivers = cardBank([...order.keys()].map(jack => inputs.get(jack)!), order)
  return { senders, receivers, unavailable }
}
